#!/usr/bin/env bash
# quality-gate.sh — re-read the verdict from the API, for a release job or a report.
#
#   ./quality-gate.sh                  # current status of the project
#   ./quality-gate.sh --wait 120       # poll up to 120s for a pending analysis
#   ./quality-gate.sh --json           # raw JSON (for an artefact)
#
# Why this exists next to sonar.qualitygate.wait: the CI job log is ephemeral, and a
# release decision ("was this commit green?") must be answerable afterwards.
#
# Env: SONAR_HOST_URL, SONAR_TOKEN, PROJECT_KEY (default: from sonar-project.properties).
set -Eeuo pipefail

cd "$(dirname "$0")/.."

HOST="${SONAR_HOST_URL:-http://localhost:9000}"
TOKEN="${SONAR_TOKEN:-}"
WAIT=0
RAW=0

while [ $# -gt 0 ]; do
  case "$1" in
    --wait) WAIT="${2:?--wait needs seconds}"; shift 2 ;;
    --json) RAW=1; shift ;;
    *) printf 'unknown flag: %s\n' "$1" >&2; exit 2 ;;
  esac
done

PROJECT_KEY="${PROJECT_KEY:-$(grep -oE '^sonar\.projectKey=.*' config/sonar-project.properties | cut -d= -f2)}"
[ -n "$TOKEN" ] || { printf 'FAIL: SONAR_TOKEN is not set\n' >&2; exit 2; }
[ -n "$PROJECT_KEY" ] || { printf 'FAIL: cannot determine project key\n' >&2; exit 2; }

query() {
  curl -sS -u "$TOKEN:" "$HOST/api/qualitygates/project_status?projectKey=$PROJECT_KEY"
}

wait_for_analysis() {
  local deadline=$((SECONDS + WAIT))
  while [ "$SECONDS" -lt "$deadline" ]; do
    local ce
    ce=$(curl -sS -u "$TOKEN:" "$HOST/api/ce/activity_status?projectKey=$PROJECT_KEY" || true)
    if printf '%s' "$ce" | grep -q '"pending":0'; then return 0; fi
    sleep 5
  done
  printf 'warn analysis still running after %ss\n' "$WAIT" >&2
  return 0
}

[ "$WAIT" -gt 0 ] && wait_for_analysis

status_json=$(query)

if [ "$RAW" -eq 1 ]; then
  printf '%s\n' "$status_json"
fi

printf '%s' "$status_json" | python3 -c '
import json,sys
d = json.load(sys.stdin)
s = d.get("projectStatus") or {}
print()
print("project: %s" % s.get("projectKey", "?"))
print("status:  %s" % s.get("status", "?"))
for c in s.get("conditions") or []:
    mark = "ok  " if c.get("status") == "OK" else "FAIL"
    actual = c.get("actualValue", "?")
    print(f"  {mark} {c.get(\"metricKey\",\"?\"):<34} {c.get(\"comparator\",\"\")} {c.get(\"errorThreshold\",\"\")}  (actual: {actual})")
sys.exit(0 if s.get("status") == "OK" else 1)
'
