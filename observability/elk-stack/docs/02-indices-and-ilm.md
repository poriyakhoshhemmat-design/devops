# 02 — indices, data streams, and ILM

The difference between an ELK stack that runs for years and one that dies at month
seven is **index lifecycle discipline**. It is also the part almost nobody configures
on day one, because day one has 2 GB of logs and no urgency.

## The three objects, in order

| Object | Is | Lives in |
|---|---|---|
| **index template** | mappings + settings + which ILM policy | `../config/templates/app-logs-template.json` |
| **ILM policy** | what happens to indices as they age | `../config/ilm/app-logs-policy.json` |
| **data stream** | one write target (`logs-app-lab`) that appends and rolls over | created by the first write |

You never create indices by hand with data streams. You `POST` (or Logstash writes) to
the stream; ES creates `.ds-logs-app-lab-<date>-000001`, rolls it over at 50 GB or 7 days,
and moves old backing indices through ILM.

## Why data streams instead of "one index per day"

| | daily index | data stream |
|---|---|---|
| write path | client picks the index name | always the stream name |
| rollover | midnight, regardless of size | on size or age — 50 GB shards, not 200 MB ones |
| mapping change | per index, drifts | one template, applied to new backing indices |
| query | wildcard `logs-*` | one name, resolved to backing indices |
| failure | a client with a stale date writes to yesterday | impossible |

Daily indices are how you end up with 3000 shards of 200 MB each: the cluster state
(big), the per-shard overhead, and the recovery time all scale with shard *count*, not
data size. **One 10 GB shard is dramatically better than 100 shards of 100 MB.**

## Shard maths, before you pick a number

```
target primary shard size  = 10–50 GB
primaries per index        = ceil(index size / target)
shards (with 1 replica)    = primaries × 2
heap per shard             = ~1 MB of cluster state (rule of thumb)
limit                      = ≤ 20 shards per GB of heap
```

For 100 GB/day, 30-day hot retention at 1 replica:

```
100 GB/day × 30 d      = 3 TB
at 50 GB/shard         = 60 primary shards
× 2 (1 replica)        = 120 shards
heap needed            = 120 × 1 MB ≈ 120 MB  → fine on 8 GB
```

The trap is the opposite direction: 5000 shards on a 4 GB heap does not fit, and the
symptom is a cluster that takes 20 minutes to elect a master.

## The policy in this repository, phase by phase

| Phase | Age | Actions | Why |
|---|---|---|---|
| **hot** | 0 → 7 d or 50 GB | `rollover`, `set_priority 100` | size bounds recovery time and shard count; age is the backstop for a quiet stream |
| **warm** | 7 d | `forcemerge` to 1 segment, priority 50 | read-only indices: merging once cuts disk and query cost. Never forcemerge hot |
| **cold** | 30 d | priority 0 | on a real cluster this is where `searchable_snapshot` goes |
| **delete** | 90 d | `delete` | retention is a decision, not a cron job |

Two details that are easy to get wrong:

1. **`min_age` counts from rollover**, not from index creation, for anything after hot.
   A 60-day-old index that never rolled over is still in hot.
2. **`forcemerge` blocks a node's I/O** while it runs. On a single node, it competes
   with ingestion; that is why it is set with `max_primary_shard_count: 1` (merge once,
   then stop) and only on warm.

## Applying changes

```bash
./scripts/bootstrap.sh          # ILM policy + index template (+ kibana_system password)
```

Idempotent: `PUT /_ilm/policy/...` and `PUT /_index_template/...` replace by name. The
dangerous version is `DELETE` + recreate, which can leave a live data stream with no
policy — rollover stops, and the write index grows without bound.

Verify:

```bash
curl -s -u elastic:$ELASTIC_PASSWORD localhost:9200/_ilm/policy/logs-app-policy | python3 -m json.tool
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/logs-app-lab/_ilm/explain' | python3 -m json.tool
# the explain output is the ground truth: current phase, age, and what ILM will do next
```

## Retention is a cost decision

```
disk ≈ ingestion GB/day × retention days × (1 + replicas) × ~1.1 (overhead)
```

With `best_compression` (set in the template) log data compresses ~2.5–3x versus no
compression, which is why it is on by default here: it costs CPU at ingest and saves
the expensive resource.

| Ingestion | 30 d hot (0 replicas) | Notes |
|---|---|---|
| 1 GB/day | ~35 GB | fits anywhere |
| 10 GB/day | ~350 GB | a 500 GB SSD, no warm tier needed |
| 50 GB/day | ~1.7 TB | warm tier + snapshot on cold; or cut DEBUG logs |
| 200 GB/day | ~7 TB | you are building a SIEM; talk to someone about retention |

Before adding disks, check what is actually being shipped: dropping `DEBUG` from one
noisy service routinely halves ingestion.

## Common mistakes, ranked by damage

| Mistake | Effect |
|---|---|
| `number_of_replicas: 1` on a single node | permanent yellow; yellow stops meaning anything |
| dynamic mapping left to guess | every string gets `text` + a `keyword` subfield → 2x disk, and aggregations silently need `.keyword` |
| one index per day, 1 shard | thousands of tiny shards, slow master election |
| ILM attached to the template AFTER data exists | existing backing indices keep the old policy; rollover never happens |
| retention "by deleting indices with a script" | races ILM, leaves the data stream without a write index |
| `forcemerge` in hot | constant merges fight each other, I/O saturated |
| no `@timestamp` in the mapping | Kibana cannot do time-range queries; every doc looks like it arrived now |
