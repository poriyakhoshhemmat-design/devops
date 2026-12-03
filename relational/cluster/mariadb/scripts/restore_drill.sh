#!/usr/bin/env bash
# MariaDB logical backup + restore drill. mariabackup (physical) lives in
# runbooks/restore-drill.md because it needs a consistent, stopped-ish target;
# this script is the fast, always-runnable logical check.
#
# Usage: ./restore_drill.sh [--apply]
set -Eeuo pipefail

APPLY=false
[ "${1:-}" = "--apply" ] && APPLY=true

NODE="${GALERA_NODE:-mariadb-0}"
APP_USER="${MARIADB_USER:-app}"
APP_PASS="${MARIADB_PASSWORD:-}"
APP_DB="${MARIADB_DATABASE:-appdb}"
SCRATCH_DB="${SCRATCH_DB:-restore_drill}"
OUTDIR="${OUTDIR:-./backups}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
run() { if "$APPLY"; then eval "$*"; else printf '   [dry-run] %s\n' "$*"; fi; }

say "dump $APP_DB from $NODE"
run "mkdir -p '$OUTDIR'"
run "docker exec -e MYSQL_PWD='$APP_PASS' '$NODE' mariadb-dump -u'$APP_USER' --single-transaction --quick --routines --triggers --events '$APP_DB' | gzip > '$OUTDIR/$APP_DB-$STAMP.sql.gz'"

say "verify the dump is complete (ends with Dump completed)"
run "gzip -t '$OUTDIR/$APP_DB-$STAMP.sql.gz'"
run "zcat '$OUTDIR/$APP_DB-$STAMP.sql.gz' | tail -3"

say "restore into scratch database $SCRATCH_DB"
run "docker exec -e MYSQL_PWD='$APP_PASS' '$NODE' mariadb -u'$APP_USER' -e 'DROP DATABASE IF EXISTS $SCRATCH_DB; CREATE DATABASE $SCRATCH_DB;'"
run "zcat '$OUTDIR/$APP_DB-$STAMP.sql.gz' | docker exec -i -e MYSQL_PWD='$APP_PASS' sh -c \"exec mariadb -u'$APP_USER' '$SCRATCH_DB'\""

say "row-count comparison (source vs restored)"
run "docker exec -e MYSQL_PWD='$APP_PASS' '$NODE' mariadb -u'$APP_USER' -N -B -e \"SELECT table_name, table_rows FROM information_schema.tables WHERE table_schema IN ('$APP_DB','$SCRATCH_DB') ORDER BY table_name;\""

say "cleanup"
run "docker exec -e MYSQL_PWD='$APP_PASS' '$NODE' mariadb -u'$APP_USER' -e 'DROP DATABASE IF EXISTS $SCRATCH_DB;'"

printf '\nrecord the drill (duration, anomalies) in runbooks/restore-drill.md\n'
