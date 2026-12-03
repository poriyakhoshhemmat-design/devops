# mongodb — single node

**Image:** `mongo:7.0`, run as a **one-member replica set** (`rs0`) with keyfile auth.
**Port:** 27017, bound to loopback.

The single most useful thing to know about this directory: **it is not a standalone.** A
standalone MongoDB cannot run multi-document transactions, cannot serve change streams,
cannot do retryable writes, and cannot produce a consistent `--oplog` dump of a live server.
All four come free with a one-member replica set, and the day you add a second node is one
`rs.add()` instead of a migration.

## The settings that matter

| Setting | Value | Why |
|---|---|---|
| `--replSet rs0` | on, one member | transactions, change streams, retryable writes, `mongodump --oplog` |
| `--keyFile` + `--auth` | keyfile, mode 0400 | internal member auth; required the moment a second member joins |
| `--bind_ip_all` + loopback port publish | container reachable, host-only | an internet-facing unauthenticated mongod is a ransom target |
| memory limit | 2g, WiredTiger cache | cache is ~50% of (RAM − 1 GiB); on a 2 GiB container the journal needs the rest |
| `stop_grace_period: 60s` | | WiredTiger checkpoints; SIGKILL mid-checkpoint means journal recovery or `--repair` |
| healthcheck | `db.adminCommand({ping:1})` | tests the server, not the credentials — a wrong password must not look like a dead database |

## The four failure modes worth knowing before you need them

1. **`WiredTiger` cache vs the container limit.** Default cache is half of available RAM minus
   1 GiB. If the container is limited to 2 GiB and the host has 64 GiB, older versions read
   the host figure and the OOM killer ends the conversation. 7.0 is cgroup-aware; set
   `storage.wiredTiger.engineConfig.cacheSizeGB` explicitly once the working set is known.
2. **Write concern.** `w:1` acknowledges after the primary writes — a failover loses those
   writes silently. `w:majority` + `journal:true` is the setting that makes an acknowledged
   write durable. On a one-member set, majority is still one member, so **this configuration
   protects against process crash, not against disk loss**: that is what replication and
   backups are for.
3. **Oplog too small.** The oplog is a capped collection. If a replica falls behind further
   than the window (default ~5% of free disk, often a few hours), it needs a full resync. Size
   it for the longest outage you tolerate, not the default.
4. **Backup inconsistency.** `mongodump` without `--oplog` on a live server produces a set of
   collections read at different moments. The restore "works" and the data is subtly wrong.
   `scripts/backup.sh` uses `--oplog` and verifies the archive is not empty.

## Verify

```bash
docker compose up -d
./scripts/init-replica.sh                    # initiate + create admin user (once)

# state, not vibes
docker compose exec mongo mongosh -u admin -p "$MONGO_ADMIN_PASSWORD" --authenticationDatabase admin --quiet \
  --eval 'const s=rs.status(); print(s.set, s.members.map(m=>m.name+"="+m.stateStr).join(","))'
#   rs0 localhost:27017=PRIMARY

# the oplog window, in hours - the number that decides whether a replica can catch up
docker compose exec mongo mongosh --quiet --eval \
  'print((db.getSiblingDB("local").oplog.rs.stats().maxSize/1073741824).toFixed(1) + " GiB")'

# is a write actually durable? ask for the opinion of the majority and journal
docker compose exec mongo mongosh -u admin -p "$MONGO_ADMIN_PASSWORD" --authenticationDatabase admin --quiet \
  --eval 'db.getSiblingDB("app").t.insertOne({x:1},{writeConcern:{w:"majority",j:true}}); print("acked")'
```

## Backup and restore

```bash
./scripts/backup.sh --keep 7
# restore (into an empty database):
mongorestore --uri="mongodb://admin:***@localhost:27017/admin?authSource=admin" \
  --oplogReplay --gzip --archive=/var/backups/mongodb/mongo-<stamp>.archive.gz
```

Restore into a scratch instance and count documents. The drill is the only evidence.

## Related

- [`cluster/mongodb`](../../cluster/mongodb) — three-member replica set: elections, write
  concern with real majority, and the failover drill.
- [`single-node/redis`](../redis) — the other "cache or database?" product, where the same
  question has a different answer.
- [`helm/charts/mongodb`](../../../helm/charts/mongodb) — the Kubernetes form of the same
  decisions (replica set via a StatefulSet, keyfile or auth via a Secret).
