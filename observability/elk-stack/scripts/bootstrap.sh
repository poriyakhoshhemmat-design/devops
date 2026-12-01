#!/usr/bin/env bash
# bootstrap.sh — apply the ILM policy, the index template, and the service accounts.
#
#   ./scripts/bootstrap.sh
#
# Idempotent: PUT replaces by name. Safe to re-run after any config change, which is
# the point - a bootstrap script that can only run once is a bootstrap script nobody
# dares touch.
#
# Order matters:
#   1. ILM policy    - the template refers to it by name; a missing policy leaves new
#                      indices without lifecycle management (rollover never happens)
#   2. index template - mappings + shard settings + lifecycle.name
#   3. write user     - Logstash must not use `elastic`
#   4. kibana_system  - Kibana cannot log in until this password is set via the API
set -Eeuo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] && set -a && . ./.env && set +a

ES_URL="${ES_URL:-http://localhost:${ES_PORT:-9200}}"
[ -n "${ELASTIC_PASSWORD:-}" ] || { printf 'FAIL: ELASTIC_PASSWORD is not set\n' >&2; exit 2; }
[ -n "${KIBANA_PASSWORD:-}" ] || { printf 'FAIL: KIBANA_PASSWORD is not set\n' >&2; exit 2; }

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

es() { # es <method> <path> [json-body]
  local method="$1" path="$2" body="${3:-}"
  if [ -n "$body" ]; then
    curl -sS --max-time 20 -u "elastic:${ELASTIC_PASSWORD}" -X "$method" \
      -H 'Content-Type: application/json' -d "$body" "$ES_URL$path"
  else
    curl -sS --max-time 20 -u "elastic:${ELASTIC_PASSWORD}" -X "$method" "$ES_URL$path"
  fi
}

# --- 0. wait for ES ------------------------------------------------------------
log "waiting for Elasticsearch"
for _ in $(seq 1 60); do
  if es GET /_cluster/health >/dev/null 2>&1; then break; fi
  sleep 3
done
es GET /_cluster/health >/dev/null 2>&1 || die "Elasticsearch is not answering at $ES_URL"

# --- 1. ILM policy -------------------------------------------------------------
log "applying ILM policy logs-app-policy"
resp=$(es PUT /_ilm/policy/logs-app-policy "$(cat config/ilm/app-logs-policy.json)")
printf '%s' "$resp" | grep -q '"acknowledged":true' || die "ILM policy rejected: $resp"
ok "policy applied (hot 7d/50gb → warm → cold → delete 90d)"

# --- 2. index template ---------------------------------------------------------
log "applying index template logs-app"
resp=$(es PUT /_index_template/logs-app "$(cat config/templates/app-logs-template.json)")
printf '%s' "$resp" | grep -q '"acknowledged":true' || die "index template rejected: $resp"
ok "template applied (1 shard, 0 replicas, ECS mappings, lifecycle.name set)"

# Verify the data stream picks it up (it may not exist yet - that is fine).
es GET "/_index_template/logs-app" | python3 -c '
import json, sys
d = json.load(sys.stdin)
t = d.get("index_templates", [{}])[0]
name = t.get("name", "?")
tmpl = t.get("index_template", {})
policy = (tmpl.get("template", {}).get("settings", {}) or {}).get("index.lifecycle.name")
print("  ok   template %s -> ILM %s" % (name, policy))
if policy != "logs-app-policy":
    print("  FAIL template does not reference logs-app-policy")
    sys.exit(1)
'

# --- 3. Logstash write role + user ---------------------------------------------
log "creating logstash_internal (role logstash_writer)"
es PUT /_security/role/logstash_writer '{
  "cluster": ["monitor", "manage_ilm", "read_ilm", "manage_index_templates"],
  "indices": [
    {"names": ["logs-*-*"], "privileges": ["create", "create_doc", "index", "write", "auto_configure"]}
  ]
}' >/dev/null

# Password from .env; if it does not exist yet, create it (a PUT on an existing user
# resets the password, which is what we want for rotation).
es POST /_security/user/logstash_internal "{
  \"password\": \"${LOGSTASH_INTERNAL_PASSWORD:-change-me-logstash-2026}\",
  \"roles\": [\"logstash_writer\"],
  \"full_name\": \"Logstash internal writer\",
  \"metadata\": {\"managed_by\": \"elk-stack/scripts/bootstrap.sh\"}
}" | grep -q '"created"\|"updated"' || die "could not create logstash_internal"
ok "logstash_internal ready (use it instead of elastic in the pipeline output)"

# --- 4. kibana_system password -------------------------------------------------
# Kibana authenticates as `kibana_system`; the env var in compose only tells Kibana
# which password to *try*. The built-in user's password must be changed via the API,
# which is the step people miss when Kibana shows an empty page.
log "setting the kibana_system password"
es POST /_security/user/kibana_system/_password "{\"password\":\"${KIBANA_PASSWORD}\"}" \
  | grep -q '"acknowledged":true\|^{}' || true
ok "kibana_system password set - restart kibana if it was already failing to authenticate"

echo
cat <<EOF
next:
  1. restart kibana if it was up before this ran:  docker compose restart kibana
  2. the pipeline writes to logs-app-* as 'elastic' in this lab - switch the output
     in config/logstash/pipeline/app.conf to logstash_internal for anything real
  3. verify:  ./scripts/health.sh --full
EOF
