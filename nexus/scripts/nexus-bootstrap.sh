#!/usr/bin/env bash
# nexus-bootstrap.sh — push config/repos.groovy to Nexus and run it.
#
# Dry-run by default: it validates connectivity, prints what the script will do,
# and changes nothing. Pass --apply to actually create repositories and roles.
#
#   NEXUS_URL=https://nexus.lab.internal:8443 \
#   NEXUS_ADMIN_USER=admin NEXUS_ADMIN_PASSWORD=… ./nexus-bootstrap.sh --apply
set -Eeuo pipefail

cd "$(dirname "$0")/.."

NEXUS_URL="${NEXUS_URL:-https://nexus.lab.internal:8443}"
NEXUS_ADMIN_USER="${NEXUS_ADMIN_USER:-admin}"
NEXUS_ADMIN_PASSWORD="${NEXUS_ADMIN_PASSWORD:-}"
SCRIPT_NAME="${SCRIPT_NAME:-repos}"
APPLY=0
[ "${1:-}" = "--apply" ] && APPLY=1

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

command -v curl >/dev/null || die "curl is required"
[ -f config/repos.groovy ] || die "config/repos.groovy not found"

if [ -z "$NEXUS_ADMIN_PASSWORD" ]; then
  if [ "$APPLY" -eq 1 ]; then
    die "NEXUS_ADMIN_PASSWORD must be set (the password file is /var/lib/nexus/admin.password on first boot)"
  fi
  printf '\033[33mwarn\033[0m NEXUS_ADMIN_PASSWORD unset - connectivity check will be anonymous\n'
fi

auth=()
[ -n "$NEXUS_ADMIN_PASSWORD" ] && auth=(-u "${NEXUS_ADMIN_USER}:${NEXUS_ADMIN_PASSWORD}")

log "target $NEXUS_URL"
status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${auth[@]}" "$NEXUS_URL/service/rest/v1/status" || true)
case "$status" in
  200) printf '   status endpoint: 200\n' ;;
  401|403) printf '   status endpoint: %s (auth failed - check credentials)\n' "$status" ;;
  000) die "cannot reach $NEXUS_URL (DNS/TLS/proxy?)" ;;
  *) printf '   status endpoint: %s\n' "$status" ;;
esac
[ "$APPLY" -eq 1 ] && [ "$status" != "200" ] && die "refusing to apply against a non-200 instance"

log "repositories currently present"
if [ -n "$NEXUS_ADMIN_PASSWORD" ]; then
  curl -sf "${auth[@]}" "$NEXUS_URL/service/rest/v1/repositories" \
    | python3 -c 'import sys,json
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for r in sorted(data, key=lambda x: x.get("name","")):
    print(f"   {r.get(\"name\",\"?\"):<16} {r.get(\"format\",\"?\"):<8} {r.get(\"type\",\"?\")}")
'
else
  printf '   (skipped: no credentials)\n'
fi

if [ "$APPLY" -eq 0 ]; then
  log "DRY RUN - the Groovy script would create/verify:"
  grep -oE "create[A-Za-z]+\('[a-z-]+'" config/repos.groovy \
    | sed "s/create\([A-Za-z]*\)('\(.*\)'/   \2  (\1)/" | sort -u | sed 's/^/   /'
  printf '\n   run again with --apply to change the server\n'
  exit 0
fi

log "uploading $SCRIPT_NAME (base64 Groovy, $(wc -c < config/repos.groovy) bytes)"
payload=$(mktemp); trap 'rm -f "$payload"' EXIT
python3 - "$payload" <<'PY'
import base64, json, sys
content = open('config/repos.groovy', encoding='utf-8').read()
# delete-then-create: the script name must be unique; -X DELETE first is idempotent
json.dump({"name": "repos", "type": "groovy", "content": base64.b64encode(content.encode()).decode()},
          open(sys.argv[1], 'w'))
PY

curl -s "${auth[@]}" -X DELETE "$NEXUS_URL/service/rest/v1/script/$SCRIPT_NAME" >/dev/null 2>&1 || true
code=$(curl -s -o /tmp/nexus-script-upload.out -w '%{http_code}' "${auth[@]}" \
       -X POST -H 'Content-Type: application/json' --data-binary "@$payload" \
       "$NEXUS_URL/service/rest/v1/script")
[ "$code" = "204" ] || [ "$code" = "200" ] || { cat /tmp/nexus-script-upload.out; die "script upload failed (HTTP $code)"; }
printf '   uploaded (HTTP %s)\n' "$code"

log "running $SCRIPT_NAME"
run_code=$(curl -s -o /tmp/nexus-script-run.out -w '%{http_code}' "${auth[@]}" \
           -X POST "$NEXUS_URL/service/rest/v1/script/$SCRIPT_NAME/run")
[ "$run_code" = "200" ] || { cat /tmp/nexus-script-run.out; die "script run failed (HTTP $run_code)"; }
python3 -c 'import json,sys
try:
    print(json.load(open("/tmp/nexus-script-run.out")).get("result","(no result)"))
except Exception:
    print(open("/tmp/nexus-script-run.out").read()[:2000])'

log "post-checks"
curl -sf "${auth[@]}" "$NEXUS_URL/service/rest/v1/security/anonymous" \
  | python3 -c 'import sys,json; d=json.load(sys.stdin); print("   anonymous enabled:", d.get("enabled")); sys.exit(0 if not d.get("enabled") else 1)' \
  || printf '   \033[33mwarn\033[0m anonymous access is still enabled - turn it off in the UI\n'

printf '\n%b\n' "bootstrap complete - next: scripts/nexus-audit.sh"
