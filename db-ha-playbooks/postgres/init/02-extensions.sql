-- Extensions and schema hardening. Runs after 00-replication-user.sh on first
-- init of the primary only; replicas inherit everything through pg_basebackup.
--
-- pg_stat_statements needs shared_preload_libraries, set in the compose command
-- (or postgresql.conf). CREATE EXTENSION here is what makes the view available.
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS btree_gin;

-- Postgres 15+ already revokes CREATE on public; be explicit so the intent is
-- readable and does not depend on the server version's defaults.
REVOKE ALL ON SCHEMA public FROM PUBLIC;

-- Queryable health surface for the app team, without exposing statistics tables.
CREATE OR REPLACE VIEW public.replication_health AS
SELECT client_addr,
       application_name,
       state,
       sync_state,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn)) AS lag,
       replay_lag
FROM pg_stat_replication;

GRANT SELECT ON public.replication_health TO exporter;

COMMENT ON SCHEMA public IS 'application objects; writes through role app';
COMMENT ON VIEW public.replication_health IS 'lag and state per standby, safe for the app team';
