# Runbook: snapshot and restore

The only backup that exists is the one you have restored. This runbook is the drill —
do it quarterly, on a scratch cluster, and write down the numbers.

## §1 What a snapshot is (and is not)

| Is | Is not |
|---|---|
| a point-in-time copy of indices + cluster state | a file-level copy of `path.data` (that is corruption) |
| incremental (only new segments are written) | independent of the repository — delete the repo, delete the backups |
| restorable into a *different* cluster of the same or newer minor version | restorable into an older major version (never) |
| its own repository (path, S3, GCS, Azure) | stored in the data volume here (that is the `/snapshots` mount, separate on purpose) |

## §2 Take one, properly

```bash
./scripts/snapshot.sh                 # register repo (idempotent) + snapshot + wait + verify shard counts
./scripts/snapshot.sh --list          # what is in the repository
```

The script refuses to report success unless the snapshot state is `SUCCESS` **and**
`shards.failed == 0`. A snapshot with failed shards is the worst kind: it restores
"successfully" and silently misses an index.

Schedule it where your scheduler lives (cron/systemd timer), not inside Kibana:

```
# /etc/cron.d/elk-snapshot
30 1 * * *  root  cd /opt/devops/observability/elk-stack && ./scripts/snapshot.sh >> /var/log/elk-snapshot.log 2>&1
```

Retention of snapshots is **not** ILM. Delete old snapshots explicitly:

```bash
curl -s -u elastic:$ELASTIC_PASSWORD -X DELETE 'localhost:9200/_snapshot/backups/snap-2026.11.01T013000Z'
# or keep the last N with a small script; the repository has no policy engine
```

## §3 Restore — the drill

Restoring is destructive when `include_global_state` includes the same index names.
**Do the drill on a scratch cluster or with a renamed target:**

```bash
# 1. restore into the same cluster but renamed, so the live indices are untouched:
curl -s -u elastic:$ELASTIC_PASSWORD -X POST 'localhost:9200/_snapshot/backups/snap-XXXX/_restore?wait_for_completion=false' \
  -H 'Content-Type: application/json' -d '{
    "indices": "logs-app-lab",
    "include_global_state": false,
    "rename_pattern": "logs-app-lab",
    "rename_replacement": "restore-test-logs-app"
  }'

# 2. wait, then verify the document count against what you expect
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_recovery?human&pretty' | head -30
curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/restore-test-logs-app/_count?pretty'

# 3. only then, if this is a real disaster, restore for real
YES=1 ./scripts/snapshot.sh --restore snap-XXXX
```

`$ELASTIC_PASSWORD` above assumes the lab's basic auth over HTTP; on a TLS cluster it is
`https://` + `--cacert`.

## §4 Restoring a *data stream* correctly

A data stream restore has three details that bite:

| Detail | Rule |
|---|---|
| the stream's backing indices | restore with the stream's name; ES restores `.ds-*` indices and the stream metadata together |
| a stream that still exists | restoring over it fails with `cannot restore a data stream that exists` — delete the stream first, or restore under a new name |
| `include_global_state: true` | also restores templates, ILM policies, and **cluster settings** — including a `read_only` block if that is what killed you |

For "we deleted the wrong days", the rename-replacement drill above is the safe path:
restore to `restore-test-*`, reindex what you need, then delete the test indices.

## §5 After the drill, record these

| Number | Why it matters |
|---|---|
| snapshot duration and size | the next capacity decision |
| restore duration | the RTO you will quote in an incident |
| document count before/after | the only real integrity check |
| anything missing (an index not in the snapshot?) | a repository/PATH problem you just found cheaply |

## §6 Failure modes

| Symptom | Cause |
|---|---|
| `location [...] doesn't match any of the locations specified by path.repo` | the repository path is not in `path.repo` (see `../config/elasticsearch.yml`) |
| `RepositoryMissingException` after a restart | the repository was registered against a volume that is no longer mounted |
| `snapshot is IN_PROGRESS` for hours | a large first snapshot (full copy); later ones are incremental |
| restore fails `version conflict` | the snapshot is from a newer minor than the cluster; upgrade the cluster first |
| restore succeeds, dashboards missing | Kibana saved objects live in `.kibana*` — restore those indices too, or `include_global_state: true` |
