#!/usr/bin/env bash
# backup.sh — native SQL Server backup + RESTORE VERIFYONLY, with retention.
#
#   ./scripts/backup.sh
#   RETENTION=14 ./scripts/backup.sh
#
# Why the native engine instead of a file copy: SQL Server's backup API writes a
# transactionally consistent file that includes the log tail, and the same engine can
# verify it (`RESTORE VERIFYONLY`). Copying .mdf/.ldf from a running instance is not
# a backup - the files are mid-checkpoint and internally inconsistent.
set -Eeuo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] || { printf 'no .env - copy .env.example first\n' >&2; exit 2; }
set -a; . ./.env; set +a

RETENTION="${RETENTION:-7}"
DB_NAME="${MSSQL_DB:-app}"
OUT="$PWD/backups"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
fname="${DB_NAME}-${stamp}.bak"
# Inside the container the backup dir is under the data volume, so it is written by
# the mssql user without a permission dance; we copy it out afterwards.
in_container="/var/opt/mssql/backups/${fname}"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$OUT" "$OUT/.staging"

state=$(docker compose ps --format '{{.State}}' db 2>/dev/null || true)
[ "$state" = "running" ] || die "container 'db' is not running (state: ${state:-unknown})"

sqlcmd() {
  docker compose exec -T db /opt/mssql-tools18/bin/sqlcmd \
    -S 127.0.0.1 -U sa -P "$MSSQL_SA_PASSWORD" -C -b -Q "$1"
}

docker compose exec -T db mkdir -p /var/opt/mssql/backups

log "BACKUP DATABASE $DB_NAME -> $fname"
sqlcmd "BACKUP DATABASE [$DB_NAME] TO DISK = N'$in_container' WITH INIT, COMPRESSION, CHECKSUM, NAME = N'$fname'" \
  | grep -E "BACKUP DATABASE successfully|processed|error" || die "BACKUP DATABASE failed"

log "RESTORE VERIFYONLY (the engine checking its own backup)"
sqlcmd "RESTORE VERIFYONLY FROM DISK = N'$in_container' WITH CHECKSUM" \
  | grep -q "The backup set on file .* is valid" \
  && ok "backup set verified by the engine" \
  || die "verification failed - this dump is not restorable"

docker cp "mssql-single:$in_container" "$OUT/$fname" || die "could not copy the backup out of the container"
docker compose exec -T db rm -f "$in_container"

size=$(stat -c%s "$OUT/$fname" 2>/dev/null || stat -f%z "$OUT/$fname")
ok "$(numfmt --to=iec "$size" 2>/dev/null || echo "${size}B") · $OUT/$fname"

count=$(ls -1 "$OUT"/*.bak 2>/dev/null | wc -l)
if [ "$count" -gt "$RETENTION" ]; then
  log "pruning to the newest $RETENTION of $count backup(s)"
  ls -1t "$OUT"/*.bak | tail -n +"$((RETENTION + 1))" | while read -r old; do
    rm -f "$old" && printf '  removed %s\n' "$old"
  done
fi

cat <<EOF

restore (destructive - this replaces the database):
  docker cp $OUT/$fname mssql-single:/var/opt/mssql/backups/$fname
  docker compose exec db /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa \\
    -P "\$MSSQL_SA_PASSWORD" -C -Q \\
    "RESTORE DATABASE [$DB_NAME] FROM DISK = N'/var/opt/mssql/backups/$fname' WITH REPLACE, CHECKSUM"

verify after restore:
  docker compose exec db /opt/mssql-tools18/bin/sqlcmd -S 127.0.0.1 -U sa \\
    -P "\$MSSQL_SA_PASSWORD" -C -Q "SELECT COUNT(*) FROM [$DB_NAME].dbo.smoke"

log backups (15-minute RPO) need WITH LOG and a log chain - see the README.
EOF
