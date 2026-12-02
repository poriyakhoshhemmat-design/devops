#!/usr/bin/env bash
# sonar-scan.sh — run the scanner and fail on the quality gate verdict.
#
#   ./sonar-scan.sh [path]              # scan (path defaults to this repo root)
#   ./sonar-scan.sh --allow-missing-coverage [path]
#
# The scanner uploads; the SERVER decides. `sonar.qualitygate.wait=true` in
# sonar-project.properties is what turns that verdict into an exit code, so this
# script checks that the property is actually set - the classic failure is a value
# silently overridden by an env var or a CI template.
#
# Env: SONAR_HOST_URL, SONAR_TOKEN, SCANNER (binary, default sonar-scanner).
set -Eeuo pipefail

cd "$(dirname "$0")/.."

HOST="${SONAR_HOST_URL:-}"
TOKEN="${SONAR_TOKEN:-}"
SCANNER="${SCANNER:-sonar-scanner}"
ALLOW_MISSING_COVERAGE=0
TARGET=""

for arg in "$@"; do
  case "$arg" in
    --allow-missing-coverage) ALLOW_MISSING_COVERAGE=1 ;;
    -*) printf 'unknown flag: %s\n' "$arg" >&2; exit 2 ;;
    *) TARGET="$arg" ;;
  esac
done
TARGET="${TARGET:-../..}"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }

if ! command -v "$SCANNER" >/dev/null 2>&1; then
  printf 'SKIP: sonar-scanner not installed (download sonar-scanner-cli, or use the sonarsource image)\n'
  exit 0
fi
[ -n "$HOST" ]  || { printf 'FAIL: SONAR_HOST_URL is not set - nowhere to send the scan\n' >&2; exit 2; }
[ -n "$TOKEN" ] || { printf 'FAIL: SONAR_TOKEN is not set - refusing to report a clean project\n' >&2; exit 2; }

PROPS="config/sonar-project.properties"
[ -f "$PROPS" ] || { printf 'FAIL: %s missing\n' "$PROPS" >&2; exit 2; }

# The gate verdict only reaches CI if this property survives. Check it here rather
# than discovering a permanently green pipeline six weeks later.
grep -qE '^sonar\.qualitygate\.wait=true' "$PROPS" \
  || { printf 'FAIL: sonar.qualitygate.wait=true is not set in %s\n' "$PROPS" >&2; exit 2; }

# Coverage: a missing report is not a 0% project, it is an untested pipeline.
missing=0
for rp in $(grep -oE '^sonar\.[a-z.]*coverage[a-zA-Z.]*reportPaths=.*' "$PROPS" | cut -d= -f2- | tr ',' ' '); do
  [ -e "$TARGET/$rp" ] || { warn "coverage report not found: $rp"; missing=1; }
done
if [ "$missing" -eq 1 ] && [ "$ALLOW_MISSING_COVERAGE" -eq 0 ]; then
  printf '\n\033[31mFAIL\033[0m coverage reports are missing - the gate would judge 0%% coverage\n' >&2
  printf '  run the tests with coverage first, or pass --allow-missing-coverage (main-branch smoke scan only)\n' >&2
  exit 2
fi

log "scanning $TARGET -> $HOST"
rc=0
"$SCANNER" \
  -Dsonar.projectBaseDir="$TARGET" \
  -Dproject.settings="$PWD/$PROPS" \
  -Dsonar.host.url="$HOST" \
  -Dsonar.token="$TOKEN" || rc=$?

if [ "$rc" -eq 0 ]; then
  ok "quality gate passed (server verdict, not a local default)"
  exit 0
fi

printf '\n\033[31mFAILED\033[0m sonar-scanner exit %s\n' "$rc" >&2
printf '  the gate verdict is the server'"'"'s, so check the project page: %s/dashboard?id=poriyakhoshhemmat-design_devops\n' "$HOST" >&2
printf '  hotspot/unreviewed and coverage conditions are the usual causes\n' >&2
printf '  suppressions: docs/findings-policy.md (mark Won'"'"'t fix / False positive WITH a comment)\n' >&2
exit 1
