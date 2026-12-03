# MariaDB 11.4 LTS — single node

One container on port **3307**, so MySQL and MariaDB can coexist on one host. Same
wire protocol, same SQL for 95% of statements — and a handful of differences that
break the other 5%.

```bash
cp .env.example .env && $EDITOR .env      # MARIADB_* passwords required
docker compose up -d
docker compose ps                          # wait for (healthy)
docker compose exec db mariadb -u root -p -e 'select version();'
./scripts/backup.sh
```

## Verified, not asserted

```
mariadb-single  Up (healthy)                                      ~16 s to healthy
version()      11.4.14-MariaDB-ubu2404-log
buffer_pool    1024 MB   binlog_format=ROW   gtid_strict_mode=1
collation      utf8mb4_uca1400_ai_ci
smoke_rows     1         payload = {"engine":"mariadb"}  (JSON CHECK constraint accepted it)
./scripts/backup.sh -> ok 936 B · 1 table definition(s) · gzip + trailer verified
```

`gtid_strict_mode=1` is deliberately on: it refuses to apply a binlog with holes
instead of quietly diverging, which is the failure you want *early*.

## MariaDB vs MySQL: the differences that actually bite

| Area | MariaDB 11.4 | MySQL 8.4 |
|---|---|---|
| `mysql_native_password` | still available | **removed** in 8.4 |
| JSON | `JSON` is an alias for `LONGTEXT` + `CHECK (json_valid())` — no binary type, no functional indexes on it | native binary `JSON` type with functional indexes |
| collations | `utf8mb4_uca1400_*` | `utf8mb4_0900_*` — **not interchangeable** |
| sequences | first-class `CREATE SEQUENCE` | none (auto_increment only) |
| storage engines | InnoDB, Aria, MyRocks, ColumnStore | InnoDB only |
| replication | Galera built in, `wsrep_*` | Group Replication, `group_replication_*` |
| binlog tooling | `mariadb-binlog`, `mariadb-dump` (mysql* names are deprecated aliases) | `mysqlbinlog`, `mysqldump` |
| `--set-gtid-purged` | does not exist (GTID is a different implementation) | exists |

That collation row is the one that silently corrupts sorts and unique indexes if you
point a MariaDB schema dump at MySQL or vice versa. Pin the collation explicitly, as
`init/01-init.sql` does.

## Tuning

Same shape as MySQL (InnoDB is the memory), with two MariaDB specifics:

| Setting | Here | Why |
|---|---|---|
| `innodb_buffer_pool_size` | 1 GB | as MySQL; use **bytes**, not percentages (`innodb_buffer_pool_size=50%` is legal and makes capacity planning guesswork) |
| `skip-name-resolve` | on | no reverse DNS lookup per connection — a measurable latency win on a busy host |
| `binlog_format=ROW` | on | required for Galera, and the only format that is safe for every statement |
| `gtid_strict_mode` | on | catches a binlog with holes instead of diverging |
| `expire_logs_days` | 7 | MariaDB keeps the day-based knob; `binlog_expire_logs_seconds` is the MySQL form |
| `character-set-server` / `collation-server` | utf8mb4 / `uca1400_ai_ci` | 11.x default collations; pin it so a client's default does not decide |

## Backup and restore

`scripts/backup.sh` uses **`mariadb-dump`** (not `mysqldump`: the mysql-named tools
are deprecated aliases and `--set-gtid-purged` errors here). It verifies the gzip, the
`Dump completed` trailer and the table count, then prunes to `RETENTION`.

```bash
gunzip -c backups/app-*.sql.gz | docker compose exec -T db sh -c \
  'mariadb -u root -p"$MARIADB_ROOT_PASSWORD" app'
docker compose exec db sh -c 'mariadb -u app -p"$MARIADB_PASSWORD" app -e "select count(*) from smoke"'
```

This is a **logical** dump. Galera's node recovery needs a *physical* SST
(`mariabackup`), which is a different mechanism entirely — see
[`../../cluster/mariadb`](../../cluster/mariadb) and
[`../../runbooks/galera-node-recovery.md`](../../runbooks/galera-node-recovery.md).

## Gotchas

| Symptom | Cause | Fix |
|---|---|---|
| container never becomes healthy | `healthcheck.sh` missing on an older image tag | this compose pins 11.4, which ships it; check the log |
| app cannot connect on 3306 | this stack publishes **3307** | `MA_PORT`, or connect over the docker network on 3306 |
| init SQL ignored | volume already initialised | `down -v` (destroys data) |
| `MARIADB_*` env ignored | some image versions only honoured `MYSQL_*` | this file sets only `MARIADB_*`; if an old tag is pinned, switch to `MYSQL_*` |
| Galera won't start later | `binlog_format` not ROW, or `innodb_flush_log_at_trx_commit=2` in a sync topology | this node is standalone; the cluster dir has its own config |
| unique index behaves oddly after a MySQL migration | collation mismatch (`uca1400` vs `0900`) | re-create the schema with an explicit collation |

## When to move to the cluster

| Need | Path |
|---|---|
| survive a node loss with no data loss | [`../../cluster/mariadb`](../../cluster/mariadb) — 3-node Galera, synchronous |
| read scaling only | a replica via binlog; Galera scales writes, which usually is not the problem |
| a single node with better durability | this stack with `innodb_flush_log_at_trx_commit=1` (already set) and binlog shipped off-box |
