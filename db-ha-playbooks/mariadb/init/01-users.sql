-- Application schema owned by MARIADB_USER. Runs only on the bootstrap node,
-- then propagates to the other members via SST.
CREATE DATABASE IF NOT EXISTS appdb CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- The proxy needs a lightweight account for health checks (no privileges).
CREATE USER IF NOT EXISTS 'haproxy_check'@'%' IDENTIFIED BY '';
GRANT USAGE ON *.* TO 'haproxy_check'@'%';

-- MaxScale monitor / routing users. Passwords are rotated out-of-band; these
-- statements create the accounts, not their credentials.
CREATE USER IF NOT EXISTS 'maxscale_monitor'@'%' IDENTIFIED BY 'monitor-pass-change-me';
GRANT REPLICATION CLIENT, USAGE ON *.* TO 'maxscale_monitor'@'%';

CREATE USER IF NOT EXISTS 'maxscale_routing'@'%' IDENTIFIED BY 'routing-pass-change-me';
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE TEMPORARY TABLES, EXECUTE ON appdb.* TO 'maxscale_routing'@'%';

FLUSH PRIVILEGES;
