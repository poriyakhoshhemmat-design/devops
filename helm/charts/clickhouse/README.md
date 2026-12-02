# clickhouse — Altinity operator

**Chart:** `altinity/altinity-clickhouse-operator`. **Cluster:** `installation.yaml`.

## Why an operator here

ClickHouse's HA is not "a StatefulSet with replicas": it needs **ClickHouse Keeper**
(Raft, 3 nodes) for replication metadata, plus per-shard replica layout. The operator
generates that from a CR, including the Keeper ensemble and the cluster topology — a
hand-rolled StatefulSet gets replicas that silently never replicate.

## The layout that matters

```
1 shard  × 2 replicas  →  survives one pod loss, no write scaling
2 shards × 2 replicas  →  write scaling; queries fan out, so ORDER BY correctness matters
keeper × 3             →  quorum for replication metadata; 2 nodes is not HA
```

`installation.yaml` uses 1 shard × 2 replicas + 3 Keepers: the smallest shape where a
single node loss does not stop ingestion.

## Non-defaults

| Value | Why |
|---|---|
| `keeper.enabled: false` | the chart's default Keeper is a single pod; the CR declares a 3-node ensemble instead |
| `crd.create: true` | without CRDs the operator installs and reconciles nothing |
| `watch.namespaces` | the operator is cluster-scoped but its watch list is the blast radius |

## Operational facts

1. **Mutation is not free.** ClickHouse merges in the background; a burst of small inserts
   (`INSERT` per row) creates thousands of parts and the merge thread falls behind, then
   queries fail with "too many parts". Batch inserts (≥ 1000 rows) or use a buffer table.
2. **Replication is per-table.** `ReplicatedMergeTree` with `{shard}/{replica}` macros —
   the operator wires the macros, but a table created as plain `MergeTree` on a replicated
   cluster is invisible on the other replica.
3. **Disk is the SLO.** ClickHouse on a full disk stops accepting writes with an error that
   looks like a query problem. Alert on `system.disks.free_space < 20%`.

## Verify

```bash
kubectl -n clickhouse get chi                    # STATUS Completed, 2/2 pods
kubectl -n clickhouse get pods -l clickhouse.com/component=keeper
kubectl -n clickhouse exec chi-main-0-0-0 -- clickhouse-client -q \
  "select cluster, shard_num, replica_num, is_local from system.clusters"
# replication health: an empty result is healthy
kubectl -n clickhouse exec chi-main-0-0-0 -- clickhouse-client -q \
  "select database, table, is_readonly, absolute_delay from system.replicas where absolute_delay > 0"
```
