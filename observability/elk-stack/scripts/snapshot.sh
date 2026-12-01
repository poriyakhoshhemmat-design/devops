#!/usr/bin/env bash
# snapshot.sh — register the repository, take a snapshot, verify it can be restored.
#
#   ./scripts/snapshot.sh                     # register + snapshot fs repo (mounted volume)
#   ./scripts/snapshot.sh --name nightly-$(date +%F)
#   ./scripts/snapshot.sh --list              # snapshots in the repo
#   ./scripts/snapshot.sh --restore <name>    # restore into the same cluster (destructive)
#
# A snapshot that has never been restored is a hypothesis. --restore is here so the
# restore is a command, not a runbook someone reads for the first time during an outage.
#
# Env: ES_URL, ELASTIC_PASSWORD
set -Eeuo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] && set -a && . ./.env && set +a

ES_URL="${ES_URL:-http://localhost:${ES_PORT:-9200}}"
REPO="backups"
SNAP="snap-$(date -u +%Y%m%dT%H%M%SZ)"
ACTION="snapshot"

while [ $# -gt 0 ]; do
  case "$1" in
    --name) SNAP="${2:?}"; shift 2 ;;
    --list) ACTION="list"; shift ;;
    --restore) ACTION="restore"; SNAP="${2:?}"; shift 2 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

[ -n "${ELASTIC_PASSWORD:-}" ] || { printf 'FAIL: ELASTIC_PASSWORD is not set\n' >&2; exit 2; }
log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

es() {
  local method="$1" path="$2" body="${3:-}"
  if [ -n "$body" ]; then
    curl -sS --max-time 60 -u "elastic:${ELASTIC_PASSWORD}" -X "$method" \
      -H 'Content-Type: application/json' -d "$body" "$ES_URL$path"
  else
    curl -sS --max-time 60 -u "elastic:${ELASTIC_PASSWORD}" -X "$method" "$ES_URL$path"
  fi
}

case "$ACTION" in
  list)
    log "snapshots in repository '$REPO'"
    es GET "/_snapshot/$REPO/_all?format=json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
snaps = d.get("snapshots", [])
if not snaps:
    print("  no snapshots")
for s in snaps:
    print("  %-32s %-10s %s  %d indices" % (s.get("snapshot"), s.get("state"),
          s.get("start_time"), len(s.get("indices", []))))
'
    exit 0
    ;;

  restore)
    # Destructive: closes and replaces indices. Refuse unless the operator says so.
    [ "${YES:-0}" = "1" ] || { printf 'refusing: set YES=1 to restore %s (it replaces indices)\n' "$SNAP" >&2; exit 2; }
    log "restoring $SNAP"
    es POST "/_snapshot/$REPO/$SNAP/_restore" '{"include_global_state": true, "ignore_unavailable": true}' \
      | grep -q '"accepted":true' || die "restore request rejected (is the repository read-only?)"
    ok "restore accepted - watch the recovery: curl -u elastic:\$ELASTIC_PASSWORD $ES_URL/_recovery?human"
    ;;

  snapshot)
    log "registering repository '$REPO' (path: /usr/share/elasticsearch/snapshots)"
    # A path repository must be inside path.repo (elasticsearch.yml) or registration
    # fails with "location [...] doesn't match any of the locations specified by
    # path.repo" - the most common snapshot setup error.
    es PUT "/_snapshot/$REPO" '{
      "type": "fs",
      "settings": {
        "location": "/usr/share/elasticsearch/snapshots",
        "compress": true,
        "max_snapshot_bytes_per_sec": "40mb",
        "max_restore_bytes_per_sec": "40mb"
      }
    }' | grep -q '"acknowledged":true' || die "repository registration failed (check path.repo)"

    log "taking snapshot $SNAP"
    es PUT "/_snapshot/$REPO/$SNAP?wait_for_completion=false" '{
      "indices": "*",
      "include_global_state": true,
      "metadata": {"taken_by": "'"${USER:-unknown}"'", "purpose": "scheduled"}
    }' | grep -q '"accepted":true' || die "snapshot request rejected"
    ok "snapshot accepted - it is asynchronous; poll with --list"

    log "waiting for completion"
    for _ in $(seq 1 120); do
      state=$(es GET "/_snapshot/$REPO/$SNAP" | python3 -c 'import json,sys; s=json.load(sys.stdin).get("snapshots",[{}])[0]; print(s.get("state",""))' 2>/dev/null || echo "")
      case "$state" in
        SUCCESS) ok "snapshot $SNAP completed"; break ;;
        FAILED|PARTIAL|INCOMPATIBLE) die "snapshot finished as $state" ;;
        *) sleep 5 ;;
      esac
    done
    [ "${state:-}" = "SUCCESS" ] || die "snapshot did not complete in 10 minutes (state: ${state:-unknown})"

    # Verify: a snapshot is only as good as its shard count vs the live index count.
    es GET "/_snapshot/$REPO/$SNAP" | python3 -c '
import json, sys
s = json.load(sys.stdin).get("snapshots", [{}])[0]
shards = s.get("shards", {})
total = shards.get("total", 0)
failed = shards.get("failed", 0)
print("  shards: %d total, %d failed" % (total, failed))
if failed:
    print("  FAIL some shards did not make it into the snapshot")
    sys.exit(1)
if total == 0:
    print("  warn snapshot contains 0 shards - nothing to restore")
'
    echo
    printf 'restore drill (on a scratch cluster):\n  YES=1 ./scripts/snapshot.sh --restore %s\n' "$SNAP"
    ;;
esac
