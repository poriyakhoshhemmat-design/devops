#!/usr/bin/env bash
# gate-setup.sh — create the "platform new code" quality gate and make it the default.
#
# Idempotent: re-running updates the conditions instead of failing on "already exists".
# Idempotency matters because this is the kind of script that gets run twice by two
# people on the same afternoon.
#
# Env: SONAR_HOST_URL, SONAR_TOKEN (admin or a user with Administer Quality Gates).
#   ./gate-setup.sh                       # create/update the gate
#   ./gate-setup.sh --show                # print the current conditions
set -Eeuo pipefail

HOST="${SONAR_HOST_URL:-http://localhost:9000}"
TOKEN="${SONAR_TOKEN:-}"
GATE_NAME="platform new code"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

[ -n "$TOKEN" ] || die "SONAR_TOKEN is not set (a missing token must not look like success)"

api() { # api <method> <path> [curl args...]
  local method="$1" path="$2"; shift 2
  curl -sS -X "$method" -u "$TOKEN:" "$HOST$path" "$@"
}

# wait for the server: a fresh container answers :9000 with 302 before it is usable
for _ in $(seq 1 40); do
  if api GET /api/system/status 2>/dev/null | grep -q '"status":"UP"'; then break; fi
  sleep 3
done
api GET /api/system/status | grep -q '"status":"UP"' || die "$HOST is not UP (is the compose stack running?)"

# --- gate: find or create -----------------------------------------------------
gate_id=$(api GET "/api/qualitygates/list" | python3 -c '
import json,sys
gates = json.load(sys.stdin)["qualitygates"]
for g in gates:
    if g["name"] == sys.argv[1]:
        print(g["id"]); break
' "$GATE_NAME" 2>/dev/null || true)

if [ -z "$gate_id" ]; then
  log "creating gate '$GATE_NAME'"
  gate_id=$(api POST "/api/qualitygates/create" --data-urlencode "name=$GATE_NAME" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
  ok "gate id=$gate_id"
else
  log "gate '$GATE_NAME' exists (id=$gate_id) - replacing its conditions"
  # Remove existing conditions so this script is the single source of truth.
  api GET "/api/qualitygates/show?id=$gate_id" \
    | python3 -c '
import json,sys
for c in json.load(sys.stdin).get("conditions", []):
    print(c["id"])
' | while read -r cid; do
      [ -n "$cid" ] && api POST "/api/qualitygates/delete_condition" --data-urlencode "id=$cid" >/dev/null
    done
fi

# --- conditions: new code only ------------------------------------------------
# metric|op|threshold|description
conditions=(
  "new_coverage|LT|80|new code must be tested: 80% line coverage"
  "new_duplicated_lines_density|GT|3|copy-paste is where fixes get forgotten"
  "new_vulnerabilities|GT|0|no new security issues"
  "new_security_hotspots_reviewed|LT|100|unreviewed hotspots are unknown risk"
  "new_blocker_violations|GT|0|crash-level bugs"
  "new_critical_violations|GT|0|"
  "new_major_violations|GT|5|major rules are advisory beyond this"
)

for row in "${conditions[@]}"; do
  IFS='|' read -r metric op threshold _desc <<<"$row"
  api POST "/api/qualitygates/create_condition" \
    --data-urlencode "gateId=$gate_id" \
    --data-urlencode "metric=$metric" \
    --data-urlencode "op=$op" \
    --data-urlencode "error=$threshold" >/dev/null \
    && printf '  + %-34s %s %s\n' "$metric" "$op" "$threshold" \
    || die "could not add condition $metric (metric name changed in this edition?)"
done

# --- make it the default ------------------------------------------------------
api POST "/api/qualitygates/set_as_default" --data-urlencode "id=$gate_id" >/dev/null
ok "gate '$GATE_NAME' is now the default for new projects"

# --- show ---------------------------------------------------------------------
api GET "/api/qualitygates/show?id=$gate_id" | python3 -c '
import json,sys
g = json.load(sys.stdin)
print()
print("gate:", g["name"], "(default)" if g.get("isDefault") else "")
for c in g.get("conditions", []):
    print(f"  {c[\"metric\"]:<34} {c[\"op\"]} {c[\"error\"]}")
'
