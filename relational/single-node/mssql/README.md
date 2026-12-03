# SQL Server 2022 (Developer) — single node

One container on **1433**. The odd one out among the four engines here: no init hook,
no unix socket, a memory floor, and an amd64-only image.

```bash
cp .env.example .env && $EDITOR .env      # password must pass SQL Server's policy
docker compose up -d
docker compose ps                          # (healthy) after ~40-60 s
docker compose --profile init run --rm init   # schema bootstrap, once
./scripts/backup.sh
```

## Verified, not asserted

```
mssql-single  Up (healthy)                                     ~40 s to healthy
Microsoft SQL Server 2022 (RTM-CU28) (KB5125472) - 16.0.4325.4 (X64)
Developer Edition (64-bit) on Linux (Ubuntu 22.04.5 LTS)
app database: READ_COMMITTED_SNAPSHOT = 1     smoke_rows = 1
init container: "init: done"                  (logins app + reporting created)
./scripts/backup.sh -> BACKUP 393 pages in 0.255 s
                    -> ok backup set verified by the engine (RESTORE VERIFYONLY)
                    -> ok 486K
```

**And a real bug this run found**, which is now a comment in `init/01-init.sql`:
`CREATE LOGIN app WITH PASSWORD = 'ChangeMe-App-Pass-2026!'` was rejected with
*"Password validation failed … not complex enough"* — the password satisfied length
and three character classes, but `CHECK_POLICY` **also rejects a password that
contains the login name**. `ChangeMe-App-Pass` contains `App`, the login is `app`.
The generic error message never says so.

One honest caveat: this stack needs ~1.5 GB resident for the engine, and the
authoring host has 3.9 GB — the other three stacks had to be stopped for it to pass
its health check. On a 4 GB+ host all four run together.

## Why the init step is separate

MySQL and Postgres images ship a `/docker-entrypoint-initdb.d` hook. The SQL Server
image does not: its entrypoint **is** `sqlservr`, and it never runs arbitrary scripts.
So the schema bootstrap is a one-shot container behind a compose profile:

```yaml
init:
  profiles: ["init"]
  depends_on: { db: { condition: service_healthy } }
  entrypoint: ["/bin/bash", "-c", "sqlcmd -S db -U sa -P \"$MSSQL_SA_PASSWORD\" -C -b -i /init/01-init.sql"]
```

That is better than a hack anyway: DDL runs when *you* say so, is re-runnable
(`init/01-init.sql` guards every object with `IF NOT EXISTS`), and a container restart
can never re-apply it by accident.

## The constraints you cannot configure away

| Constraint | Reality | Workaround |
|---|---|---|
| **2 GB memory floor** | `MSSQL_MEMORY_LIMIT_MB` below 2048 → the engine refuses to start | 3 GB container limit here, 2 GB given to SQL Server |
| **amd64 only** | the image is x86-64; on arm64 (Apple silicon, Ampere) it runs under emulation, ~10x slower | run it on an amd64 host, or accept the emulation |
| **no unix socket** | TCP only, always | connect by host:port; there is no `localhost socket` shortcut |
| **password policy** | 8+ chars, 3 of 4 character classes, checked at boot | the compose file uses `:?` and the example explains the rule |
| **proprietary licence** | Developer edition is free for non-production only | `MSSQL_PID` must match your licence or the container will not start |
| **self-signed TLS by default** | clients need `TrustServerCertificate` | `sqlcmd -C`, JDBC `trustServerCertificate=true`, or install a real cert |
| **memory sizing is host-wide** | SQL Server sizes its buffer pool against the *host*, not the cgroup | always set `MSSQL_MEMORY_LIMIT_MB` (and a container limit) |

## What `init/01-init.sql` sets up, and the two settings that matter

| Object | Why |
|---|---|
| `CREATE DATABASE app` | the app never lives in `master` |
| `READ_COMMITTED_SNAPSHOT ON` | readers stop blocking writers — the usual cause of "the reporting query froze the app" |
| `dbo.smoke` | so "healthy" can be verified with a query, not a TCP poke |
| login `app` + `db_datareader`/`db_datawriter` | the application never connects as `sa` |
| login `reporting` + `DENY INSERT/UPDATE/DELETE ON SCHEMA::dbo` | a read-only login that is actually read-only |
| `CHECK_POLICY = ON` on both logins | the policy applies to app logins too, not just `sa` |

## Backup: the engine's own API, verified by the engine

`scripts/backup.sh` runs `BACKUP DATABASE … WITH COMPRESSION, CHECKSUM`, then
**`RESTORE VERIFYONLY`** — the same engine that wrote the file reads it back and
confirms it is restorable. Then it copies the `.bak` out of the container and prunes
to `RETENTION`.

Why not copy `.mdf`/`.ldf`: those files are mid-checkpoint and internally inconsistent
while the engine runs; the "backup" restores as a suspect database. SQL Server's
backup API is the only supported way to get a consistent file.

Restore and verify:

```bash
docker cp backups/app-*.bak mssql-single:/var/opt/mssql/backups/app.bak
docker compose exec db /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa \
  -P "$MSSQL_SA_PASSWORD" -C -Q \
  "RESTORE DATABASE [app] FROM DISK = N'/var/opt/mssql/backups/app.bak' WITH REPLACE, CHECKSUM"
docker compose exec db /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa \
  -P "$MSSQL_SA_PASSWORD" -C -Q "SELECT COUNT(*) FROM app.dbo.smoke"
```

**RPO note:** a full backup only gives you "as of last night". A 15-minute RPO needs
the **recovery model** set to `FULL`, one full backup, then `BACKUP LOG` every 15
minutes, and a log chain that is never broken by a `SIMPLE` backup. That chain is
also what the cluster story would use (log shipping / Always On) — which is why SQL
Server is absent from `../../cluster/`: its HA needs Windows/WSFC or an availability
group, not three Linux containers.

## Tuning: almost nothing to tune, one thing to get right

| Knob | Value | Why |
|---|---|---|
| `MSSQL_MEMORY_LIMIT_MB` | 2048 | the engine reserves 1–2 GB and sizes caches from this |
| `mem_limit` (container) | 3g | headroom above the engine's own cap, so the kernel does not OOM-kill it |
| `max degree of parallelism` | default | set `MAXDOP 2-4` on a small VM; the default (all cores) makes small queries queue |
| `cost threshold for parallelism` | default 5 | raise to 25-50 on OLTP: parallel plans for cheap queries cost more than they save |
| tempdb files | 1 per 4 cores (max 8) | the container has one by default; a hot tempdb serialises on allocation |

Everything else — plan cache, lock escalation, index maintenance — is workload-specific
and belongs in a DBA review, not a compose file. Pretending otherwise is how repos end
up with `sp_configure` scripts nobody understands.

## Gotchas

| Symptom | Cause | Fix |
|---|---|---|
| container exits immediately | password failed policy | 8+ chars, 3 classes, **and must not contain the login name** |
| `init` fails with "not complex enough" on a strong password | the password contains the account name (`ChangeMe-App-Pass` for login `app`) | rename the password, not the login |
| `sqlcmd: command not found` | older images ship `/opt/mssql-tools/bin` | the healthcheck tries both paths |
| `SSL Provider: certificate verify failed` | self-signed cert | `-C` on sqlcmd, `trustServerCertificate=true` in JDBC |
| restore says "database is in use" | active connections | `WITH REPLACE` after `ALTER DATABASE … SET SINGLE_USER WITH ROLLBACK IMMEDIATE` |
| `The server could not load … insufficient memory` | `MSSQL_MEMORY_LIMIT_MB` too low | 2048 minimum, and the container limit above it |
| slow on Apple silicon | emulation | run on amd64 |
| init container failed | ran before the DB was healthy | it depends on `service_healthy`; check `docker compose logs db` |

## When you actually need HA

SQL Server HA is **Always On Availability Groups** (needs WSFC on Windows, or a
Linux pacemaker cluster with a properly licensed edition) — every supported path
needs at least Standard edition and a real cluster manager. There is no honest
three-container Compose equivalent, so there is no `cluster/mssql` here. Options, in
order of cost: log shipping (RPO = log interval, manual failover), AG with a file-share
witness, or a managed instance.
