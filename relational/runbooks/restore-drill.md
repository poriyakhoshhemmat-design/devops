# Restore drill

Quarterly per engine, on a copy of production data, timed. The output is not
"it worked" — it is a number you can put in an incident channel.

## Acceptance criteria

| Criterion | Target | Measured |
|---|---|---|
| RPO | ≤ 5 min for PostgreSQL (continuous WAL), ≤ 24h for MariaDB logical dumps | |
| RTO, single table restore | ≤ 15 min | |
| RTO, full cluster restore | ≤ 60 min | |
| Row counts match source | 100% | |
| Application smoke test passes after restore | yes | |

If a criterion fails, the drill is a finding, not a failure — open a ticket the
same day.

## PostgreSQL

**Logical (fast, per-database, what the script does):**

```bash
make pg-restore-drill APPLY=1
# -> dumps appdb to backups/, restores into restore_drill, compares row counts
```

**Physical (full cluster, pgBackRest, what a real disaster needs):**

```bash
# on the primary (or a scratch instance with the same pgbackrest.conf)
docker exec pg-primary pgbackrest --stanza=main --type=full backup
docker exec pg-primary pgbackrest --stanza=main info          # verify the backup set
docker exec pg-primary pgbackrest --stanza=main --pg1-path=/tmp/drill restore
docker exec -u postgres pg-primary pg_ctl -D /tmp/drill start -o '-p 5433'
psql -h 127.0.0.1 -p 5433 -U postgres -c 'SELECT count(*) FROM pg_stat_activity;'
docker exec -u postgres pg-primary pg_ctl -D /tmp/drill stop -m fast
```

Point-in-time recovery (the reason for WAL archiving):

```bash
pgbackrest --stanza=main --type=time --target='2026-11-30 14:00:00+00' \
  --target-action=promote --pg1-path=/tmp/pitr restore
```

Restoring to a timestamp is the only way to undo "someone ran the wrong DELETE
ten minutes ago". Test it with a known target, not a guess.

## MariaDB / Galera

```bash
make galera-restore-drill APPLY=1
# logical dump -> scratch schema -> row-count comparison -> cleanup
```

Physical restore from mariabackup (the SST method this cluster uses):

```bash
# 1. take a fresh backup on one node
docker exec mariadb-0 mariabackup --backup \
  --target-dir=/var/lib/mysql/backup/drill --user=root --password="$MARIADB_ROOT_PASSWORD"
docker exec mariadb-0 mariabackup --prepare --target-dir=/var/lib/mysql/backup/drill

# 2. restore into a scratch instance, never over a running node
#    (a stopped node + emptied datadir + --copy-back)
docker run --rm -v mariadb-galera_mariadb2_data:/data -v "$PWD/backup":/backup alpine \
  sh -c 'rm -rf /data/* && cp -a /backup/drill/. /data/ && chown -R 999:999 /data'
```

PITR on MariaDB: binlogs are enabled (`log_bin`), so the procedure is
`mariadb-binlog --stop-datetime='...' | mariadb` after restoring the base backup.
Practise it — replaying to the wrong timestamp loses data twice.

## Drill log

Keep this table in the repo (or the ops wiki) and append, never rewrite:

| Date | Engine | Mode | Duration | Data loss | Notes |
|---|---|---|---|---|---|
| | | | | | |

## Common findings

- Backup cron silently disabled after a host rebuild → `PostgresBackupStale` alert exists for this.
- `pgBackRest` repo on the same volume as the data directory → no protection at all.
- Restore works but the app cannot connect: roles are not in the dump (`--no-owner` choices matter).
- Galera node resync took 40 minutes because `wsrep_sst_method=rsync` blocked writes the whole time.
