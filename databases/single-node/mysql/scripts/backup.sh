#!/usr/bin/env bash
# backup.sh — logical dump of the single-node MySQL, with a real integrity check.
#
#   ./scripts/backup.sh
#   RETENTION=14 ./scripts/backup.sh
#
# --single-transaction gives a consistent snapshot of InnoDB without locking writers
# (it is not "no locks": DDL still blocks). --set-gtid-purged=OFF keeps the dump
# portable to an instance with a different GTID history.
set -Eeuo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] || { printf 'no .env - copy .env.example first\n' >&2; exit 2; }
set -a; . ./.env; set +a

RETENTION="${RETENTION:-7}"
OUT="backups"
DB="${MYSQL_DATABASE:-app}"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
file="$OUT/${DB}-${stamp}.sql.gz"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$OUT"

state=$(docker compose ps --format '{{.State}}' db 2>/dev/null || true)
[ "$state" = "running" ] || die "container 'db' is not running (state: ${state:-unknown})"

# mysqldump needs the root password on the command line inside the container; it is
# read from the environment there, so it does not appear in this host's process list.
log "mysqldump $DB -> $file"
docker compose exec -T -e MYSQL_PWD="${MYSQL_ROOT_PASSWORD}" db \
  mysqldump --single-transaction --quick --routines --triggers --events \
    --set-gtid-purged=OFF --hex-blob --default-character-set=utf8mb4 \
    -u root "$DB" | gzip -9 > "$file" || die "mysqldump failed"

# Integrity: gzip -t catches truncation; mysqldump always ends with this line, and a
# dump missing it was killed mid-write.
gzip -t "$file" || die "gzip integrity check failed (truncated dump)"
tail -c 4000 "$file" | gunzip -c 2>/dev/null | grep -q 'Dump completed' \
  || die "dump has no 'Dump completed' trailer - it was interrupted"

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
  gunzip -c $file | docker compose exec -T db mysql -u root -p"\$MYSQL_ROOT_PASSWORD" $DB

verify after restore:
  docker compose exec db mysql -u app -p app -e 'select count(*) from smoke;'

binlog shipping (PITR) is NOT this script: see the cluster dir for binlog-based
recovery, or take the physical mariabackup approach documented there.
EOF
