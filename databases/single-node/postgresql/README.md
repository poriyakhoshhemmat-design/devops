# PostgreSQL 16 — single node

One container, one named volume, one host. This is the correct default for a lab,
staging, an internal tool, or a service whose restore you can time in minutes.

```bash
cp .env.example .env && $EDITOR .env      # POSTGRES_PASSWORD is required
docker compose up -d --wait               # blocks until (healthy)
docker compose exec db psql -U app -d app -c 'select version();'
./scripts/backup.sh                       # dump + integrity check + retention
```

## Verified, not asserted

Run in this repository's authoring environment, `docker compose up -d --wait`:

```
Container pg-single  Healthy                                    (~4 s)
PostgreSQL 16.4 on x86_64-pc-linux-musl, compiled by gcc (Alpine 13.2.1_git20240309)
shared_buffers  -> 512MB          (the -c flag was applied, not the image default 128MB)
smoke_rows      -> 1              (init/01-init.sql ran on first boot)
pg_stat_statements -> 13 statements tracked (extension + preload both worked)
reporting role  -> rolcanlogin = t
./scripts/backup.sh -> ok 3.2K · 1 table(s) with data · header ok
```

That is the whole point of the smoke test being a table rather than a comment: a
healthcheck can pass on a database where init never ran, and this one proves it did.

## What the compose file actually decides

| Setting | Value | Consequence if you get it wrong |
|---|---|---|
| `image` | `postgres:16.4-alpine`, **exact** | `:16` or `:latest` means an unplanned minor/major upgrade on the next `pull` |
| `POSTGRES_PASSWORD` | `${…:?}` | compose refuses to start — better than booting with a default password |
| `PGDATA` | `/var/lib/postgresql/data/pgdata` | subdirectory keeps the volume root writable for the image's own scripts |
| `POSTGRES_INITDB_ARGS` | `--encoding=UTF8 --locale=C` | a locale change after init requires a dump/restore; `C` collation is faster and index-friendly |
| volume | named `pgdata`, not a bind mount | bind mounts inherit host uid/gid → "permission denied" on PGDATA |
| `shm_size` | 256 MB | parallel query workers use `/dev/shm`; the 64 MB default fails on big sorts |
| `stop_grace_period` | 30 s | docker's 10 s default kills mid-checkpoint |
| `ports` | `127.0.0.1:5432` | `0.0.0.0` publishes your database to the network |
| `init/` | mounted read-only | runs **once**, on an empty data dir; never a migration mechanism |

## Tuning: the four numbers that matter

Defaults in the official image are tuned for a 1990s workstation (`shared_buffers=128MB`).
For a 4 GB host:

| Parameter | Here | Rule of thumb | Why |
|---|---|---|---|
| `shared_buffers` | 512 MB | 25% of RAM | Postgres's own cache; the OS page cache does the rest |
| `effective_cache_size` | 1536 MB | 50–75% of RAM | a *hint* to the planner, not an allocation — too low causes bad plans, not OOM |
| `work_mem` | 8 MB | per sort/hash node, not per connection | `max_connections × sorts × 8MB` is the real ceiling; raise it per-query with `SET LOCAL work_mem` |
| `max_connections` | 100 | as low as the app allows | each connection is a process (~10 MB); 500 connections is a pooler's job, not a database's |

Also set: `wal_compression=on` (cheap, cuts WAL volume), `log_min_duration_statement=1000`
(the cheapest monitoring you will ever add), `log_checkpoints=on` (spot I/O stalls).

## Backups

`scripts/backup.sh` is a **logical** dump (`pg_dump -Fc`), because a file copy of a
running `PGDATA` is not a backup — it is a corrupt cluster waiting to be discovered.

It refuses to run on a non-running container, checks the `PGDMP` magic bytes, lists
the archive's table of contents (a truncated dump fails here, not at restore time),
keeps the newest `RETENTION` (default 7) dumps, and prints the exact restore command.

Restore, and then **verify**:

```bash
docker compose exec -T db pg_restore -U app -d app --clean --if-exists < backups/app-*.dump
docker compose exec -T db psql -U app -d app -c 'select count(*) from app.smoke;'
```

Restoring into a *different* major version needs a fresh container on that version —
`pg_restore` into 15 from a 16 dump is fine, the reverse is not. PITR (a WAL archive)
is deliberately absent: it is the `cluster/postgres` configuration, where `pgBackRest`
is already wired.

## Gotchas that cost real hours

| Symptom | Cause | Fix |
|---|---|---|
| `FATAL: role "app" does not exist` | `POSTGRES_USER` different from the client's `-U` | the image creates exactly one superuser; check `.env` |
| init SQL did not run | the volume already had a data dir | `docker compose down -v` (destroys data) or apply the SQL by hand |
| `permission denied` on PGDATA | bind mount with host uid | use the named volume |
| container restarts in a loop after an OOM | `work_mem × connections` exceeded RAM | lower `work_mem`, or add a pooler |
| `could not resize shared memory segment` | `shm_size` too small | 256 MB+, or reduce `max_parallel_workers_per_gather` |
| slow queries, `pg_stat_statements` empty | extension created but not preloaded | `shared_preload_libraries` needs a **restart**, not a reload |
| data "lost" after `down` | someone used `-v` | `-v` deletes the volume; that is what it is for |

## When to move to the cluster

Single node + tested backups is right until the restore time you have actually measured
exceeds the RTO. Then:

| Need | Go to |
|---|---|
| survive a host loss in seconds, read scaling | [`../../cluster/postgres`](../../cluster/postgres) — streaming replica + Patroni, `pgBackRest` for PITR |
| more connections than one process can serve | PgBouncer (`../../cluster/postgres/pgbouncer.ini`) — still one database |
| a read replica for reporting | a replica, not a second primary: `pg_basebackup -R` in the cluster dir |

Do not "add HA" by running two independent single nodes behind a round-robin. Two
primaries is not high availability; it is two divergent copies of the truth.
