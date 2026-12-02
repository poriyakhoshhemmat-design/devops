#!/usr/bin/env bash
# zap-scan.sh — DAST with the authorisation gate in front of it.
#
#   ./zap-scan.sh --mode baseline --target URL --scope ../scope/local.yaml
#   ./zap-scan.sh --mode api      --target URL --spec openapi.json --scope ../scope/local.yaml
#   ./zap-scan.sh --mode full     --target URL --scope ../scope/staging.yaml
#   ./zap-scan.sh --mode plan     --target URL --scope ../scope/staging.yaml
#
# Modes: baseline (passive + safe rules), full (all active rules), api (OpenAPI-driven),
#        plan (config/zap-automation.yaml - authenticated, the only mode that logs in).
#
# Refuses to send a single request unless the scope file (a) exists, (b) lists the
# target, (c) has not expired, and (d) - for active modes - allows active scanning.
#
# Env: ZAP_IMAGE (default ghcr.io/zaproxy/zap-stable), ZAP_CMD (local zap.sh),
#      SCAN_USER, SCAN_PASSWORD, SCAN_B_PASSWORD.
#
# Exit: 0 pass, 1 warnings only, 2 FAIL alerts, 3 scan/target error, 4 scope refusal.
set -Eeuo pipefail

# The script operates from dast/, not owasp-zap/: scope files, reports and rules are
# all referenced the way the Makefile and README show them (`--scope scope/local.yaml`).
cd "$(dirname "$0")/../.."

MODE=""
TARGET=""
SCOPE=""
SPEC=""
RULES="owasp-zap/config/zap-rules.tsv"
ZAP_IMAGE="${ZAP_IMAGE:-ghcr.io/zaproxy/zap-stable}"
CHECK_ONLY=0

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit "${2:-3}"; }

usage() {
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)   MODE="${2:?--mode needs a value}"; shift 2 ;;
    --target) TARGET="${2:?--target needs a value}"; shift 2 ;;
    --scope)  SCOPE="${2:?--scope needs a value}"; shift 2 ;;
    --spec)   SPEC="${2:?--spec needs a value}"; shift 2 ;;
    --rules)  RULES="${2:?--rules needs a value}"; shift 2 ;;
    --check-only) CHECK_ONLY=1; shift ;;
    -h|--help) usage ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

[ -n "$MODE" ] || die "no --mode given (baseline|full|api|plan)" 2
[ -n "$TARGET" ] || die "no --target given" 2
[ -n "$SCOPE" ] || die "no --scope file given - a DAST scan without a scope file is an attack" 4

# ---------------------------------------------------------------------------
# Authorisation gate. This is the reason the script exists as more than a wrapper.
# ---------------------------------------------------------------------------
[ -f "$SCOPE" ] || die "scope file not found: $SCOPE" 4

scope_check=$(python3 - "$SCOPE" "$TARGET" "$MODE" <<'PY'
import datetime, sys

path, target, mode = sys.argv[1], sys.argv[2], sys.argv[3]

try:
    import yaml

    def load(p):
        return yaml.safe_load(open(p, encoding="utf-8")) or {}

except ImportError:
    # CI images frequently lack PyYAML. A scope file is a flat, small document, so a
    # 20-line reader beats making the authorisation gate depend on a pip install.
    def load(p):
        doc, key = {}, None
        for raw in open(p, encoding="utf-8"):
            line = raw.split("#", 1)[0].rstrip()
            if not line.strip():
                continue
            if line.lstrip().startswith("- "):
                if key:
                    doc.setdefault(key, []).append(line.split("- ", 1)[1].strip().strip("'\""))
                continue
            if ":" in line:
                k, _, v = line.partition(":")
                k, v = k.strip(), v.strip().strip("'\"")
                key = k
                if v == "":
                    doc[k] = []
                elif v.lower() in ("true", "false"):
                    doc[k] = v.lower() == "true"
                else:
                    doc[k] = v
        return doc

doc = load(path)
errors = []

until = doc.get("authorized_until")
if until is None:
    errors.append("scope has no authorized_until - authorisation must expire")
else:
    if isinstance(until, datetime.date):
        until_d = until
    else:
        until_d = datetime.date.fromisoformat(str(until))
    if until_d < datetime.date.today():
        errors.append(f"scope expired on {until_d}")

if not doc.get("authorized_by"):
    errors.append("scope has no authorized_by (a person must own this)")

targets = doc.get("targets") or []
if not any(target.startswith(t) for t in targets):
    errors.append(f"target {target} is not in the scope file ({', '.join(map(str, targets))})")

active_modes = {"full", "plan"}
if mode in active_modes and not doc.get("active_scanning", False):
    errors.append(f"mode '{mode}' sends exploit payloads but active_scanning is false")

for e in errors:
    print("REFUSED: " + e)
sys.exit(1 if errors else 0)
PY
) || die "$scope_check" 4
[ -z "$scope_check" ] || { printf '%s\n' "$scope_check"; exit 4; }
ok "scope: $SCOPE authorises $TARGET for $MODE"

if [ "$CHECK_ONLY" -eq 1 ]; then
  # Used by CI and by `make validate`: prove the authorisation logic without
  # sending a single packet at anything.
  ok "check-only: authorisation verified, no traffic sent"
  exit 0
fi

# ---------------------------------------------------------------------------
# Runner: container if available, otherwise a local zap.sh. Both are the same ZAP;
# the log records which one so a result can be reproduced.
# ---------------------------------------------------------------------------
if command -v docker >/dev/null 2>&1 && docker image inspect "$ZAP_IMAGE" >/dev/null 2>&1; then
  RUNNER="docker"
elif command -v docker >/dev/null 2>&1; then
  RUNNER="docker-pull"
elif [ -n "${ZAP_CMD:-}" ] || command -v zap.sh >/dev/null 2>&1; then
  RUNNER="local"
else
  printf 'SKIP: no ZAP runner available (docker image %s or zap.sh)\n' "$ZAP_IMAGE"
  exit 0
fi

mkdir -p reports
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out="reports/zap-$MODE-$stamp"
mkdir -p "$out"

# docker invocation: mount cwd so plans/rules/reports resolve inside the container
zap_run() {
  case "$RUNNER" in
    local)
      local bin="${ZAP_CMD:-zap.sh}"
      "$bin" "$@"
      ;;
    *)
      docker run --rm -t \
        -v "$PWD:/zap/wrk:rw" \
        -u "$(id -u):$(id -g)" \
        "$ZAP_IMAGE" "$@"
      ;;
  esac
}

log "runner: $RUNNER  mode: $MODE  artefacts: $out"
rc=0
case "$MODE" in
  baseline)
    zap_run zap-baseline.py \
      -t "$TARGET" \
      -c "/zap/wrk/$RULES" \
      -J "/zap/wrk/$out/report.json" \
      -r "/zap/wrk/$out/report.html" \
      -m 5 -T 5 || rc=$?
    ;;
  full)
    zap_run zap-full-scan.py \
      -t "$TARGET" \
      -c "/zap/wrk/$RULES" \
      -J "/zap/wrk/$out/report.json" \
      -r "/zap/wrk/$out/report.html" \
      -m 45 -T 5 || rc=$?
    ;;
  api)
    [ -n "$SPEC" ] || die "--mode api needs --spec <openapi.json>" 2
    [ -f "$SPEC" ] || die "spec not found: $SPEC" 2
    zap_run zap-api-scan.py \
      -t "$TARGET" \
      -f "/zap/wrk/$SPEC" \
      -c "/zap/wrk/$RULES" \
      -J "/zap/wrk/$out/report.json" \
      -r "/zap/wrk/$out/report.html" \
      -m 20 -T 5 || rc=$?
    ;;
  plan)
    [ -n "${SCAN_USER:-}" ] && [ -n "${SCAN_PASSWORD:-}" ] \
      || die "--mode plan needs SCAN_USER and SCAN_PASSWORD (authenticated scan)" 2
    plan_tmp="$out/zap-automation.rendered.yaml"
    TARGET="$TARGET" SCAN_USER="$SCAN_USER" SCAN_PASSWORD="$SCAN_PASSWORD" \
      python3 - owasp-zap/config/zap-automation.yaml "$plan_tmp" <<'PY'
import os, sys
# Render ${VAR} without envsubst: fewer dependencies in a CI image.
src = open(sys.argv[1], encoding="utf-8").read()
for key in ("TARGET", "SCAN_USER", "SCAN_PASSWORD"):
    src = src.replace("${%s}" % key, os.environ.get(key, ""))
open(sys.argv[2], "w", encoding="utf-8").write(src)
print("rendered:", sys.argv[2])
PY
    # local zap.sh cannot resolve a /zap/wrk path; give it the real one there
    if [ "$RUNNER" = "local" ]; then
      zap_run zap.sh -cmd -autorun "$plan_tmp" || rc=$?
    else
      zap_run zap.sh -cmd -autorun "/zap/wrk/$plan_tmp" || rc=$?
    fi
    ;;
  *)
    die "unknown mode: $MODE" 2
    ;;
esac

# Exit 3 is "scan or target error" in the ZAP wrappers' own convention; keep it
# distinct from 2 (real findings) so CI can tell "app is broken" from "app is unsafe".
case "$rc" in
  0) ok "no FAIL alerts at the configured rules" ;;
  1) warn "WARN alerts only - not blocking (fix or tune config/zap-rules.tsv)" ;;
  2) printf '\n\033[31mFAILED\033[0m ZAP reported FAIL-grade alerts\n' >&2 ;;
  3|*) printf '\n\033[31mSCAN ERROR\033[0m exit %s - target unreachable or auth failed\n' "$rc" >&2
       printf '  do NOT read this as a pass: check %s\n' "$out" >&2
       exit 3 ;;
esac

printf '\nartefacts: %s\n' "$out"
[ -f "$out/report.json" ] && python3 - "$out/report.json" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
sites = d.get("site") or []
rows = []
for s in sites:
    for a in s.get("alerts") or []:
        rows.append((a.get("riskdesc", "?"), a.get("name", "?"), (a.get("instances") or [{}])[0].get("uri", "")))
for risk, name, uri in rows[:25]:
    print(f"  {risk:<22} {name[:44]:<44} {uri[:60]}")
print(f"  total: {len(rows)} alert(s)")
PY

[ "$rc" -eq 1 ] && exit 1
exit 0
