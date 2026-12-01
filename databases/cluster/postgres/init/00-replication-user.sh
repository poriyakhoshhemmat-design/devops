#!/usr/bin/env bash
# Runs once, only on first init of the primary (docker-entrypoint-initdb.d).
# Creates the replication, application and monitoring roles, then appends the
# pg_hba rules replication actually needs.
set -Eeuo pipefail

: "${PG_REPL_USER:=repl_user}"
: "${PG_REPL_PASSWORD:?PG_REPL_PASSWORD is required}"
: "${PG_APP_USER:=app}"
: "${PG_APP_PASSWORD:?PG_APP_PASSWORD is required}"
: "${PG_EXPORTER_PASSWORD:=exporter-pass-change-me}"
: "${PG_DATABASE:=appdb}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-EOSQL
    -- Streaming replication role: REPLICATION only, never superuser.
    CREATE ROLE "${PG_REPL_USER}" WITH REPLICATION LOGIN PASSWORD '${PG_REPL_PASSWORD}';

    -- Application role: owns the schema, cannot touch pg_catalog or roles.
    CREATE ROLE "${PG_APP_USER}" WITH LOGIN PASSWORD '${PG_APP_PASSWORD}';

    -- Monitoring role for postgres_exporter. pg_monitor is a predefined role
    -- that grants read access to statistics, nothing else.
    CREATE ROLE exporter WITH LOGIN PASSWORD '${PG_EXPORTER_PASSWORD}';
    GRANT pg_monitor TO exporter;

    GRANT CONNECT ON DATABASE "${PG_DATABASE}" TO "${PG_APP_USER}", exporter;
    GRANT USAGE, CREATE ON SCHEMA public TO "${PG_APP_USER}";
EOSQL

# The image's default pg_hba.conf trusts local sockets and uses md5 for hosts.
# Replication needs an explicit host line or pg_basebackup is rejected.
{
  echo "# --- appended by 00-replication-user.sh ---"
  echo "host    replication     ${PG_REPL_USER}     0.0.0.0/0      scram-sha-256"
  echo "host    all             ${PG_APP_USER}      0.0.0.0/0      scram-sha-256"
  echo "host    all             exporter           0.0.0.0/0      scram-sha-256"
} >> "${PGDATA}/pg_hba.conf"

echo "[init] roles ready: ${PG_REPL_USER} (replication), ${PG_APP_USER} (app), exporter (monitor)"
