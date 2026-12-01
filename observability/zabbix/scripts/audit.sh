#!/usr/bin/env bash
# audit.sh — the first thing to run after `make up`, and the first thing in a "Zabbix
# looks broken" ticket. Read-only.
#
#   ./scripts/audit.sh            # via the API (needs the web frontend up)
#   ./scripts/audit.sh --db       # also query Postgres for table sizes
#
# Env: ZBX_URL, ZBX_USER, ZBX_PASSWORD, COMPOSE_FILE (default config/docker-compose.yml)
set -Eeuo pipefail

cd "$(dirname "$0")/.."

ZBX_URL="${ZBX_URL:-http://localhost:8080}"
ZBX_USER="${ZBX_USER:-Admin}"
ZBX_PASSWORD="${ZBX_PASSWORD:-zabbix}"
WITH_DB=0
[ "${1:-}" = "--db" ] && WITH_DB=1

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

FAILS=0
bad() { printf '\033[31m  FAIL\033[0m %s\n' "$*"; FAILS=$((FAILS + 1)); }
good() { printf '\033[32m  ok  \033[0m %s\n' "$*"; }

jsonrpc() {
  local method="$1" params="$2"
  curl -sS --max-time 20 -H 'Content-Type: application/json-rpc' \
    -d "$(printf '{"jsonrpc":"2.0","method":"%s","params":%s,"id":1,"auth":"%s"}' \
      "$method" "$params" "${AUTH:-}")" "$ZBX_URL/api_jsonrpc.php"
}

# --- 0. containers --------------------------------------------------------------
log "containers"
if command -v docker >/dev/null 2>&1; then
  docker compose -f config/docker-compose.yml ps --format '{{.Name}} {{.State}} {{.Status}}' 2>/dev/null \
    | while read -r name state rest; do
        [ -z "$name" ] && continue
        case "$state" in
          running) printf '  ok   %-12s %s\n' "$name" "$rest" ;;
          *)       printf '  FAIL %-12s %s\n' "$name" "$state" ;;
        esac
      done
else
  warn "docker not available - skipping container checks"
fi

# --- 1. API ---------------------------------------------------------------------
log "API"
AUTH_JSON=$(jsonrpc "user.login" "{\"username\":\"$ZBX_USER\",\"password\":\"$ZBX_PASSWORD\"}" 2>/dev/null) \
  || die "cannot reach $ZBX_URL (is the web container up?)"
AUTH=$(printf '%s' "$AUTH_JSON" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("result",""))')
[ -n "$AUTH" ] || die "login failed - check ZBX_PASSWORD (default is 'zabbix'; change it)"
good "authenticated as $ZBX_USER"

version=$(jsonrpc "apiinfo.version" "{}" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result","?"))')
good "server API version $version"

# --- 2. the numbers that tell you it is unhealthy --------------------------------
log "health"

# unsupported items: the silent killer - the host is "monitored" and collecting nothing
unsup=$(jsonrpc "item.get" '{"output":["itemid"],"filter":{"status":1},"countOutput":true}' \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result","0"))' 2>/dev/null || echo "?")
if [ "$unsup" = "0" ]; then good "unsupported items: 0"; else bad "unsupported items: $unsup (they collect nothing - see the item list)"; fi

# hosts with no data: agent stopped, wrong Hostname, firewall
nodata=$(jsonrpc "host.get" '{"output":["host"],"filter":{"status":0},"monitored_hosts":true,"with_monitored_items":true,"countOutput":true}' \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("result","?"))' 2>/dev/null || echo "?")
good "monitored hosts: $nodata"

# problems by severity
jsonrpc "problem.get" '{"output":["eventid","severity","name"],"sortfield":["eventid"],"sortorder":"DESC"}' \
  | python3 -c '
import json, sys
r = json.load(sys.stdin).get("result", [])
sev = {0:"not classified",1:"info",2:"warning",3:"average",4:"high",5:"disaster"}
counts = {}
for p in r:
    counts[sev.get(int(p["severity"]), "?")] = counts.get(sev.get(int(p["severity"]), "?"), 0) + 1
if not r:
    print("  ok   no unresolved problems")
else:
    print("  ok   %d unresolved problem(s): %s" % (len(r), ", ".join(f"{k}={v}" for k, v in sorted(counts.items()))))
print("       top 3:")
for p in r[:3]:
    print("       - %s: %s" % (sev.get(int(p["severity"]), "?"), p["name"][:70]))
'

# --- 3. internal items: server health, if the self-template is linked -------------
log "server internals (requires Template App Zabbix Server)"
jsonrpc "item.get" '{"output":["key_","lastvalue"],"search":{"key_":"zabbix["},"limit":10}' \
  | python3 -c '
import json, sys
items = json.load(sys.stdin).get("result", [])
wanted = {
    "zabbix[queue]": ("queue", 60),
    "zabbix[wcache,values,all]": ("value cache", None),
    "zabbix[vmware,buffer,pfree]": ("vmware buffer", None),
    "zabbix[process,housekeeper,avg,busy]": ("housekeeper busy %", 50),
}
if not items:
    print("  warn no zabbix[...] internal items found - link Template App Zabbix Server")
for it in items:
    key = it.get("key_", "")
    val = it.get("lastvalue", "")
    for k, (label, limit) in wanted.items():
        if key.startswith(k) and val != "":
            try:
                v = float(val)
            except ValueError:
                continue
            if limit is not None and v > limit:
                print("  FAIL %-22s %s (limit %s)" % (label, val, limit))
            else:
                print("  ok   %-22s %s" % (label, val))
'

# --- 4. database growth ---------------------------------------------------------
if [ "$WITH_DB" -eq 1 ]; then
  log "database size"
  docker compose -f config/docker-compose.yml exec -T db \
    psql -U "${POSTGRES_USER:-zabbix}" -d "${POSTGRES_DB:-zabbix}" -t -c "
      SELECT relname, pg_size_pretty(pg_total_relation_size(relid))
      FROM pg_catalog.pg_statio_user_tables
      ORDER BY pg_total_relation_size(relid) DESC LIMIT 6;" \
    2>/dev/null | sed '/^$/d;s/^/  /' || warn "could not query the DB (set POSTGRES_USER/POSTGRES_DB)"
  echo
  warn "history_uint > 20 GB with 90d retention means the item intervals are too tight"
  warn "housekeeping duration is in the server log: docker logs zbx-server | grep housekeeper"
fi

echo
if [ "$FAILS" -gt 0 ]; then
  printf '\033[31m%d check(s) failed\033[0m - see runbooks/ for each\n' "$FAILS"
  exit 1
fi
printf '\033[32mall checks passed\033[0m\n'
