# 03 — Replication: one namespace, two silos

There are two different things called "replication" here, and choosing the wrong
one is the difference between a warm second copy and a synchronous dependency you
cannot survive.

| | **Site replication** | **Bucket replication** |
|---|---|---|
| Direction | bidirectional (active-active) | one-way per bucket |
| Scope | **all** buckets on both sites | the buckets you name |
| IAM | users, groups, policies, STS replicated | not replicated |
| Bucket metadata | versioning, object lock, tags, ILM rules synced | partially |
| Delete semantics | delete markers replicate (deletions propagate) | configurable |
| Setup command | `mc admin replicate add` | `mc replicate add` (needs an ARN) |
| Good for | "both sites are the same service" | "only backups/logs need a second copy" |

**This platform uses site replication.** An application must be able to point at
either site and see the same buckets, the same keys and the same permissions —
that is a namespace property, not a per-bucket one. Bucket replication is kept for
the cases where it is genuinely better (see the decision table at the end).

## What site replication actually does

```
silo-a ────────────── async, per-object, version-aware ──────────────▶ silo-b
   │  1. object written locally, acknowledged to the client            │
   │  2. replication target queue → worker → PUT to the peer           │
   │  3. peer stores it with the original version id + site tag        │
   ▼                                                                   ▼
 client gets 200 immediately                                  object appears (lag seconds-minutes)
```

| Property | Reality |
|---|---|
| consistency | **eventual**; a read at site B right after a write at site A can miss |
| RPO | replication lag (seconds normally, minutes under load, hours after a site outage) |
| conflicts | two sites writing the same key produce two versions; the newest timestamp wins once both propagate — versioning is what makes that recoverable |
| deletions | delete markers replicate: deleting an object at one site deletes it at the other (this is expected; use **object lock** where deletions must be impossible) |
| IAM | users/policies created on either site appear on the other — so an admin mistake propagates too |
| requirement | **versioning must be enabled**; both sites must run a compatible MinIO release family |
| transport | S3 API over TLS between sites (here: through the WireGuard link) |

## Setting it up (the order matters)

```bash
# 0. two aliases from one machine that can reach both sites
mc alias set silo-a https://s3a.lab.internal:9000 "$SILO_A_KEY" "$SILO_A_SECRET"
mc alias set silo-b https://s3b.lab.internal:9000 "$SILO_B_KEY" "$SILO_B_SECRET"

# 1. both sites must have identical bucket sets and versioning enabled
for a in silo-a silo-b; do
  mc mb --ignore-existing "$a/pg-backups"
  mc version enable "$a/pg-backups"
done

# 2. join them as one site-replication group (bidirectional)
mc admin replicate add silo-a silo-b

# 3. verify: sites, buckets, and the per-bucket lag
mc admin replicate info silo-a
mc admin replicate status silo-a
```

`mc admin replicate add` replicates IAM and bucket config first, then objects.
Watch the initial sync in `mc admin replicate status`: the "Pending Size" column
is the queue, and on a new pair it is the entire dataset.

| Step | Failure mode | Fix |
|---|---|---|
| aliases | wrong endpoint/TLS name | `mc alias set` with the exact certificate name |
| versioning | replication refuses to start | `mc version enable` on **both** sides for every bucket |
| add | "site already part of a replication group" | `mc admin replicate rm` first if re-building the pair |
| initial sync | appears stuck at a large pending size | it is throughput-bound; check the tunnel and the heal/replication workers |

## RPO, lag and what "replicated" means

```bash
mc admin replicate status silo-a        # per-bucket: pending size/count, replica count
mc replicate status silo-a/pg-backups   # per-bucket detail, including failed objects
mc admin replicate resync status silo-a
```

| Signal | Meaning | Action |
|---|---|---|
| pending size ≈ 0 | caught up | none |
| pending size growing for > 15 min | link slow, or one site under heal | check `wg show`, `mc admin info`; throttle heals |
| failed objects > 0 | target rejects some objects (policy, size, lock) | `mc replicate status` → fix policy/lock, they retry |
| lag jumps after an outage | a site was down and the queue was lost | **resync** (below) |

`Pending Size` is your real RPO. Alert on it, not on "replication enabled = yes".

## When a site goes away and comes back

| Duration | Behaviour | Action |
|---|---|---|
| seconds–minutes | queue holds, replication catches up | none |
| hours | queue holds (memory/disk permitting), replay slower | watch pending size drain |
| days, or queue lost | replication cannot prove continuity | `mc admin replicate resync start silo-a silo-b`, then watch status |
| one site rebuilt from scratch | new empty cluster, same name | remove the site from the group, re-add, then resync |

```bash
# resync: re-walks the namespace on both sides and re-queues what is missing
mc admin replicate resync start silo-a silo-b
mc admin replicate resync status silo-a   # wait for "Completed"
```

Resync is expensive: it compares metadata for every object. Run it off-peak and
expect the tunnel to be busy. It also **does not** restore objects that were
deleted on both sides — that is what versioning and object lock are for.

## Failover and promotion

There is no leader to elect: site replication is active-active, and each site is
already writable. "Failover" is a **client-side** act.

| Step | Command / action |
|---|---|
| 1. confirm the surviving site is healthy | `mc admin info silo-b`, `mc ready silo-b` |
| 2. point clients at the surviving name | DNS: `s3.lab.internal` → site B VIP, or change the app's endpoint |
| 3. verify credentials still work | IAM is replicated, so keys issued before the outage still work at B |
| 4. accept the RPO | objects written at A after the last replicated version are only at A |
| 5. when A returns | resync, then optionally fail back (a DNS change) |

| Anti-pattern | Why it hurts |
|---|---|
| automatic DNS failover on health check alone | a lagging site served as "primary" silently returns stale objects |
| writing to both sites for the same object | two versions, last-timestamp wins; recoverable but confusing |
| failing back immediately | the returning site must finish resync, or you fail back to an older view |

## Bucket replication: when it is the better tool

Use `mc replicate` (one-way) instead of site replication when:

| Situation | Why one-way wins |
|---|---|
| only backups need an offsite copy | no need to replicate app buckets or IAM |
| legal/regulatory isolation | the second site must not be able to write back |
| expensive link, selective data | prefix/tag filters (`--prefix logs/`, `--tags class=archive`) |
| many destinations | one bucket → three remotes with priorities |
| a different engine on the far side | bucket replication speaks plain S3; site replication requires MinIO peers |

```bash
# target first (returns the ARN you need)
ARN=$(mc admin bucket remote add silo-a/pg-backups \
      https://backup-user:secret@s3b.lab.internal:9000/pg-backups \
      --service replication --region us-east-1 | awk '{print $NF}')

# then the rule: one-way, delete markers replicated, existing objects included
mc replicate add silo-a/pg-backups \
   --remote-bucket "arn:minio:replication:us-east-1:pg-backups:$ARN" \
   --replicate "delete,delete-marker,existing-objects" \
   --priority 1

mc replicate status silo-a/pg-backups
```

| Flag | Effect |
|---|---|
| `delete` / `delete-marker` | propagate deletions (needed for an exact mirror; omit for append-only archives) |
| `existing-objects` | include objects already in the bucket when the rule is created |
| `metadata-sync` | keep tags/metadata in step (`mc replicate update --replicate metadata`) |
| `--prefix` | replicate only a prefix — the cheap way to copy one tenant |
| `--priority` | ordering when several targets exist |

## Rules of thumb

1. **Versioning is not optional** — for either mode. Without it there is nothing to
   replicate and nothing to recover.
2. **Replication is not backup.** It faithfully copies deletes and corruption. The
   protection against those is `object lock` + versioning + a third, offline copy
   (see `05-security.md` and `../runbooks/ransomware.md`).
3. **Watch the lag, not the checkbox.** `mc admin replicate status` pending size is
   the only honest RPO number.
4. **After any long split, resync.** A queue that lost its continuity cannot be
   trusted to have caught up.
