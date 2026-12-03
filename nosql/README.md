# nosql — no schema, no constraint, different failures

The other half of the data layer. Everything here is chosen for a *shape* of access that a
relational database makes awkward: sub-millisecond reads of a hot key, a queue, a session, a
document whose fields differ per record.

```
nosql/
├── single-node/     one container, one host — the default, and enough for most services
│   ├── redis/       7.4 — cache, queue or session store, and the three settings that decide which
│   └── mongodb/     7.0 — a ONE-MEMBER replica set, because a standalone cannot do transactions
├── cluster/         multi-node, when a failover must not be a page
│   ├── redis/       Sentinel: 3 data nodes + 3 sentinels, quorum 2
│   └── mongodb/     3-member replica set: PSS not PSA, w:majority, oplog window
└── Makefile
```

## Why these two, and where the line is

| | Redis | MongoDB |
|---|---|---|
| data model | key → string, list, set, hash, sorted set, stream | document (BSON), arbitrary nesting |
| the question it answers | "give me this value, now, and forget it when memory is tight" | "store this record whose fields I do not fully know yet" |
| durability | optional by design (it is a cache first) | the point: replicated, journaled, majority-acked |
| schema | none — the application owns the key layout | none — **and this is the risk**: no schema means no constraint |
| when it is the wrong tool | the data must survive without a source of truth behind it | you need joins, multi-document constraints, or a stable shard key from day one |

The boundary that matters in practice: **neither of these is a system of record by default.**
Redis is a cache unless you configure it as a queue and accept the durability cost. MongoDB is
a system of record only if you apply the discipline a relational schema would have enforced for
you — indexes, validation (`$jsonSchema`), and a shard key you thought about before the first
write.

## Choose the topology before the product

| | single-node | cluster |
|---|---|---|
| Redis | one process, one dataset, restart is a cold cache | Sentinel: one writer, N copies, automatic promotion |
| MongoDB | one member replica set: transactions + change streams, no failover | 3 members: elections, `w:majority` across nodes, real durability |
| RPO | since the last snapshot | 0 for majority-acknowledged writes |
| RTO | restore, or nothing (a cache) | seconds (election / sentinel promotion) |
| Cost | one container | 3 containers + (for Redis) 3 sentinels |
| Right for | internal tools, dev, staging, a rebuildable cache | anything where a lost write or a cold start is an incident |

**The honest default is single-node**, plus a source of truth behind the cache — or a tested
backup if MongoDB is genuinely the record. Move to `cluster/` when a timed restore no longer
fits the RTO, not because "HA" is on a checklist.

## What is deliberately not here

- **Redis Cluster** (sharded) — documented in [`cluster/redis/README.md`](cluster/redis/README.md),
  not deployed: it changes the key model, and any multi-key operation across slots breaks. It is
  a decision, not a scaling switch.
- **MongoDB sharding** — the same argument, with a worse failure mode: a bad shard key cannot be
  changed without a migration.
- **Cassandra, ClickHouse, Kafka** — they live where they belong: the operators are in
  [`helm/charts`](../helm/charts), and the wide-column / columnar / log-store reasons are
  different products with different guarantees.

## Run one

```bash
cd single-node/redis && docker compose up -d --wait   # then: redis-cli -a "$REDIS_PASSWORD" ping
cd cluster/redis     && docker compose up -d          # 3 data nodes + 3 sentinels
cd cluster/mongodb   && docker compose up -d          # then run scripts/init-replica.sh once
```

Each README ends with its own verification block, and the two cluster stacks ship a checker that
fails loudly rather than printing a green tick: `cluster/redis/scripts/check-redis-ha.sh` and
`cluster/mongodb/scripts/check-replica.sh`.

## Related

- [`../relational/`](../relational) — when the data has a shape you can write down, and the
  constraint is the feature.
- [`../helm/charts/`](../helm/charts) — the Kubernetes form of every stack here (`architecture:
  standalone | replication | replicaset`).
- [`../object-storage/`](../object-storage) — the third kind of storage: blobs, not records.
