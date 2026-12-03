-- 01-init.sql — runs once, on an empty data directory, as the superuser named in
-- POSTGRES_USER. It is not a migration system: on an existing volume this file is
-- never read again, so treat it as schema bootstrap only.
--
-- Passwords deliberately do NOT appear here. A credential in a git-tracked SQL file
-- is a credential in the history forever. Roles that need one get it from a secret
-- (or a one-off ALTER ROLE) after the container is up.

-- The extension that makes performance work possible: per-statement timing,
-- rows, and buffer hits, aggregated. It needs shared_preload_libraries (already set
-- in docker-compose.yml) - without that line, CREATE EXTENSION fails at boot.
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

-- A read-only role for dashboards and ad-hoc reporting. Dashboards that connect as
-- the owner can write; a reporting role makes that a permission error instead of an
-- incident.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'reporting') THEN
    CREATE ROLE reporting LOGIN;
  END IF;
END
$$;

-- The application schema, owned by the app role. Keeping it separate from `public`
-- means a future search_path default change does not silently move tables.
CREATE SCHEMA IF NOT EXISTS app AUTHORIZATION CURRENT_USER;

GRANT USAGE ON SCHEMA app TO reporting;
-- Future tables created by the app role become readable by `reporting` automatically;
-- without this default privilege, every new table needs a manual GRANT.
ALTER DEFAULT PRIVILEGES IN SCHEMA app GRANT SELECT ON TABLES TO reporting;

-- A table that exists only so the smoke test has something to read. Delete it when
-- you deploy a real schema; it is here so "healthy" can be verified with a query,
-- not just a TCP poke.
CREATE TABLE IF NOT EXISTS app.smoke (
  id        bigserial PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  note      text
);
INSERT INTO app.smoke (note) VALUES ('created by init/01-init.sql');
GRANT SELECT ON app.smoke TO reporting;
