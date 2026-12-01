#!/usr/bin/env bash
# Replication health for the primary/replica pair. Exit 1 on a broken replica.
# Read-only: safe to run from cron or a monitoring probe.
set -Eeuo pipefail

PG_CONTAINER="${PG_CONTAINER:-pg-primary}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-postgres}"
LAG_WARN_BYTES="${LAG_WARN_BYTES:-67108864}"   # 64MiB

psql_primary() {
  docker exec -e PGPASSWORD="${PG_SUPERUSER_PASSWORD:-}" "$PG_CONTAINER" \
    psql -U "$PG_USER" -d "$PG_DB" -Atc "$1"
}

printf '== replication state (primary) ==\n'
psql_primary "
SELECT application_name, state, sync_state,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn)) AS lag,
       pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn)::bigint AS lag_bytes
FROM pg_stat_replication
ORDER BY application_name;"

count=$(psql_primary "SELECT count(*) FROM pg_stat_replication;")
max_lag=$(psql_primary "SELECT COALESCE(max(pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn)),0)::bigint FROM pg_stat_replication;")

printf '\n== slots ==\n'
psql_primary "SELECT slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS retained FROM pg_replication_slots;"

printf '\n== summary ==\n'
printf 'replicas: %s\nmaximum lag: %s bytes\n' "$count" "$max_lag"

status=0
if [ "$count" -lt 1 ]; then
  printf 'FAIL: no streaming replicas - failover capacity is gone\n' >&2
  status=1
fi
if [ "$max_lag" -gt "$LAG_WARN_BYTES" ]; then
  printf 'WARN: lag %s exceeds %s bytes\n' "$max_lag" "$LAG_WARN_BYTES" >&2
  status=1
fi
inactive_slots=$(psql_primary "SELECT count(*) FROM pg_replication_slots WHERE NOT active;")
if [ "$inactive_slots" -gt 0 ]; then
  printf 'WARN: %s inactive slot(s) - WAL is being retained for nobody\n' "$inactive_slots" >&2
  status=1
fi

exit "$status"
