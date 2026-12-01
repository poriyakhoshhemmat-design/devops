# Runbook: disk watermark / indices turned read-only

**Symptom.** Writes fail with `cluster_block_exception [FORBIDDEN/8/index write (api)]`,
Kibana shows nothing new, and `_cat/allocation` shows a disk above 95%.

This is Elasticsearch protecting itself: at **flood stage (95%)** it marks every index
on the node read-only so the disk cannot fill completely (a full disk corrupts Lucene
segments and can take the node down hard).

## §1 Confirm the stage

```bash
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cat/allocation?v'
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cluster/allocation/explain?pretty' | grep -A3 disk
```

| Free disk | Stage | Behaviour |
|---|---|---|
| < 15% (disk 85%) | low | no new shard allocated here |
| < 10% (disk 90%) | high | ES tries to move shards away |
| < 5% (disk 95%) | **flood** | **read-only** |

Note the inversion: the *threshold name* is about **free space** (`low: 85%` means
"85% used / 15% free"). Reading it backwards is a classic 20-minute mistake.

## §2 Two-step recovery (order is not optional)

```bash
# 1. free space. Nothing else works until this is true.
#    - delete the oldest backing indices (ILM should have done it; check why it did not)
#    - or move them: snapshot + delete, or a warm tier / searchable snapshot
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cat/indices?v&s=store.size:desc&h=index,docs.count,store.size' | head -20

# 2. clear the read-only block (this does NOT free space - it re-enables writes)
curl -s -u elastic:$ELASTIC_PASSWORD -X PUT 'localhost:9200/_all/_settings' \
  -H 'Content-Type: application/json' \
  -d '{"index.blocks.read_only_allow_delete": null}'
```

If you skip step 1, step 2 lasts until the next write, then the block returns and you
have taught the cluster to flap.

## §3 Why ILM did not save you

The block appears when ILM cannot delete fast enough. Check, in this order:

```bash
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_ilm/status?pretty'          # RUNNING?
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/logs-app-*/_ilm/explain?pretty' | head -40
```

| Finding | Cause |
|---|---|
| `operation_mode: STOPPED` | someone stopped ILM (an upgrade, a restore) and never resumed: `POST /_ilm/start` |
| indices stuck in `hot` with old `age` | they never **rolled over**: check the policy's `max_age`/`max_size` and that the template references the policy |
| `step: ERROR` in explain | the delete action failed — usually a permissions issue on the snapshot repository or a read-only index |
| no policy attached | the index was created before the template existed; attach it: `PUT /<index>/_settings {"index.lifecycle.name":"logs-app-policy"}` |
| retention is `-1` | "keep forever" was set by accident; that is a policy decision someone must own |

## §4 The structural fixes (do these after the incident)

| Lever | Effect |
|---|---|
| rollover at 50 GB / 7 days instead of "whenever" | bounded shard size, predictable deletion |
| `delete` at 90 days, not 365 | `retention × ingestion` is the disk bill |
| drop `DEBUG` ingestion at the source | routinely halves volume for zero diagnostic loss |
| `best_compression` on the template (already set) | ~2.5x less disk for log data |
| a warm tier / searchable snapshot past 30 days | disk cost drops ~50% |
| alert at 80% used | the only way this runbook is ever read *before* the flood |

## §5 Verify

```bash
./scripts/health.sh --full     # disk below the low watermark, no read-only blocks
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/logs-app-lab/_doc' \
  -H 'Content-Type: application/json' -d '{"@timestamp":"2026-12-02T00:00:00Z","message":"write test"}'
# then delete the test doc / let ILM roll it away
```

A write test is the only proof the block is really gone — `_cat/allocation` will happily
report free space while `index.blocks.read_only` is still set on half your indices.
