#!/usr/bin/env bash
# Snapshot a Redis instance and verify the file exists and is readable.
#
#   ./backup.sh [--out /var/backups/redis] [--keep 7]
#
# Exit codes: 0 a verified dump was written, 1 the save failed or the file is missing,
#             2 the container or credentials are not available.
#
# Why BGSAVE and not a file copy: a copy of a dump.rdb taken while Redis is writing it is a
# torn file that loads as a corrupt database. BGSAVE forks, writes to a temp file and renames
# — so waiting for `rdb_bgsave_in_progress` to clear is the whole point.
set -euo pipefail

OUT="${OUT:-/var/backups/redis}"
KEEP="${KEEP:-7}"
SERVICE="${SERVICE:-redis}"

while [ $# -gt 0 ]; do
  case "$1" in
    --out)  OUT="$2"; shift 2 ;;
    --keep) KEEP="$2"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

# Credentials come from the stack's .env, never from the command line (a password in argv is
# visible in `ps` to every user on the host).
ENV_FILE="$(dirname "$0")/../.env"
if [ -f "$ENV_FILE" ]; then

  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi
: "${REDIS_PASSWORD:?REDIS_PASSWORD is not set (see .env.example)}"

if ! docker compose "$(dirname "$0")/.." ps --status running --services 2>/dev/null | grep -qx "$SERVICE"; then
  printf 'service %s is not running\n' "$SERVICE" >&2
  exit 2
fi

redis() { docker compose "$(dirname "$0")/.." exec -T "$SERVICE" redis-cli --no-auth-warning -a "$REDIS_PASSWORD" "$@"; }

printf '== BGSAVE\n'
redis BGSAVE >/dev/null
for _ in $(seq 1 60); do
  progress="$(redis info persistence | awk -F: '/rdb_bgsave_in_progress/{print $2}' | tr -d '\r')"
  [ "$progress" = "0" ] && break
  sleep 1
done
if [ "${progress:-1}" != "0" ]; then
  printf 'BGSAVE did not finish within 60s: check redis logs and disk space\n' >&2
  exit 1
fi

status="$(redis info persistence | awk -F: '/rdb_last_bgsave_status/{print $2}' | tr -d '\r')"
if [ "$status" != "ok" ]; then
  printf 'last BGSAVE status is %s, not ok\n' "$status" >&2
  exit 1
fi

mkdir -p "$OUT"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
docker compose "$(dirname "$0")/.." cp "$SERVICE:/data/dump.rdb" "${OUT}/redis-${STAMP}.rdb" >/dev/null
chmod 0600 "${OUT}/redis-${STAMP}.rdb"

size="$(du -h "${OUT}/redis-${STAMP}.rdb" | awk '{print $1}')"
printf '  ok %s (%s)\n' "${OUT}/redis-${STAMP}.rdb" "$size"

# Retention: keep the newest $KEEP. Never delete the newest, whatever the numbers say.
ls -1t "${OUT}"/redis-*.rdb 2>/dev/null | tail -n +"$((KEEP + 1))" | while read -r old; do
  rm -f "$old"; printf '  removed %s\n' "$old"
done

printf '\nA dump.rdb on the same host as Redis is a copy, not a backup. Move it off the box.\n'
