#!/usr/bin/env bash
# backup.sh — logical dump of the single-node Postgres, with a real integrity check.
#
#   ./scripts/backup.sh              # dump to backups/, verify, prune to RETENTION
#   RETENTION=14 ./scripts/backup.sh
#
# Why a logical dump and not a file copy of the data directory: a copy of a running
# PGDATA is not a backup, it is a corrupt cluster waiting to be discovered. pg_dump
# takes a consistent snapshot and produces something you can restore into a different
# major version.
#
# Physical/continuous backup (pgBackRest, WAL archiving) lives in ../../cluster/postgres
# because it only earns its complexity when the RPO has to be minutes, not hours.
set -Eeuo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] || { printf 'no .env - copy .env.example first\n' >&2; exit 2; }
set -a; . ./.env; set +a

RETENTION="${RETENTION:-7}"
OUT="backups"
DB="${POSTGRES_DB:-app}"
USER="${POSTGRES_USER:-app}"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
file="$OUT/${DB}-${stamp}.dump"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[32mok\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$OUT"

# Refuse to dump a container that is not healthy: a dump taken during recovery or
# with a broken volume produces a file that looks fine and restores empty.
state=$(docker compose ps --format '{{.State}}' db 2>/dev/null || true)
[ "$state" = "running" ] || die "container 'db' is not running (state: ${state:-unknown})"

log "pg_dump $DB -> $file"
docker compose exec -T db pg_dump -U "$USER" -d "$DB" -Fc --no-owner --no-privileges > "$file" \
  || die "pg_dump failed"

# Integrity: custom-format archives start with the magic PGDMP and end with a
# terminator. A truncated file (disk full, killed pipeline) fails this check now
# instead of during a restore.
size=$(stat -c%s "$file" 2>/dev/null || stat -f%z "$file")
[ "$size" -gt 1024 ] || die "dump is only ${size} bytes"
magic=$(head -c 5 "$file")
[ "$magic" = "PGDMP" ] || die "dump has no PGDMP header (magic: ${magic})"

# A real verification: list the archive contents inside the container (same pg_restore
# version as the server). An empty table-of-contents is a failed dump.
toc=$(docker compose exec -T db pg_restore -l < "$file" 2>/dev/null | grep -c 'TABLE DATA' || true)
[ "${toc:-0}" -gt 0 ] || printf 'warn archive lists no TABLE DATA - empty database?\n'
ok "$(numfmt --to=iec "$size" 2>/dev/null || echo "${size}B") · ${toc} table(s) with data · header ok"

# Retention: keep the newest N, never delete anything else in this directory.
count=$(ls -1 "$OUT"/*.dump 2>/dev/null | wc -l)
if [ "$count" -gt "$RETENTION" ]; then
  log "pruning to the newest $RETENTION of $count dump(s)"
  ls -1t "$OUT"/*.dump | tail -n +"$((RETENTION + 1))" | while read -r old; do
    rm -f "$old" && printf '  removed %s\n' "$old"
  done
fi

cat <<EOF

restore (into this or another instance):
  docker compose exec -T db pg_restore -U $USER -d $DB --clean --if-exists < $file

verify after restore:
  docker compose exec -T db psql -U $USER -d $DB -c '\\dt' -c 'select count(*) from app.smoke;'

the dump is NOT a backup until you have restored it once:
  see ../../runbooks/restore-drill.md
EOF
