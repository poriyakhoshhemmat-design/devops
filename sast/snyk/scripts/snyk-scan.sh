#!/usr/bin/env bash
# snyk-scan.sh — one entry point for the four Snyk products.
#
#   ./snyk-scan.sh --mode test  [path]     # SCA gate (default)
#   ./snyk-scan.sh --mode monitor          # register the dep tree (default branch only)
#   ./snyk-scan.sh --mode code [path]      # Snyk Code (our own code)
#   ./snyk-scan.sh --mode container <ref>  # image
#   ./snyk-scan.sh --mode iac [path]       # Terraform/k8s
#
# Env: SNYK_TOKEN (required), SNYK_ORG (recommended), SNYK_SEVERITY (high),
#      SNYK_FAIL_ON (upgradable).
#
# Exit codes: 0 clean, 1 findings, 2 misconfigured (no token/CLI) - 2 is *not* clean.
set -Eeuo pipefail

cd "$(dirname "$0")/.."

MODE="test"
TARGET="."
SEVERITY="${SNYK_SEVERITY:-high}"
FAIL_ON="${SNYK_FAIL_ON:-upgradable}"

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:?--mode needs a value}"; shift 2 ;;
    --severity) SEVERITY="${2:?--severity needs a value}"; shift 2 ;;
    --fail-on) FAIL_ON="${2:?--fail-on needs a value}"; shift 2 ;;
    --) shift; break ;;
    -*) printf 'unknown flag: %s\n' "$1" >&2; exit 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit "$2"; }

if ! command -v snyk >/dev/null 2>&1; then
  printf 'SKIP: snyk CLI not installed (npm i -g snyk, or use the snyk/snyk image)\n'
  exit 0
fi

# A missing token is a configuration error, not a clean scan. Exiting 0 here is how
# "we scan everything" becomes a lie after the token expires.
if [ -z "${SNYK_TOKEN:-}" ]; then
  printf '\033[31mFAIL\033[0m SNYK_TOKEN is not set - refusing to report a clean scan\n' >&2
  printf '  set it as a CI variable (use a service-account token, not a personal one)\n' >&2
  exit 2
fi

# Pin the org: without it the CLI silently uses the token holder's default org, and
# findings land somewhere nobody looks.
if [ -n "${SNYK_ORG:-}" ]; then
  snyk config set org="$SNYK_ORG" >/dev/null
else
  warn "SNYK_ORG not set - using the token's default org"
fi

log "snyk $MODE -> $TARGET (severity>=$SEVERITY)"
rc=0
case "$MODE" in
  test)
    snyk test --all-projects --severity-threshold="$SEVERITY" --fail-on="$FAIL_ON" "$TARGET" || rc=$?
    ;;
  monitor)
    # Registers the dependency tree so a CVE published later alerts without a commit.
    snyk monitor --all-projects "$TARGET" || rc=$?
    ;;
  code)
    snyk code test --severity-threshold="$SEVERITY" "$TARGET" || rc=$?
    ;;
  container)
    [ "$TARGET" != "." ] || { printf 'container mode needs an image reference\n' >&2; exit 2; }
    snyk container test --severity-threshold="$SEVERITY" --fail-on="$FAIL_ON" "$TARGET" || rc=$?
    ;;
  iac)
    snyk iac test --severity-threshold="$SEVERITY" "$TARGET" || rc=$?
    ;;
  *)
    printf 'mode must be one of: test, monitor, code, container, iac\n' >&2; exit 2 ;;
esac

if [ "$rc" -ne 0 ]; then
  printf '\n\033[31mFAILED\033[0m snyk reported findings (exit %s)\n' "$rc"
  printf '  policy:    docs/findings-policy.md  (severity -> gate mapping)\n'
  printf '  suppress:  config/.snyk with reason + expires - never allow_failure\n'
  printf '  fix:       snyk fix / the auto-fix PR, or bump the version by hand\n'
  exit 1
fi

ok "no findings at severity >= $SEVERITY"
