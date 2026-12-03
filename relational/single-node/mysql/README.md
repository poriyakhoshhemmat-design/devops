# MySQL 8.4 LTS — single node

One container, one volume. The most common web-application database, and the one with
the most version-specific traps.

```bash
cp .env.example .env && $EDITOR .env      # root + app password required
docker compose up -d
docker compose ps                          # wait for (healthy)
docker compose exec db mysql -u root -p -e 'select version();'
./scripts/backup.sh
```

## Verified, not asserted

```
mysql-single  Up (healthy)                                    ~23 s to healthy
version()      8.4.13
buffer_pool    1024 MB   (--innodb-buffer-pool-size applied)
log_bin=1, binlog_format=ROW
smoke_rows     1         (init/01-init.sql ran: table + reporting user)
./scripts/backup.sh -> ok 816 B · 1 table definition(s) · gzip + trailer verified
```

Note the backup is 816 **bytes** compressed: a tiny database compresses to almost
nothing, which is exactly why the check verifies the *trailer* and table count rather
than trusting the file size.

## The three 8.4-specific traps

| Trap | Symptom | Why |
|---|---|---|
| `mysql_native_password` **removed** (not just deprecated) in 8.4 | old client/ORM: `Plugin 'mysql_native_password' is not loaded` | the plugin no longer ships; you must upgrade the client or use `caching_sha2_password` with TLS |
| `caching_sha2_password` default | handshake fails over plain TCP without `--get-server-public-key` | the client needs the server's RSA key or TLS to send the password |
| `innodb_redo_log_capacity` replaces `innodb_log_file*` (8.0.30+) | old config silently ignored | the setting moved from files to a capacity |

The first two are why "it worked on 5.7" is not an argument. If a legacy client cannot
be upgraded, the honest options are: keep an 8.0 LTS instance, or put a proxy in front
that terminates TLS properly. Not a flag that quietly weakens auth.

## Tuning: InnoDB is essentially all of MySQL's memory

| Setting | Here | Rule | Why |
|---|---|---|---|
| `innodb_buffer_pool_size` | 1 GB | 25–50% of host RAM | caches data+index pages; the single knob that decides whether you hit disk |
| `innodb_buffer_pool_instances` | 1 | 1 per GB of pool | more instances than GB divides the pool into chunks too small to help |
| `innodb_flush_log_at_trx_commit` | 1 | 1 for durability | 2 is ~2x faster and loses up to 1 s of commits on power loss; 0 loses more |
| `innodb_log_file_size` / `redo_log_capacity` | 256M / 1G | bigger = fewer checkpoints, slower recovery | a 48 MB redo (old default) checkpoints constantly under write load |
| `max_connections` | 100 | per process ~256 KB–1 MB | 500 direct connections is a pooler's job |
| `binlog_expire_logs_seconds` | 7 days | must be set if binlog is on | otherwise `mysql-bin.*` fills the volume — the classic MySQL disk-full incident |

`log_bin` is **on**: it costs 1–3% write throughput and buys PITR and a future replica.
A single node without binlog is a single node you can only restore to the last dump.

## Backup and restore

`scripts/backup.sh`: `mysqldump --single-transaction` (consistent InnoDB snapshot
without blocking writers), gzip, then verifies gzip integrity **and** the
`Dump completed` trailer that a killed dump does not write, counts table definitions,
prunes to `RETENTION` (default 7).

```bash
# restore into the same (or another) instance
gunzip -c backups/app-*.sql.gz | docker compose exec -T db sh -c \
  'mysql -u root -p"$MYSQL_ROOT_PASSWORD" app'
# verify
docker compose exec db sh -c 'mysql -u app -p"$MYSQL_PASSWORD" app -e "select count(*) from smoke"'
```

PITR needs the binlogs, which this script does not ship — keep them on a separate
volume or ship them to object storage (`silo`), and read
[`../../runbooks/restore-drill.md`](../../runbooks/restore-drill.md) before you need it.

## Gotchas

| Symptom | Cause | Fix |
|---|---|---|
| container exits on first boot | `MYSQL_ROOT_PASSWORD` unset or too weak per policy | set it; compose uses `:?` to fail early |
| init SQL ignored | volume already initialised | `docker compose down -v` (destroys data) |
| "Too many connections" | 100 is low for a busy PHP app | raise `MY_MAX_CONNECTIONS` **and** add a pooler |
| disk full at 3am | binlog with no expiry | `binlog_expire_logs_seconds` is set here for exactly this |
| replication later needs `server-id` | default 1 everywhere | set `MY_SERVER_ID` per node |
| `Access denied` for the app after init | `MYSQL_USER`/`MYSQL_PASSWORD` changed after first boot | the image only creates them on an empty data dir |
| `mysqldump` warns about `--set-gtid-purged` | GTID state in the dump | the script sets it OFF for portability |

## When to move to the cluster

MySQL itself is not in `../../cluster/` — this repository's MySQL-family HA story is
MariaDB Galera, because it is the same wire protocol with synchronous multi-master
built in and no Oracle licensing question. If you need MySQL specifically:

| Need | Path |
|---|---|
| a read replica | `binlog` + `CHANGE REPLICATION SOURCE TO` — the MariaDB runbook's flow maps 1:1 |
| automatic failover | Group Replication + MySQL Router, or Orchestrator |
| zero data loss on failover | Group Replication (synchronous) or Galera via MariaDB |
