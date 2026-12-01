#!/usr/bin/env bash
# health.sh — the checks that actually predict an ELK outage, in the order that
# matters. Read-only.
#
#   ./scripts/health.sh          # summary
#   ./scripts/health.sh --full   # + shard allocation detail and ILM explain
#
# Env: ES_URL (http://localhost:9200), ELASTIC_PASSWORD
set -Eeuo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] && set -a && . ./.env && set +a

ES_URL="${ES_URL:-http://localhost:${ES_PORT:-9200}}"
FULL=0
[ "${1:-}" = "--full" ] && FULL=1

FAILS=0
log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
good() { printf '\033[32m  ok  \033[0m %s\n' "$*"; }
warn() { printf '\033[33m  warn\033[0m %s\n' "$*"; }
bad()  { printf '\033[31m  FAIL\033[0m %s\n' "$*"; FAILS=$((FAILS + 1)); }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

[ -n "${ELASTIC_PASSWORD:-}" ] || die "ELASTIC_PASSWORD is not set (source .env)"

es() { curl -sS --max-time 15 -u "elastic:${ELASTIC_PASSWORD}" "$ES_URL$1"; }

log "cluster"
# A single node should be green with 0 replicas. Yellow here means a replica exists
# somewhere in a template - see docs/02-indices-and-ilm.md.
health=$(es "/_cluster/health") || die "cannot reach $ES_URL (is elasticsearch up?)"
status=$(printf '%s' "$health" | python3 -c 'import json,sys; print(json.load(sys.stdin)["status"])')
case "$status" in
  green)  good "status: green" ;;
  yellow) bad "status: yellow (single node with replicas configured? see the runbook)" ;;
  red)    bad "status: RED - unassigned primary shards, data is unavailable (runbooks/red-cluster.md)" ;;
  *)      bad "status: $status" ;;
esac

printf '%s' "$health" | python3 -c '
import json, sys
h = json.load(sys.stdin)
print("       nodes=%s data_nodes=%s primaries=%s unassigned=%s pending_tasks=%s"
      % (h.get("number_of_nodes"), h.get("number_of_data_nodes"),
         h.get("active_primary_shards"), h.get("unassigned_shards", 0),
         h.get("number_of_pending_tasks", 0)))
for key, limit in (("unassigned_shards", 0), ("number_of_pending_tasks", 5)):
    if h.get(key, 0) > limit:
        print("  FAIL %s=%s (limit %s)" % (key, h.get(key), limit))
'

log "disk watermarks"
es "/_cat/allocation?v&format=json" | python3 -c '
import json, sys
rows = json.load(sys.stdin)
for r in rows:
    node = r.get("node", "?")
    disk = r.get("disk.percent", "-")
    try:
        d = int(disk)
    except (TypeError, ValueError):
        print("  ok   %-10s disk %s" % (node, disk)); continue
    if d >= 95:
        print("  FAIL %-10s disk %s%% - FLOOD STAGE: indices are read-only (runbooks/disk-watermark.md)" % (node, d))
    elif d >= 90:
        print("  warn %-10s disk %s%% - high watermark: shards will relocate" % (node, d))
    elif d >= 85:
        print("  warn %-10s disk %s%% - low watermark: no new shards here" % (node, d))
    else:
        print("  ok   %-10s disk %s%%" % (node, d))
'

log "indexing pressure"
es "/_nodes/stats/thread_pool,breaker?format=json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
for node, n in d.get("nodes", {}).items():
    name = n.get("name", node)
    tp = n.get("thread_pool", {})
    for pool in ("write", "search"):
        p = tp.get(pool, {})
        q, r = p.get("queue", 0), p.get("rejected", 0)
        if r > 0:
            print("  FAIL %-10s %s: rejected=%s (ES is shedding load)" % (name, pool, r))
        elif q > 0:
            print("  warn %-10s %s: queue=%s" % (name, pool, q))
        else:
            print("  ok   %-10s %s: queue=0 rejected=0" % (name, pool))
    heap = n.get("jvm", {}).get("mem", {}).get("heap_used_percent")
    if heap is not None:
        mark = "  ok  " if heap < 75 else ("  warn" if heap < 85 else "  FAIL")
        print("%s %-10s heap %s%% (sustained >85%% means GC pressure)" % (mark, name, heap))
'

log "data streams"
es "/_data_stream?format=json" | python3 -c '
import json, sys
streams = json.load(sys.stdin).get("data_streams", [])
if not streams:
    print("  warn no data streams yet - has anything been shipped?")
for s in streams:
    idx = s.get("indices", [])
    name = s.get("name")
    status = s.get("status", "?")
    mark = "  ok  " if status == "GREEN" else "  warn"
    print("%s %-16s %-7s %d backing index(es)" % (mark, name, status, len(idx)))
'

log "ILM"
es "/_ilm/status" | python3 -c '
import json, sys
d = json.load(sys.stdin)
op = d.get("operation_mode", "?")
print(("  ok   " if op == "RUNNING" else "  FAIL ") + "operation_mode: " + op)
'

if [ "$FULL" -eq 1 ]; then
  log "ILM explain (per managed index)"
  es "/logs-app-*/_ilm/explain?format=json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("  warn no logs-app-* indices yet"); raise SystemExit(0)
for idx, info in list(d.get("indices", {}).items())[:10]:
    print("  %-44s phase=%-5s age=%s action=%s"
          % (idx, info.get("phase"), info.get("age"), (info.get("step") or "")))
'

  log "shard allocation"
  es "/_cat/shards?v&h=index,shard,prirep,state,node,unassigned.reason&format=json" \
    | python3 -c '
import json, sys
rows = json.load(sys.stdin)
bad = [r for r in rows if r.get("state") != "STARTED"]
print("  %d shard(s) total, %d not STARTED" % (len(rows), len(bad)))
for r in bad[:10]:
    print("  FAIL %s [%s] %s on %s: %s" % (r.get("index"), r.get("shard"), r.get("prirep"),
          r.get("node") or "-", r.get("unassigned.reason") or r.get("state")))
'
fi

echo
if [ "$FAILS" -gt 0 ]; then
  printf '\033[31m%d check(s) failed\033[0m - see runbooks/\n' "$FAILS"
  exit 1
fi
printf '\033[32mall checks passed\033[0m\n'
