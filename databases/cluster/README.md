# cluster — when one node is not enough

Multi-node topologies, split by engine. These are **not** what you start with: read
[`../README.md`](../README.md), and pick this directory only when a restore you have
actually timed no longer fits your RTO.

The point of this directory is not the YAML. It is the answer to *"the primary just
died, what exactly do I type, in what order, and what will it cost?"*

## What's inside

| Area | PostgreSQL | MariaDB / Galera |
|---|---|---|
| Topology | primary + streaming standby (`pg_basebackup -R`), optional Patroni for automatic failover | 3 nodes, multi-master, `mariabackup` SST, MaxScale/HAProxy in front |
| Bootstrap | `postgres/scripts/replica-bootstrap.sh` (idempotent, waits for primary, writes `standby.signal`) | `--wsrep-new-cluster` on node 0, then join, with quorum rules documented |
| Health check | `postgres/scripts/check_replication.sh` — state, lag bytes, inactive slots | `mariadb/scripts/check_galera.sh` — cluster status/size, queue, flow control, cert failures, node state |
| Alerts | 12 rules: replica gone, lag, WAL dir growth, connections, deadlocks, idle-in-txn, autovacuum starvation, stale backup | 9 rules: not-Synced, size degraded, quorum lost, flow control, recv queue, cert failures, connections, slow queries |
| Restore | logical drill + pgBackRest physical + PITR recipe | logical drill + mariabackup physical + binlog PITR |
| Failover | [`../runbooks/postgres-failover.md`](../runbooks/postgres-failover.md) — planned and unplanned, including why you never just restart the old primary | [`../runbooks/galera-node-recovery.md`](../runbooks/galera-node-recovery.md) — IST vs SST vs bootstrap, and the "most advanced node" rule |

```
postgres/   docker-compose.yml · init/ · scripts/ · pgbackrest.conf · pgbouncer.ini · patroni/patroni.yml
mariadb/    docker-compose.yml · galera.cnf · galera-secrets.cnf · maxscale.cnf · haproxy.cfg · init/ · scripts/
```

## The two designs fail differently — this is the whole point

| | Postgres streaming + Patroni | MariaDB Galera |
|---|---|---|
| replication | physical WAL shipping, one writer | logical, every node applies every write |
| write latency | one commit, replicated asynchronously | certified on **all** nodes before commit → latency = slowest node |
| failover | a promotion decision, needs a quorum service | no decision: any surviving node writes if it has quorum |
| split brain | prevented by etcd/Consul quorum | prevented by Galera's own quorum (≥ 2/3) |
| divergent data | impossible on the promoted node (single timeline) | possible: `wsrep_sst` / node rejoin needs a full state transfer |
| worst failure | etcd quorum lost → no automatic promotion, manual | 1 of 3 down → cluster read-only until it returns or is forced |
| good for | read scaling + one failover target | write-anywhere, small datasets, low write rate |

Galera's synchronous certification is why a 3-node cluster can be *slower* than a
single node: every commit pays the slowest node's round trip. Postgres async streaming
is fast and loses the last few transactions on failover — accept it, or turn on
`synchronous_commit` with a sync standby and pay the same latency tax.

## Design decisions worth arguing about

- **`synchronous_commit=on` with a sync standby.** Planned failover loses zero
  transactions. The cost is latency on the commit path; the alternative is measuring
  your data loss after the fact.
- **`hot_standby_feedback=on`.** The standby tells the primary about its oldest
  snapshot, so a long read on the replica cannot cause vacuum to remove rows it still
  needs. Without it you get `canceling statement due to conflict with recovery`
  during reporting queries.
- **Inactive replication slots are an alert, not a note.** A slot for a dead replica
  retains WAL forever and fills the disk — `PostgresInactiveSlotRetainingWal` fires
  at 30 minutes.
- **`max_lag_on_failover=1MiB`** in the Patroni config: refuse to promote a badly
  lagged node instead of silently losing data.
- **Galera `wsrep_sync_wait=1`.** Read-your-writes on every SELECT. It costs latency;
  turning it off means the app reads stale rows from another node and you find out
  from the bug report.
- **Bootstrap is a deliberate act.** `--wsrep-new-cluster` lives only in the compose
  file for node 0, and the runbook puts the "most advanced node" check first.
- **`innodb_flush_log_at_trx_commit=2`.** Galera already group-commits and owns
  durability; `1` doubles fsync cost for no safety gain in this topology.
- **PgBouncer stays outside compose.** It belongs next to the application; putting it
  in the DB stack teaches the wrong deployment shape.

## The proxy is not optional

Applications must never learn a database hostname. `pgbouncer.ini`, `maxscale.cnf` and
`haproxy.cfg` exist for that reason: a failover that requires editing an app's
connection string is a failover you will do by hand at 03:00.

| Proxy | For | Gotcha |
|---|---|---|
| PgBouncer | Postgres, transaction pooling | `SET`, advisory locks and `LISTEN/NOTIFY` break in transaction mode; use session mode for those |
| HAProxy | MariaDB, TCP balancing + health checks | `mysql-check` needs a user that can connect; a stale `ONLINE` routes to a stalled node |
| MaxScale | MariaDB, read/write split, Galera-aware | another component to patch and monitor, with its own failover module |

## Drills, not hopes

| Runbook | Exercise |
|---|---|
| [`postgres-failover.md`](../runbooks/postgres-failover.md) | promote the replica, measure RTO, prove the app reconnects through PgBouncer |
| [`galera-node-recovery.md`](../runbooks/galera-node-recovery.md) | kill a node, recover it with SST, handle the read-only cluster case |
| [`restore-drill.md`](../runbooks/restore-drill.md) | dump → destroy → restore → verify row counts (both engines) |

## Verification status

| Check | Status |
|---|---|
| `docker compose config` for both stacks (incl. the `proxy` profile) | passing |
| `promtool check rules` on all 21 alert rules | passing (12 + 9) |
| `shellcheck` on all scripts and the init hook | passing |
| End-to-end run (containers up, replication streaming, SST observed) | **not executed** — Docker Hub is unreachable from the authoring environment (`registry-1.docker.io` → 403). Run `make pg-up && make pg-status` before trusting it, and file what breaks. |

That last row is why the health-check scripts exist: the first thing you run after
`up` is the thing that tells you whether the topology is real. The single-node stacks
*are* executed — see each directory's README for the actual `select version()` output.
