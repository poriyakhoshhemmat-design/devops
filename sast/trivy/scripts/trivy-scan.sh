#!/usr/bin/env bash
# trivy-scan.sh — one entry point for the four Trivy targets, with artefacts.
#
#   ./trivy-scan.sh fs [path]           # repo: deps + secrets + misconfig
#   ./trivy-scan.sh image <ref>         # built image: OS + language CVEs, SBOM
#   ./trivy-scan.sh config [path]       # IaC only
#   ./trivy-scan.sh sbom <image-ref>    # generate CycloneDX only, never fails
#   ./trivy-scan.sh fs . --report-only  # never exit non-zero (nightly mode)
#
# Env: TRIVY (binary), TRIVY_CACHE (cache dir), ARTIFACT_DIR (reports), SEVERITY.
set -Eeuo pipefail

cd "$(dirname "$0")/.."

TRIVY="${TRIVY:-trivy}"
CONFIG="config/trivy.yaml"
ARTIFACT_DIR="${ARTIFACT_DIR:-reports}"
SEVERITY="${SEVERITY:-CRITICAL,HIGH}"
MODE="${1:-fs}"
shift || true

TARGET="."
REPORT_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --report-only) REPORT_ONLY=1 ;;
    *) TARGET="$arg" ;;
  esac
done

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

if ! command -v "$TRIVY" >/dev/null 2>&1; then
  printf 'SKIP: trivy not installed (install from https://github.com/aquasecurity/trivy/releases)\n'
  exit 0
fi

mkdir -p "$ARTIFACT_DIR"
# A cache is the difference between a 40-second scan and a 4-minute one.
export TRIVY_CACHE_DIR="${TRIVY_CACHE:-$PWD/.trivy-cache}"
mkdir -p "$TRIVY_CACHE_DIR"

timestamp=$(date -u +%Y%m%dT%H%M%SZ)

scan() {
  local subcmd="$1" target="$2" out_json="$3" extra=("${@:4}")
  # JSON for the artefact, rendered summary for the log: trivy cannot emit both in
  # one pass, so scan once to JSON and render with python3 (no jq in CI images).
  local log_file="${out_json%.json}.log"
  log "trivy $subcmd -> $target"
  local rc=0
  "$TRIVY" "$subcmd" \
    --config "$CONFIG" \
    --severity "$SEVERITY" \
    --format json \
    --output "$out_json" \
    "${extra[@]}" \
    "$target" 2>"$log_file" || rc=$?

  # Air-gapped or rate-limited hosts cannot download the ~140 MB vulnerability DB
  # (mirror.gcr.io returns 403 in some regions). A missing DB must never look like
  # a security finding, and must never turn a green build red: degrade to the
  # scanners that need no DB and say so loudly - the caller decides whether that is
  # acceptable (fs/config: yes with a warning; image: no).
  if grep -qi 'failed to download vulnerability DB' "$log_file" 2>/dev/null; then
    warn "vulnerability DB unavailable (offline or rate-limited host)"
    warn "degrading to secret+misconfig - DEPENDENCY CVEs WERE NOT SCANNED"
    local degraded="${out_json%.json}-no-db.json"
    rc=0
    "$TRIVY" "$subcmd" --scanners secret,misconfig --skip-db-update \
      --config "$CONFIG" --severity "$SEVERITY" \
      --format json --output "$degraded" "${extra[@]}" "$target" 2>>"$log_file" || rc=$?
    out_json="$degraded"
    DEGRADED=1
  fi

  if [ ! -f "$out_json" ]; then
    warn "no report produced; see $log_file"
    return "$rc"
  fi
  # Render a compact summary from the JSON: severity, id, title, target.
  python3 - "$out_json" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    print("  (no parsable report)")
    sys.exit(0)
rows = []
def walk_results(results, kind=""):
    for r in results or []:
        for m in r.get("Misconfigurations") or []:
            rows.append((kind or r.get("Target", "?"), m.get("ID", "?"), (m.get("Severity") or "?"), (m.get("Title") or "")[:60]))
        for v in r.get("Vulnerabilities") or []:
            rows.append((kind or r.get("Target", "?"), v.get("VulnerabilityID", "?"), v.get("Severity", "?"), (v.get("PkgName", "") + " " + (v.get("InstalledVersion") or ""))[:60]))
        for s in r.get("Secrets") or []:
            rows.append((kind or r.get("Target", "?"), s.get("RuleID", "secret"), "CRITICAL", (s.get("Title") or "")[:60]))
walk_results(data.get("Results"))
if not rows:
    print("  no findings at the configured severity")
for target, ident, sev, title in rows[:40]:
    print(f"  {sev:<8} {ident:<22} {title}  [{target}]")
if len(rows) > 40:
    print(f"  ... {len(rows)-40} more in the JSON artefact")
print(f"  total: {len(rows)} finding(s)")
PY
  return "$rc"
}

DEGRADED=0
case "$MODE" in
  fs)
    [ -e "$TARGET" ] || die "path not found: $TARGET"
    rc=0
    scan fs "$TARGET" "$ARTIFACT_DIR/trivy-fs-$timestamp.json" || rc=$?
    ;;
  config)
    [ -e "$TARGET" ] || die "path not found: $TARGET"
    rc=0
    scan config "$TARGET" "$ARTIFACT_DIR/trivy-config-$timestamp.json" || rc=$?
    ;;
  image)
    [ -n "$TARGET" ] && [ "$TARGET" != "." ] || die "image reference required"
    rc=0
    scan image "$TARGET" "$ARTIFACT_DIR/trivy-image-$timestamp.json" || rc=$?
    # An image scan without the vuln DB is a secret scan with extra steps: fail
    # loudly instead of reporting "clean".
    [ "$DEGRADED" -eq 1 ] && die "image scanning needs the vulnerability DB; provision it (README: air-gapped recipe)"
    # SBOM next to the report: the artefact that answers "were we affected?" six
    # months from now without rebuilding.
    log "generating CycloneDX SBOM"
    "$TRIVY" image --format cyclonedx --output "$ARTIFACT_DIR/sbom-$timestamp.cdx.json" "$TARGET" \
      && ok "sbom: $ARTIFACT_DIR/sbom-$timestamp.cdx.json" \
      || warn "sbom generation failed (the scan result above is still valid)"
    ;;
  sbom)
    [ -n "$TARGET" ] && [ "$TARGET" != "." ] || die "image reference required"
    "$TRIVY" image --format cyclonedx --output "$ARTIFACT_DIR/sbom-$timestamp.cdx.json" "$TARGET"
    ok "sbom written"
    exit 0
    ;;
  *)
    die "mode must be one of: fs, image, config, sbom"
    ;;
esac

if [ "$REPORT_ONLY" -eq 1 ]; then
  log "report-only mode: not failing the build"
  exit 0
fi

if [ "${rc:-0}" -ne 0 ]; then
  printf '\n\033[31mFAILED\033[0m trivy found findings at %s or above\n' "$SEVERITY"
  printf '  artefacts: %s\n' "$ARTIFACT_DIR"
  printf '  triage policy: %s\n' "../docs/findings-policy.md"
  printf '  a finding with no fixed version is suppressed via .trivyignore.yaml with an expiry, not by lowering the gate\n'
  exit 1
fi

if [ "$DEGRADED" -eq 1 ]; then
  warn "gate passed for secret+misconfig only - re-run with the DB before trusting this for a release"
else
  ok "no findings at $SEVERITY or above"
fi
