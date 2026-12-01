#!/usr/bin/env bash
# Manual failover drill: promote the replica, verify writes, then clean up.
# This is a DRILL. It intentionally takes the primary out of the picture so you
# find out what breaks while you can still put it back.
#
# Usage: ./failover_drill.sh [--apply]
#   without --apply it prints the plan and exits (safe on production).
set -Eeuo pipefail

APPLY=false
[ "${1:-}" = "--apply" ] && APPLY=true

PRIMARY="${PG_CONTAINER:-pg-primary}"
REPLICA="${PG_REPLICA_CONTAINER:-pg-replica}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-postgres}"
APP_USER="${PG_APP_USER:-app}"
APP_DB="${PG_DATABASE:-appdb}"

say() { printf '\n\033[1;33m==> %s\033[0m\n' "$*"; }
run() {
  if "$APPLY"; then
    # shellcheck disable=SC2294
    eval "$*"
  else
    printf '   [dry-run] %s\n' "$*"
  fi
}
q() { docker exec -e PGPASSWORD="${PG_SUPERUSER_PASSWORD:-}" "$1" psql -U "$PG_USER" -d "$PG_DB" -Atc "$2"; }

say "step 1: capture the pre-failover state"
q "$PRIMARY" "SELECT application_name, state, sync_state FROM pg_stat_replication;"
q "$PRIMARY" "SELECT pg_current_wal_lsn(), pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), '0/0'));"

say "step 2: confirm the replica is caught up"
lag=$(q "$PRIMARY" "SELECT COALESCE(max(pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn)),0)::bigint FROM pg_stat_replication;")
printf '   replay lag: %s bytes (drill aborts above 16MiB)\n' "$lag"
if [ "$lag" -gt 16777216 ]; then
  printf 'ABORT: replica too far behind for a clean drill\n' >&2
  exit 1
fi

say "step 3: stop the primary (simulates the outage)"
run "docker stop $PRIMARY"

say "step 4: promote the replica"
run "docker exec $REPLICA pg_ctl promote -D /bitnami/postgresql/data || true"

say "step 5: verify the promoted node accepts writes"
run "docker exec -e PGPASSWORD='${PG_PASSWORD:-}' $REPLICA psql -U $APP_USER -d $APP_DB -Atc \"CREATE TABLE IF NOT EXISTS _failover_drill(id int, at timestamptz default now()); INSERT INTO _failover_drill(id) VALUES (1); SELECT count(*) FROM _failover_drill;\""

say "step 6: application cutover"
cat <<'EOF'
   Update the connection target (PgBouncer upstream, service DNS, or
   DATABASE_URL) and step the app. Measure: how long, who noticed, what broke.
EOF

say "step 7: recovery - rebuild the old primary as the new replica"
cat <<'EOF'
   pg_rewind or pg_basebackup from the promoted node. Do not just restart the
   old primary: it will still think it is primary and split your data.
     docker stop pg-primary
     (fresh data dir, then) pg_basebackup -h pg-replica -D /bitnami/postgresql/data -U repl_user -P -R
     docker start pg-primary
EOF

say "drill summary"
printf '   record: detection time, decision time, failover time, data loss (should be 0 with synchronous_commit=on)\n'
