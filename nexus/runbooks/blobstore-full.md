# Runbook — blob store (or the disk) is full

**Scope:** the blob store filesystem is above 85%, compactions are failing, or
uploads return 500s. A full disk on a Nexus host corrupts the embedded database
before it stops the blobs, which is why this is urgent at 90%, not 100%.

## 0. Which disk, and what filled it

```bash
df -h /var/lib/nexus            # the blob store filesystem, not the root LV
du -sh /var/lib/nexus/blobs/*   # per blob store
./scripts/nexus-audit.sh        # disk headroom + failed tasks, read-only
```

| Symptom | Cause | Go to |
|---|---|---|
| `df` full, cleanup task reports "nothing to delete" | cleanup policies too loose, or none applied | step 1 |
| `df` full right after a cleanup ran | **no compaction** — deletion marks assets, compaction frees bytes | step 2 |
| growth without new artifacts | docker layers from every CI build, untagged | step 3 |
| disk is fine, uploads still fail | direct memory / heap, not disk | step 4 |

## 1. Make cleanup actually happen

```bash
# list the tasks and whether they run
curl -s -u admin:… "$NEXUS_URL/service/rest/v1/tasks" \
  | python3 -c 'import sys,json
for t in json.load(sys.stdin):
    print(f"{t[\"name\"]:<45} {t.get(\"type\")}  last={t.get(\"lastRunResult\")}")'

# run one now (Get task id from the list above)
curl -s -u admin:… -X POST "$NEXUS_URL/service/rest/v1/tasks/<id>/run"
```

Policies that are safe to tighten immediately:

| Repo | Tighten to | Risk |
|---|---|---|
| `docker-proxy` | 30 days since download | none: re-fetchable |
| `npm-proxy`, `pypi-proxy` | 90 days | a cold build after the purge is slower, not broken |
| `maven-central` | 180 days | same |
| `docker-hosted` | delete untagged older than 14 days | keep the last N tags per image name |
| hosted release repos | **never** | that is the record of what shipped |

## 2. Compact (this is the step people skip)

```
Admin → Tasks → Create task → "Admin - Compact blob store" → choose the store
```

or via the API; then watch the task log for bytes freed. Without it, `df` does not
move and everyone concludes "Nexus is lying".

| Detail | Why |
|---|---|
| run after cleanup, not before | compaction only reclaims what cleanup marked |
| it is I/O heavy | off-hours, and expect uploads to slow |
| one store at a time | two concurrent compactions is how the DB gets unhappy |

## 3. The docker growth problem

Containers produce layers on every build. Two levers:

```bash
# 1. cleanup policy on docker-hosted: delete untagged manifests after 14 days
# 2. cap the number of retained tags per image (CI-side: keep last 10 SHAs)
```

If docker is the bulk of the disk and policies cannot keep up, move that blob store
to S3 (`object-storage/silo/`) instead of growing the node: cache capacity stops being a host
problem, and the node's failure domain stops mattering for the cache.

## 4. Disk fine, uploads failing

```bash
journalctl -u nexus -n 100 | grep -iE 'outofmemory|direct memory|heap'
# heap: raise NEXUS_JVM_HEAP; direct memory: raise NEXUS_JVM_DIRECT
```

Large docker layers use **direct** memory; a multi-gigabyte push with a 512 MB
direct buffer fails with a message that looks like a network timeout. Restart after
changing the env file (`systemctl restart nexus`).

## 5. Emergency: nothing left to delete

| Option | Cost |
|---|---|
| purge an old proxy (npm/pypi) entirely | rebuild time on next use; correct answer in most cases |
| add a volume and move the blob store | `Admin → Blob Stores`, needs a maintenance window |
| move the docker proxy store to S3 | same window, permanent fix |
| delete the `raw-uploads` repo's stale prefixes | check with the owners first |

Never delete inside `/var/lib/nexus/blobs` by hand. The layout is content-addressed
and the database will point at files that no longer exist; the result is a repo full
of 500s, not free space.

## 6. After recovery

```bash
./scripts/nexus-audit.sh                       # expect: no failures
./scripts/nexus-verify-cache.sh --format npm --package lodash --version 4.17.21
```

Record: what filled it, which task had been failing, and how long the gap was
between cleanup and compaction. A repository manager that reaches 90% once will do
it again in six weeks unless the policy changed.
