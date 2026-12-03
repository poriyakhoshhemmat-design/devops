#!/usr/bin/env bash
# backup.sh — logical dump of the single-node MariaDB, with a real integrity check.
#
#   ./scripts/backup.sh
#   RETENTION=14 ./scripts/backup.sh
#
# Uses mariadb-dump (the mysql*-named tools are deprecated aliases in 11.x and are
# removed in some builds). --set-gtid-purged does not exist here: MariaDB's GTID
# implementation is not MySQL's, and passing the MySQL flag silently errors.
set -Eeuo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] || { printf 'no .env - copy .env.example first\n' >&2; exit 2; }
set -a; . ./.env; set +a

RETENTION="${RETENTION:-7}"
OUT="backups"
DB="${MARIADB_DATABASE:-app}"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
file="$OUT/${DB}-${stamp}.sql.gz"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$OUT"

state=$(docker compose ps --format '{{.State}}' db 2>/dev/null || true)
[ "$state" = "running" ] || die "container 'db' is not running (state: ${state:-unknown})"

log "mariadb-dump $DB -> $file"
docker compose exec -T -e MYSQL_PWD="${MARIADB_ROOT_PASSWORD}" db \
  mariadb-dump --single-transaction --quick --routines --triggers --events \
    --hex-blob --default-character-set=utf8mb4 -u root "$DB" \
  | gzip -9 > "$file" || die "mariadb-dump failed"

gzip -t "$file" || die "gzip integrity check failed (truncated dump)"
# mariadb-dump writes a different trailer from mysqldump ("-- Dump completed on"),
# so match the phrase, not the exact line.
tail -c 4000 "$file" | gunzip -c 2>/dev/null | grep -q 'Dump completed' \
  || die "dump has no completion trailer - it was interrupted"

size=$(stat -c%s "$file" 2>/dev/null || stat -f%z "$file")
tables=$(gunzip -c "$file" | grep -c '^CREATE TABLE' || true)
ok "$(numfmt --to=iec "$size" 2>/dev/null || echo "${size}B") · ${tables} table definition(s) · gzip + trailer verified"

count=$(ls -1 "$OUT"/*.sql.gz 2>/dev/null | wc -l)
if [ "$count" -gt "$RETENTION" ]; then
  log "pruning to the newest $RETENTION of $count dump(s)"
  ls -1t "$OUT"/*.sql.gz | tail -n +"$((RETENTION + 1))" | while read -r old; do
    rm -f "$old" && printf '  removed %s\n' "$old"
  done
fi

cat <<EOF

restore:
  gunzip -c $file | docker compose exec -T db mariadb -u root -p"\$MARIADB_ROOT_PASSWORD" $DB

verify after restore:
  docker compose exec db mariadb -u app -p app -e 'select count(*) from smoke;'

physical/SST backups for a Galera cluster are a different thing entirely:
  see ../../cluster/mariadb and ../../runbooks/galera-node-recovery.md
EOF
