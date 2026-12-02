# 01 — Architecture: one JVM, one blob store, one database

Nexus is smaller than it looks: a Java process, a blob store, and an embedded
database that ties them together. Almost every operational failure maps to one of
those three.

## What runs

```
systemd: nexus.service
└── JVM (Java 17)
    ├── Jetty  :8081  HTTP API + UI  (+ :8443 TLS if configured here)
    ├── Jetty  :5000  docker connector (optional, see 02)
    ├── embedded database  (metadata, security, task state)
    ├── blob store(s)      (file on local disk, and/or S3)
    └── task scheduler     (cleanup, compaction, metadata rebuild, backups)
```

| Port | Purpose | Exposure |
|---|---|---|
| 8081 | UI + REST API | nginx only (never directly to clients) |
| 8443 | public HTTPS (via nginx or Nexus itself) | CI runners + developers |
| 5000 | docker registry connector (optional) | nginx `stream` proxy, or path mode |
| 8081 + `/service/metrics/prometheus` | metrics | Prometheus, with a metrics token |

The process is stateful and single-instance in the community edition. That single
fact drives: why HA is a Pro feature, why backups are export-based, and why an
upgrade is a maintenance window rather than a rolling deploy.

## Sizing

| Resource | Rule of thumb | This platform |
|---|---|---|
| heap | 4 GiB for a team cache, 8 GiB for heavy maven/docker use, never above ~50% of RAM | `-Xms4g -Xmx4g` in `config/nexus.env.example`, plus `MaxDirectMemorySize` for large uploads |
| disk | blob store ≫ everything else; see the disk math in `02-repository-layout.md` | 500 GiB local (blob store), or S3 |
| CPU | 2–4 vCPU is enough; tasks are I/O bound | 4 |
| file descriptors | many concurrent uploads/downloads | `LimitNOFILE=65536` in the unit |

Two JVM details that cause real incidents:

- **`-Xms` = `-Xmx`** avoids heap resizing pauses at random times of day.
- **Direct memory** (not heap) is used for large uploads; a 2 GB multi-gigabyte
  docker layer with a small `MaxDirectMemorySize` fails with an OOM that looks like
  a network problem.

## Blob stores: where the bytes live

| Store | Type | Use |
|---|---|---|
| `default` | file, `/var/lib/nexus/blobs`, XFS/ext4 | default; simplest, fastest locally |
| `silo-cold` | S3 (the `object-storage/silo/` stack in this monorepo) | big proxies (docker/maven) or a second copy; survives losing the node |

Rules that matter:

- **Never put a blob store on NFS.** Nexus expects POSIX semantics with reliable
  locking; NFS gives you corrupted blobs and "file not found" on assets that exist.
- **One blob store can back many repositories**, and that is normal (dedupe between
  formats is not expected, but space accounting is shared).
- **Deleting content does not free space** until the blob store is compacted.

```bash
# what is in each store, from the API
curl -s -u admin:… https://nexus.lab.internal:8443/service/rest/v1/blobstores \
  | python3 -m json.tool
```

## The embedded database (and what it means for backups)

Nexus keeps metadata, security and task state in a database it manages itself.

| Consequence | What to do |
|---|---|
| copying files under a running instance gives a corrupt backup | use the **export task** (Admin → Tasks → *Export databases for backup*) |
| the DB and blob store must be restored **together, same version** | a restore drill that only restores one of them is not a drill |
| an abrupt kill can leave the DB needing recovery | stop the service cleanly; `systemctl stop` waits, `kill -9` does not |
| running out of disk kills the DB before the blobs | alert on filesystem usage, not just blob store usage |

## Tasks: the scheduler is the maintenance engine

| Task | What it does | Frequency |
|---|---|---|
| *Cleanup repositories* (per format) | applies cleanup policies, deletes old non-release assets | daily |
| *Compact blob store* | actually reclaims deleted space | weekly, after cleanup |
| *Rebuild maven/npm/pypi metadata* | regenerates indexes after corrupt metadata | on demand |
| *Invalidate cache* (per repo) | clears negative cache / metadata | after an upstream publish |
| *Export databases for backup* | consistent DB dump for the backup set | daily |
| *Repository health check* (if available) | HEAD-requests a sample of proxy content | weekly |

Task failures are silent unless monitored: a cleanup task that has failed for three
weeks is how a blob store reaches 100%.

## REST and the scripting API

Everything in this repo is provisioned through two surfaces:

```bash
# REST: read state, create simple objects
curl -s -u admin:… https://nexus.lab.internal:8443/service/rest/v1/repositories | jq '.[].name'

# Scripting: arbitrary Groovy, uploaded then run (this is what repos.groovy does)
curl -s -u admin:… -X POST -H 'Content-Type: application/json' \
  -d "{\"name\":\"repos\",\"type\":\"groovy\",\"content\":\"$(base64 -w0 config/repos.groovy)\"}" \
  https://nexus.lab.internal:8443/service/rest/v1/script
curl -s -u admin:… -X POST https://nexus.lab.internal:8443/service/rest/v1/script/repos/run
```

| Surface | Use | Caution |
|---|---|---|
| REST v1 | inventory, tasks, blob stores | stable across versions |
| Scripting API | repository/role/policy creation | **unauthenticated Groovy is root on the server** — restrict the privilege, remove the script after running |
| UI | reading, one-off checks | not reproducible |

## HA and the honest options

| Option | What it gives | Cost |
|---|---|---|
| **single instance + fast restore** (this design) | simple, one writer, restore from backup in minutes | a maintenance window on failure |
| **Nexus Pro HA** (licensed) | active-active behind a load balancer, shared blob store and clustered DB | license + a second node + a real DB |
| **two independent instances** | one per site, no shared state | clients must be pointed at one; not a cache "cluster" |
| **read-only replicas** | not a product feature | do not invent it |

For this platform the cache is *rebuildable*: if the instance dies, CI can fall
back to direct upstream access for an hour. That is why a single instance is
acceptable here and would not be for a hosted-only repository of unique releases —
those live in git plus the silo.

## Upgrade path

```bash
# 1. read the release notes for the exact version pair - Nexus does not skip majors
# 2. checkpoint: export DB, snapshot the blob store filesystem
sudo systemctl stop nexus
sudo tar czf /backup/nexus-blobs-$(date +%F).tgz /var/lib/nexus/blobs
# 3. swap the distribution, keep the same data directory, start
sudo systemctl start nexus
curl -sf http://127.0.0.1:8081/service/rest/v1/status && echo ok
```

| Rule | Reason |
|---|---|
| back out the same way you came in | keep the previous distribution directory until the new one serves traffic |
| one version at a time across majors | documented upgrade paths, not "latest" |
| never upgrade while a cleanup/compaction task runs | half-applied DB migrations during a task is the worst combination |

## Failure map

| Symptom | Layer | First command |
|---|---|---|
| 503 from nginx, no upstream | process | `systemctl status nexus`, `journalctl -u nexus -n 100` |
| UI loads, artifacts 404 | blob store / repo state | `nexus-audit.sh`, check blob store path exists and is mounted |
| uploads fail at 100% | direct memory / disk | `df -h`, heap log, `MaxDirectMemorySize` |
| everything slow, high load | compaction/cleanup task or full disk | `ps`, task list, `df -h` |
| task "Cleanup" failed repeatedly | policy or metadata | task log in the UI, then *Rebuild* metadata |
| DB will not start after a crash | embedded DB | restore latest export; do not "repair" by hand |
