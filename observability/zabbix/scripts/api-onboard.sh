#!/usr/bin/env bash
# api-onboard.sh — create or update a monitored host, idempotently.
#
#   ./scripts/api-onboard.sh --host sw-core-01 --ip 10.40.0.1 \
#       --group "Network/Core" --template "Net Huawei VRP by SNMP" \
#       --interface snmp --snmp-version 3 --tag site=colo
#
#   ./scripts/api-onboard.sh --host app-01 --ip 10.10.10.11 \
#       --group "Linux/Servers" --template "Linux by Zabbix agent" \
#       --interface agent --tag role=app --macro '{$DISK_WARN}=85'
#
# Why a script: the UI is fine for three hosts and hostile for forty. This is
# idempotent, so a second run repairs rather than duplicates (the usual failure of
# a "quick onboarding script" is a host group with "sw-core-01" twice).
#
# Env: ZBX_URL (http://localhost:8080), ZBX_USER (Admin), ZBX_PASSWORD (zabbix)
set -Eeuo pipefail

ZBX_URL="${ZBX_URL:-http://localhost:8080}"
ZBX_USER="${ZBX_USER:-Admin}"
ZBX_PASSWORD="${ZBX_PASSWORD:-zabbix}"

HOST=""; IP=""; GROUP=""; TEMPLATE=""; IFACE="agent"; SNMPVER="3"
TAGS=(); MACROS=()

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --host) HOST="${2:?}"; shift 2 ;;
    --ip) IP="${2:?}"; shift 2 ;;
    --group) GROUP="${2:?}"; shift 2 ;;
    --template) TEMPLATE="${2:?}"; shift 2 ;;
    --interface) IFACE="${2:?}"; shift 2 ;;
    --snmp-version) SNMPVER="${2:?}"; shift 2 ;;
    --tag) TAGS+=("${2:?}"); shift 2 ;;
    --macro) MACROS+=("${2:?}"); shift 2 ;;
    -h|--help) usage ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

[ -n "$HOST" ] || die "--host is required" 2
[ -n "$IP" ] || die "--ip is required" 2
[ -n "$GROUP" ] || die "--group is required" 2
[ -n "$TEMPLATE" ] || die "--template is required" 2

# jsonrpc <method> <params-json>  -> prints the "result" object, fails on API error
jsonrpc() {
  local method="$1" params="$2"
  local body
  body=$(printf '{"jsonrpc":"2.0","method":"%s","params":%s,"id":1,"auth":"%s"}' \
    "$method" "$params" "${AUTH:-}")
  local response
  response=$(curl -sS --max-time 20 -H 'Content-Type: application/json-rpc' \
    -d "$body" "$ZBX_URL/api_jsonrpc.php") || die "cannot reach $ZBX_URL"

  printf '%s' "$response" | python3 -c '
import json, sys
d = json.load(sys.stdin)
if "error" in d:
    e = d["error"]
    print("API error %s: %s (%s)" % (e.get("code"), e.get("message"), e.get("data")), file=sys.stderr)
    sys.exit(1)
print(json.dumps(d.get("result")))
'
}

log "authenticating to $ZBX_URL as $ZBX_USER"
AUTH=$(jsonrpc "user.login" "{\"username\":\"$ZBX_USER\",\"password\":\"$ZBX_PASSWORD\"}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin))')
[ -n "$AUTH" ] || die "login failed (check ZBX_PASSWORD)"

# --- host group: find or create ------------------------------------------------
group_id=$(jsonrpc "hostgroup.get" "{\"filter\":{\"name\":[\"$GROUP\"]}}" \
  | python3 -c 'import json,sys; r=json.load(sys.stdin); print(r[0]["groupid"] if r else "")')
if [ -z "$group_id" ]; then
  log "creating host group '$GROUP'"
  group_id=$(jsonrpc "hostgroup.create" "{\"name\":\"$GROUP\"}" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["groupids"][0])')
fi
ok "group $GROUP (id $group_id)"

# --- template ------------------------------------------------------------------
template_id=$(jsonrpc "template.get" "{\"filter\":{\"host\":[\"$TEMPLATE\"]}}" \
  | python3 -c 'import json,sys; r=json.load(sys.stdin); print(r[0]["templateid"] if r else "")')
[ -n "$template_id" ] || die "template not found: $TEMPLATE (import it first)"
ok "template $TEMPLATE (id $template_id)"

# --- payload: interface, tags, macros ------------------------------------------
payload=$(python3 - "$HOST" "$IP" "$group_id" "$template_id" "$IFACE" "$SNMPVER" \
  "${TAGS[@]:-}" -- "${MACROS[@]:-}" <<'PY'
import json, sys

host, ip, group_id, template_id, iface, snmpver = sys.argv[1:7]
rest = sys.argv[7:]
# split on the literal "--" that separates tags from macros
sep = rest.index("--") if "--" in rest else len(rest)
tags = [t for t in rest[:sep] if t]
macros = [m for m in rest[sep + 1:] if m and m != "--"]

if iface == "snmp":
    interface = {
        "type": 2,                      # 2 = SNMP
        "main": 1,
        "useip": 1,
        "ip": ip,
        "dns": "",
        "port": "161",
        "details": {
            "version": int(snmpver),
            "bulk": 1,
            # v3 defaults: authPriv with SHA256/AES128. Real passphrases come from
            # template macros so they are not in this payload or the shell history.
            "securityname": "zbx_monitor",
            "securitylevel": 2 if int(snmpver) == 3 else 0,
            "authprotocol": 3,          # SHA256
            "privprotocol": 5,          # AES128
        },
    }
else:
    interface = {"type": 1, "main": 1, "useip": 1, "ip": ip, "dns": "", "port": "10050"}

payload = {
    "host": host,
    "name": host,
    "interfaces": [interface],
    "groups": [{"groupid": group_id}],
    "templates": [{"templateid": template_id}],
    "tags": [dict(kv.split("=", 1)) for kv in tags] if tags else [],
    "macros": [dict(reversed(kv.split("=", 1)), type=1) for kv in macros] if macros else [],
    "description": "managed by observability/zabbix/scripts/api-onboard.sh",
}
print(json.dumps(payload))
PY
)

# --- create or update ----------------------------------------------------------
existing=$(jsonrpc "host.get" "{\"filter\":{\"host\":[\"$HOST\"]},\"output\":[\"hostid\"]}" \
  | python3 -c 'import json,sys; r=json.load(sys.stdin); print(r[0]["hostid"] if r else "")')

if [ -z "$existing" ]; then
  log "creating host $HOST ($IP, $IFACE)"
  jsonrpc "host.create" "$payload" >/dev/null
  ok "created $HOST in $GROUP with $TEMPLATE"
else
  # Update keeps the hostid, which keeps its history. A delete+create would orphan
  # every graph the host has, which is the single most annoying Zabbix mistake.
  log "host $HOST exists (id $existing) - updating"
  updated=$(python3 - "$payload" "$existing" <<'PY'
import json, sys
p = json.loads(sys.argv[1])
p["hostid"] = sys.argv[2]
# Clearing templates/groups is destructive; only merge what we pass.
print(json.dumps(p))
PY
)
  jsonrpc "host.update" "$updated" >/dev/null
  ok "updated $HOST (hostid $existing preserved, history intact)"
fi

log "waiting for the configuration cache (60s cycle)"
printf '  check: %s/hosts.php?filter_name=%s\n' "$ZBX_URL" "$HOST"
printf '  audit: %s/scripts/audit.sh\n' "$PWD"
