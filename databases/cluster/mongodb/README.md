# mongodb — cluster (three-member replica set)

`rs0` with three data-bearing members, keyfile auth, and the application writing with
`w:majority`. This is the **availability and durability** problem; single-node is the
"transactions without a cluster" problem.

## PSS, PSA and the arbiter trap

| Topology | Data copies | Voters | Survives | Cost |
|---|---|---|---|---|
| **PSS** (here) | 3 | 3 | one node loss, still 2 copies | 3× storage |
| PSA | 1 primary + 1 secondary + arbiter | 3 | one node loss → **one copy left** | 2× storage |
| PSSS (4) | 4 | 4 | one loss, one spare voter | 4× storage |

An arbiter votes but stores nothing. With PSA, losing a data node leaves exactly one copy and
`rs.status()` still says `healthy` — the replica set protects *availability*, not your data.
That is why this directory is PSS and why the third node has a volume.

## What actually decides correctness here

| Setting / behaviour | Why it matters |
|---|---|
| `writeConcern: {w:"majority", j:true}` | an acknowledged write is on a majority **and** journaled. `w:1` is a write that a failover silently eats |
| `readPreference: primary` | secondary reads can be arbitrarily stale; `secondaryPreferred` under load is how "the document disappeared" tickets happen |
| elections (Raft-like, majority vote) | ~1–10 s failover. No sentinel, no external arbiter — the members vote |
| `priority` per member | 2/1/1 here, so the same host usually wins and write latency is predictable; `priority: 0` makes a member unelectable (the right setting for a DR member) |
| oplog size / window | a member that falls further behind than the window needs a **full resync**, not a catch-up. The window is `oplog.rs.stats().maxSize` |
| `retryWrites=true` | makes a driver retry a write across an election instead of surfacing an error to the application |
| `readConcern: "majority"` | a read that cannot see a write which has not reached the majority — the pairing with `w:majority` |

A replica set without `w:majority` is a replica set with a data-loss story attached to every
failover.

## Verify

```bash
docker compose up -d
./scripts/init-replica.sh                # generate keyfile, initiate rs0, create admin

./scripts/check-replica.sh               # one primary, lag per member, oplog headroom
#   members: mongo-1:27017 PRIMARY, mongo-2:27018 SECONDARY, mongo-3:27019 SECONDARY
```

Direct checks, when a dashboard is not enough:

```bash
# who is primary, and does everyone agree?
docker compose exec mongo-1 mongosh -u admin -p "$MONGO_ADMIN_PASSWORD" --authenticationDatabase admin \
  --quiet --eval 'const s=rs.status(); print(s.set, s.members.map(m=>m.name+"="+m.stateStr).join(" "))'

# does a majority-acknowledged write block? (it must, with one member down)
docker compose exec mongo-1 mongosh -u admin -p "$MONGO_ADMIN_PASSWORD" --authenticationDatabase admin \
  --quiet --eval 'printjson(db.getSiblingDB("app").t.insertOne({a:1},{writeConcern:{w:"majority",j:true}}))'

# the number that predicts a full resync: how far back does the oplog go?
docker compose exec mongo-1 mongosh --quiet --eval \
  'const o=db.getSiblingDB("local").oplog.rs; print((o.stats().maxSize/1073741824).toFixed(1)+" GiB window")'
```

## Failover drill

```bash
# step the primary down voluntarily - this is what a rolling upgrade does
docker compose exec mongo-1 mongosh -u admin -p "$MONGO_ADMIN_PASSWORD" --authenticationDatabase admin \
  --quiet --eval 'rs.stepDown(30)'

./scripts/check-replica.sh        # a different member is PRIMARY within seconds
# mongo-1 is now SECONDARY and rejoins; it does NOT reclaim the role immediately.
```

`rs.stepDown()` is also the first step of a major-version upgrade: step down, upgrade the
secondaries one at a time, step down again to move the primary, upgrade it. The order that
fails is upgrading the primary first — a mixed-version set refuses to elect.

## What is not here

- **Sharded cluster** (config servers + mongos + shards) — the horizontal answer, and a
  different operational model. It is a decision about the data model first (shard key choice is
  irreversible without a migration).
- **TLS between members** — `net.tls.*` plus a CA; the keyfile covers authentication, not
  transport encryption.
- **Cross-site DR member** — one member in another region with `priority: 0` is a legitimate
  shape, but the oplog window must be sized for the WAN latency, and `w:majority` across sites
  is a latency decision, not a durability freebie.

## Related

- [`../../single-node/mongodb`](../../single-node/mongodb) — one member, same config surface,
  plus why even a single node should be a replica set.
- [`../redis`](../redis) — the other replicated store here, where failover is decided by
  external sentinels rather than by the members themselves.
- [`../../../helm/charts/mongodb`](../../../helm/charts/mongodb) — the same topology on
  Kubernetes: a StatefulSet with `architecture: replicaset`.
