# db-ha-playbooks

Two database topologies you can actually run, plus the operational writing that
makes them survivable: **PostgreSQL streaming replication** and a **3-node MariaDB
Galera cluster**, each with replication health checks, Prometheus alert rules,
and drill scripts for failover and restore.

The point of this repo is not the YAML. It is the answer to *"the primary just
died, what exactly do I type, in what order, and what will it cost?"*

## What's inside

| Area | PostgreSQL | MariaDB / Galera |
|---|---|---|
| Topology | primary + streaming standby (`pg_basebackup -R`), optional Patroni for automatic failover | 3 nodes, multi-master, `mariabackup` SST, MaxScale/HAProxy in front |
| Bootstrap | `scripts/replica-bootstrap.sh` (idempotent, waits for primary, writes `standby.signal`) | `--wsrep-new-cluster` on node 0, then join, with quorum rules documented |
| Health check | `scripts/check_replication.sh` — state, lag bytes, inactive slots | `scripts/check_galera.sh` — cluster status/size, queue, flow control, cert failures, node state |
| Alerts | 12 rules: replica gone, lag, WAL dir growth, connections, deadlocks, idle-in-txn, autovacuum starvation, stale backup | 9 rules: not-Synced, size degraded, quorum lost, flow control, recv queue, cert failures, connections, slow queries |
| Restore | logical drill + pgBackRest physical + PITR recipe | logical drill + mariabackup physical + binlog PITR |
| Failover | `runbooks/postgres-failover.md` — planned and unplanned, including why you never just restart the old primary | `runbooks/galera-node-recovery.md` — IST vs SST vs bootstrap, and the "most advanced node" rule |

## Quick start

```bash
cp .env.example .env            # then change every password
make pg-up                      # primary :5432, replica :5433 (read-only)
make pg-status

make galera-up                  # bootstraps mariadb-0, then joins 1 and 2
make galera-status
make galera-proxy               # MaxScale: RW :4006, RO :4008

make validate                   # compose model + promtool rules + shellcheck
```

Project layout, ports, and the pieces that are deliberately NOT containers:

```
postgres/   docker-compose.yml · init/ · scripts/ · pgbackrest.conf · pgbouncer.ini · patroni/patroni.yml
mariadb/    docker-compose.yml · galera.cnf · galera-secrets.cnf · maxscale.cnf · haproxy.cfg · init/ · scripts/
runbooks/   postgres-failover.md · galera-node-recovery.md · restore-drill.md
```

| Service | Port | Notes |
|---|---|---|
| pg primary | 5432 | `synchronous_commit=on`, `wal_keep_size=512MB` |
| pg replica | 5433 | hot standby, `hot_standby_feedback=on` |
| PgBouncer | 6432 | transaction pooling, config provided, **not** a compose service by design |
| MariaDB 0 | 3306 | publishes the port; 4444 SST / 4567 replication / 4568 IST internally |
| MaxScale | 4006 / 4008 | read-write split / read-only, `transaction_replay=true` |

## Design decisions worth arguing about

- **`synchronous_commit=on` with a sync standby.** Planned failover loses zero
  transactions. The cost is write latency on the commit path; the alternative is
  measuring your data loss after the fact.
- **`hot_standby_feedback=on`.** The standby tells the primary about its oldest
  snapshot, so a long read on the replica cannot cause vacuum to remove rows it
  still needs. Without it you get `canceling statement due to conflict with
  recovery` during reporting queries.
- **Inactive replication slots are an alert, not a note.** A slot for a dead
  replica retains WAL forever and fills the disk — `PostgresInactiveSlotRetainingWal`
  fires at 30 minutes.
- **`max_lag_on_failover=1MiB` in the Patroni config.** Patroni refuses to promote
  a badly lagged node instead of silently losing data.
- **Galera `wsrep_sync_wait=1`.** Read-your-writes on every SELECT. It costs
  latency; turning it off means your app reads stale rows from another node and
  you find out in the bug report.
- **Bootstrap is a documented, deliberate act.** `--wsrep-new-cluster` lives only
  in the compose file for node 0, and the runbook explains why the "most advanced
  node" check comes first.
- **`innodb_flush_log_at_trx_commit=2`.** Galera already group-commits and owns
  durability; `1` doubles fsync cost for no safety gain in this topology.
- **PgBouncer stays outside compose.** It belongs next to the application, and
  putting it in the DB stack teaches the wrong deployment shape.

## Verification status

Be sceptical of repos that claim everything works. What is actually checked here:

| Check | Status |
|---|---|
| `docker compose config` for both stacks (incl. `proxy` profile) | passing |
| `promtool check rules` on all 21 alert rules | passing (12 + 9) |
| `shellcheck` on all scripts and the init hook | passing |
| SQL/config syntax review | done by hand, not executed |
| End-to-end run (containers up, replication streaming, SST) | **not executed in the authoring environment** — no Docker Hub access there. Run `make pg-up && make pg-status` before trusting it in production, and file what breaks. |

That last row is why the health-check scripts exist: the first thing you run
after `up` is the thing that tells you whether the topology is real.

## Alert rules

`postgres/alerts.yml` and `mariadb/alerts.yml` are plain Prometheus rule files —
drop them into any Prometheus (see `observability-stack` for the full monitoring
environment they were written against) and they validate with
`promtool check rules`.

## License

MIT
