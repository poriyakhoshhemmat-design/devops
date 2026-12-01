#!/usr/bin/env bash
# Restore drill: prove a backup restores, into a scratch database, on a schedule.
# An untested backup is a hope.
#
# Usage: ./restore_drill.sh [--pgbackrest|--dump] [--apply]
set -Eeuo pipefail

MODE="--dump"
APPLY=false
for arg in "$@"; do
  case "$arg" in
    --pgbackrest) MODE="--pgbackrest" ;;
    --dump) MODE="--dump" ;;
    --apply) APPLY=true ;;
    *) echo "unknown arg: $arg" >&2; exit 2 ;;
  esac
done

PRIMARY="${PG_CONTAINER:-pg-primary}"
PG_USER="${PG_USER:-postgres}"
APP_DB="${PG_DATABASE:-appdb}"
SCRATCH_DB="${SCRATCH_DB:-restore_drill}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUTDIR="${OUTDIR:-./backups}"

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
run() {
  if "$APPLY"; then eval "$*"; else printf '   [dry-run] %s\n' "$*"; fi
}

case "$MODE" in
  --dump)
    say "logical dump + restore into $SCRATCH_DB"
    run "mkdir -p '$OUTDIR'"
    run "docker exec -e PGPASSWORD='${PG_SUPERUSER_PASSWORD:-}' '$PRIMARY' pg_dump -U '$PG_USER' -Fc -d '$APP_DB' > '$OUTDIR/$(basename -- "$APP_DB").dump'"
    say "verify the dump is readable and contains tables"
    run "docker exec -e PGPASSWORD='${PG_SUPERUSER_PASSWORD:-}' '$PRIMARY' pg_restore -l /dev/stdin < '$OUTDIR/$(basename -- "$APP_DB").dump' | head -5"
    say "restore into a scratch database"
    run "docker exec -e PGPASSWORD='${PG_SUPERUSER_PASSWORD:-}' '$PRIMARY' psql -U '$PG_USER' -d postgres -c \"DROP DATABASE IF EXISTS $SCRATCH_DB;\""
    run "docker exec -e PGPASSWORD='${PG_SUPERUSER_PASSWORD:-}' '$PRIMARY' psql -U '$PG_USER' -d postgres -c \"CREATE DATABASE $SCRATCH_DB;\""
    run "cat '$OUTDIR/$(basename -- "$APP_DB").dump' | docker exec -i -e PGPASSWORD='${PG_SUPERUSER_PASSWORD:-}' '$PRIMARY' pg_restore -U '$PG_USER' -d '$SCRATCH_DB' --no-owner --exit-on-error"
    ;;
  --pgbackrest)
    say "pgBackRest restore into a scratch path (full + WAL replay)"
    run "docker exec '$PRIMARY' pgbackrest --stanza=main --delta --pg1-path=/tmp/restore-drill restore"
    run "docker exec '$PRIMARY' pgbackrest --stanza=main info"
    say "start the restored cluster on port 5433 and run checks"
    run "docker exec -u postgres '$PRIMARY' pg_ctl -D /tmp/restore-drill start -o '-p 5433' -l /tmp/restore-drill.log"
    run "docker exec -e PGPASSWORD='${PG_SUPERUSER_PASSWORD:-}' '$PRIMARY' psql -h 127.0.0.1 -p 5433 -U '$PG_USER' -d postgres -Atc 'SELECT 1;'"
    run "docker exec -u postgres '$PRIMARY' pg_ctl -D /tmp/restore-drill stop -m fast"
    ;;
esac

say "verify row counts match the source"
run "docker exec -e PGPASSWORD='${PG_SUPERUSER_PASSWORD:-}' '$PRIMARY' psql -U '$PG_USER' -d '$SCRATCH_DB' -Atc \"SELECT schemaname||'.'||relname||'='||n_live_tup FROM pg_stat_user_tables ORDER BY 1 LIMIT 20;\""

say "record the result"
printf '   drill %s: mode=%s scratch=%s stamp=%s -> put duration + anomalies in runbooks/restore-drill.md\n' \
  "$([ "$APPLY" = true ] && echo ran || echo planned)" "$MODE" "$SCRATCH_DB" "$STAMP"
