#!/usr/bin/env bash
# Bootstrap a PostgreSQL streaming replica from the primary, then start it.
#
# Idempotent: on every start after the first, the data directory already holds
# a cluster and the script just hands over to the upstream entrypoint.
set -Eeuo pipefail

: "${PGDATA:?PGDATA must be set}"
PRIMARY_HOST="${PG_PRIMARY_HOST:-pg-primary}"
PRIMARY_PORT="${PG_PRIMARY_PORT:-5432}"
REPL_USER="${PG_REPL_USER:-repl_user}"

log() { printf '[replica-bootstrap] %s\n' "$*"; }

if [ -s "$PGDATA/PG_VERSION" ]; then
  log "existing cluster found in $PGDATA - starting as standby"
  exec docker-entrypoint.sh postgres "$@"
fi

log "waiting for primary ${PRIMARY_HOST}:${PRIMARY_PORT} (user ${REPL_USER})"
for i in $(seq 1 60); do
  if pg_isready -h "$PRIMARY_HOST" -p "$PRIMARY_PORT" -U "$REPL_USER" -q; then
    break
  fi
  [ "$i" -eq 60 ] && { log "primary never became reachable"; exit 1; }
  sleep 2
done

log "pg_basebackup from ${PRIMARY_HOST}"
mkdir -p "$PGDATA"
# -R writes standby.signal + primary_conninfo, which is what makes this a standby.
pg_basebackup \
  --host="$PRIMARY_HOST" \
  --port="$PRIMARY_PORT" \
  --username="$REPL_USER" \
  --pgdata="$PGDATA" \
  --wal-method=stream \
  --checkpoint=fast \
  --progress \
  --verbose \
  --write-recovery-conf

chmod 700 "$PGDATA"

log "standby ready - handing over to the upstream entrypoint"
exec docker-entrypoint.sh postgres "$@"
