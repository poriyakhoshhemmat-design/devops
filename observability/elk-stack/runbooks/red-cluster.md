# Runbook: red cluster (unassigned primary shards)

**Red means data is unavailable**: at least one primary shard has no copy anywhere. It
is not a performance problem, it is a correctness one — queries against those shards
return partial results, and writes to them fail.

```bash
./scripts/health.sh --full
```

## §1 Find out what is unassigned, and why

```bash
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cat/shards?v&h=index,shard,prirep,state,unassigned.reason,node' | grep -v STARTED
```

`unassigned.reason` names the cause. That column is the whole runbook:

| Reason | Meaning | Fix |
|---|---|---|
| `INDEX_CREATED` | shard never allocated — usually a node just came up | wait; if > 5 min, §3 |
| `NODE_LEFT` | the node holding it is gone | the copy on the other node should be promoted; if none, restore from snapshot |
| `ALLOCATION_FAILED` | it tried and failed — disk, permissions, corruption | read `_cluster/allocation/explain` (§2) |
| `CLUSTER_RECOVERED` | cluster just restarted | wait, then §3 |
| `REPLICA_ADDED` | a replica cannot be placed (single node?) | expected with replicas 0; check templates |
| `FORBIDDEN` | a `cluster.routing.allocation.*` filter excludes every node | remove the filter / add the attribute |

## §2 The authoritative answer

```bash
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cluster/allocation/explain?pretty' \
  -H 'Content-Type: application/json' -d '{"index":"<index>","shard":0,"primary":true}'
```

Read the bottom: `allocate_explanation` plus every `deciders` entry with `decision: NO`.
Common decisions and what they mean:

| Decider | `NO` because |
|---|---|
| `disk_threshold` | the node is above the high watermark — free space first (§ disk-watermark) |
| `same_shard` | the only candidate already holds a copy (single node + replica) |
| `node_version` | an upgrade left a node on a different major version |
| `allocation_filter` | an `index.routing.allocation.require/include` excludes everything |
| `shards_limit` | `cluster.max_shards_per_node` reached |

## §3 Free space, or get the shards placed

In order of preference:

```bash
# 1. let ES retry placement (it is rate-limited; this just unblocks it)
curl -s -u elastic:$ELASTIC_PASSWORD -X POST 'localhost:9200/_cluster/reroute?retry_failed=true&pretty'

# 2. delete data you do not need (NOT an index with unassigned primaries - that is data loss)
curl -s -u elastic:$ELASTIC_PASSWORD -X DELETE 'localhost:9200/.ds-logs-app-lab-2026.10.01-000001'

# 3. last resort, and destructive: accept the loss of one shard's data
curl -s -u elastic:$ELASTIC_PASSWORD -X POST 'localhost:9200/_cluster/reroute?pretty' -H 'Content-Type: application/json' -d '{
  "commands": [{"allocate_empty_primary": {"index": "<index>", "shard": 0, "accept_data_loss": true}}]
}'
```

`accept_data_loss` is exactly what it says. Do it only for a shard whose data you can
regenerate (a rotated log index), never for the only copy of something that matters —
restore from snapshot instead.

## §4 The single-node case (this repository's default)

On one node, red is almost always one of these three:

| Cause | Check | Fix |
|---|---|---|
| disk above flood stage → indices read-only and recovery blocked | `df -h` in the container | free space, then `PUT /<index>/_settings {"index.blocks.read_only_allow_delete": null}` |
| the node restarted mid-write and a shard is corrupt | `docker logs elk-es \| grep -i corrupt` | restore that index from the latest snapshot |
| `path.data` permissions after a volume change | log: `failed to read ... AccessDeniedException` | `chown 1000:1000` on the volume (ES runs as uid 1000) |

A single node cannot "fail over". The recovery story is the **snapshot** — which is why
`../scripts/snapshot.sh` verifies shard counts and why the runbook for restore exists.

## §5 After recovery

```bash
./scripts/health.sh --full      # green, 0 unassigned
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cluster/health?pretty' | grep status
```

Then answer the two questions the postmortem will ask:

1. **Was there a snapshot, and how old?** If the answer is "we restored from yesterday",
   the follow-up is the snapshot interval, not the disk.
2. **Did the red cluster page anyone?** A red cluster that nobody noticed is a
   monitoring gap: add a check on `status != green` into the router in
   `../../zabbix/docs/04-alerting-and-escalation.md` or a Prometheus rule.
