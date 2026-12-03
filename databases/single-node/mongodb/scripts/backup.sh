#!/usr/bin/env bash
# Consistent logical backup of a live MongoDB, using --oplog.
#
#   ./backup.sh [--out /var/backups/mongodb] [--keep 7] [--db app]
#
# Exit codes: 0 a verified dump exists, 1 the dump failed or is empty, 2 the container or
# credentials are missing.
#
# Why mongodump --oplog: a plain dump of a live server is a set of files collected over
# several seconds, and writes that land between two collections make the restore internally
# inconsistent. --oplog records the oplog window during the dump, and mongorestore
# --oplogReplay applies it, producing a point-in-time-consistent snapshot.
#
# The alternative is a filesystem/volume snapshot (with the journal flushed), which is faster
# and needs no replay - but it is only consistent if the snapshot is atomic. On a cloud block
# store it often is; on a plain directory copy it is not.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-/var/backups/mongodb}"
KEEP="${KEEP:-7}"
DB="${DB:-}"
SERVICE="${SERVICE:-mongo}"

while [ $# -gt 0 ]; do
  case "$1" in
    --out)  OUT="$2"; shift 2 ;;
    --keep) KEEP="$2"; shift 2 ;;
    --db)   DB="$2"; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

ENV_FILE="$ROOT/.env"
if [ -f "$ENV_FILE" ]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi
: "${MONGO_ADMIN_PASSWORD:?MONGO_ADMIN_PASSWORD is not set}"

if ! docker compose "$ROOT" ps --status running --services 2>/dev/null | grep -qx "$SERVICE"; then
  printf 'service %s is not running\n' "$SERVICE" >&2
  exit 2
fi

mkdir -p "$OUT"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
ARCHIVE="${OUT}/mongo-${STAMP}.archive.gz"

printf '== mongodump --oplog%s\n' "${DB:+ (db: $DB)}"
# --gzip compresses as it streams; --oplog is the consistency guarantee. Both are in the
# container, so the archive is written inside and copied out - no client tools on the host.
docker compose "$ROOT" exec -T "$SERVICE" sh -c "
  set -e
  mono='mongodb://${MONGO_ADMIN_USER:-admin}:${MONGO_ADMIN_PASSWORD}@localhost:27017/admin?authSource=admin'
  mongodump --uri=\"\$mono\" ${DB:+--db=$DB} --oplog --gzip --archive=/tmp/backup.archive
  echo dumped
" >/dev/null

docker compose "$ROOT" cp "$SERVICE:/tmp/backup.archive" "$ARCHIVE" >/dev/null
docker compose "$ROOT" exec -T "$SERVICE" rm -f /tmp/backup.archive
chmod 0600 "$ARCHIVE"

size="$(du -h "$ARCHIVE" | awk '{print $1}')"
printf '  ok %s (%s)\n' "$ARCHIVE" "$size"

# A zero-length archive is a failed dump that exited 0 in some versions; check, do not assume.
if [ ! -s "$ARCHIVE" ]; then
  printf 'archive is empty: treating as a failed backup\n' >&2
  rm -f "$ARCHIVE"; exit 1
fi

ls -1t "${OUT}"/mongo-*.archive.gz 2>/dev/null | tail -n +"$((KEEP + 1))" | while read -r old; do
  rm -f "$old"; printf '  removed %s\n' "$old"
done

cat <<'EOF'

Restore, into an empty database, with the oplog replayed:

  mongorestore --uri="mongodb://admin:***@localhost:27017/admin?authSource=admin" \
    --oplogReplay --gzip --archive=/path/to/mongo-YYYYMMDDTHHMMSSZ.archive.gz

Restore into a scratch instance first and check a document count. A backup that has never
been restored is a hypothesis.
EOF
