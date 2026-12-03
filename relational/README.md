# relational — engines with a schema, and the drills that prove they work

The data layer where the shape of the data is knowable in advance: tables, constraints,
transactions, joins. Everything in this section assumes the schema is a **feature** — it
rejects the bad row, it enforces the foreign key, and it makes a restore a known quantity.

```
relational/
├── single-node/          one container, one volume, one host — the default
│   ├── postgresql/       Postgres 16
│   ├── mysql/            MySQL 8.4 LTS
│   ├── mariadb/          MariaDB 11.4 LTS
│   └── mssql/            SQL Server 2022
├── cluster/              multi-node HA, when the RPO/RTO actually demands it
│   ├── postgres/         16 + streaming replication + Patroni/PgBouncer configs
│   └── mariadb/          11.4 Galera 3-node + MaxScale/HAProxy
└── runbooks/             failover, node recovery, restore drills
```

The other half of the data layer is [`../nosql/`](../nosql) — Redis and MongoDB, where the
dogma is the opposite (no schema, and the application owns the invariants). Pick the section by
the question you are answering, not by fashion: "does this data have a shape I can write down,
and do I need the database to enforce it?" If yes, this is the section.

## Choose the topology before choosing the engine

| | single-node | cluster |
|---|---|---|
| RPO | last backup (minutes–hours) | 0 for commit-acknowledged writes |
| RTO | 15–60 min (restore + replay) | 10–60 s (automatic failover) |
| Cost | 1 VM, 1 volume | 3 VMs, 3 volumes, a proxy, a quorum service |
| Failure mode | the host dies → data is as old as the backup | split brain, divergent timelines, a proxy that lies about the primary |
| Operational burden | `docker compose up`, a backup cron | two more copies of every mistake, plus recovery at 03:00 |
| Correct for | internal tools, staging, dev, a service you can afford to restore | the ledger, auth, anything where a lost minute costs more than the third VM |

The honest default is **single-node plus tested backups**. A 3-node Galera cluster
nobody has failed over is less available than one node that restores in 20 minutes,
because the cluster fails in ways nobody has rehearsed. Move to [`cluster/`](cluster)
when a restore you have actually timed no longer fits your RTO — not because "HA" is
on a checklist.

## Engine map

| Engine | Directory | Why you would pick it | Watch out for |
|---|---|---|---|
| **PostgreSQL 16** | [`single-node/postgresql`](single-node/postgresql) | correctness, extensions, JSONB, real `SERIALIZABLE`; the best default for new work | no built-in connection pooler (add PgBouncer); VACUUM/bloat needs attention |
| **MySQL 8.4** | [`single-node/mysql`](single-node/mysql) | the most common web-app database, huge ecosystem, mature replication | InnoDB only; `mysql_native_password` removed in 8.4 — old clients break |
| **MariaDB 11.4** | [`single-node/mariadb`](single-node/mariadb) | MySQL-compatible, more storage engines, Galera built in, no Oracle licence question | not drop-in at the edges; `JSON` is an alias for `LONGTEXT` with a check |
| **SQL Server 2022** | [`single-node/mssql`](single-node/mssql) | T-SQL applications, SSRS/SSIS, AD-integrated auth | 2 GB RAM floor, amd64-only image, licence cost, no free HA tier |

Redis and MongoDB live in [`../nosql/`](../nosql) — they are a different trade, not a different
flavour of this one.

If the application already exists, the engine is decided. If it does not: **Postgres**
unless a vendor, an existing team skill or a specific feature says otherwise.

## Ports (fixed, so runbooks and firewalls stay simple)

| Engine | Host port | Notes |
|---|---|---|
| PostgreSQL (single) | 5432 | |
| PostgreSQL (cluster) | 5432 primary / 5433 replica | + 6432 for PgBouncer, config only |
| MySQL | 3306 | |
| MariaDB (single) | 3307 | deliberately not 3306, so one host can run both |
| MariaDB (cluster) | 3306 node 0 | 4444 SST / 4567 replication / 4568 IST internally |
| SQL Server | 1433 | TCP only; no unix socket at all |

Every single-node compose binds to `127.0.0.1` only. A database port published on
`0.0.0.0` is the most common way a lab becomes someone's crypto miner.

## Quick start — one engine, one command

```bash
cd relational/single-node/postgresql
cp .env.example .env && $EDITOR .env        # set a password, not 'changeme'
docker compose up -d && docker compose ps   # wait for (healthy)
docker compose exec db psql -U app -d app -c 'select version();'

./scripts/backup.sh                          # dump into backups/
docker compose down                          # data survives: it is a named volume
```

Clusters:

```bash
cd databases
cp .env.example .env            # then change every password
make pg-up && make pg-status             # primary :5432, replica :5433 (read-only)
make galera-up && make galera-status     # bootstraps mariadb-0, then joins 1 and 2
make validate                            # all eight stacks + promtool + shellcheck
```

## Backup rule for all of them

A backup is not a file. A backup is **a restore you have performed**. Each directory
documents the exact restore command and the verification query, and
[`runbooks/restore-drill.md`](runbooks/restore-drill.md) is the quarterly exercise:
dump, destroy the container, restore, compare row counts. An untested dump is a hope
with a timestamp.

## What is not here

| Not here | Why |
|---|---|
| managed cloud (RDS/Cloud SQL) layouts | different failure model, no docker |
| per-engine upgrade runbooks | upgrades are versioned and belong with the release that performed them |
| a proxy for single-node | PgBouncer/MaxScale exist in `cluster/` where they are needed; one app with five connections does not need a pooler |
| Kubernetes operators (CloudNativePG, Vitess) | stateful HA belongs on VMs; `kubernetes` deploys demo apps, not engines |

## License

MIT
