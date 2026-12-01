-- 01-init.sql — runs once, on an empty data directory, as root.
--
-- The entrypoint already created MYSQL_DATABASE and MYSQL_USER; this file adds the
-- things the env vars cannot express. It is schema bootstrap, not a migration tool.

-- A read-only user for dashboards: applications connect as `app`, reporting as
-- `reporting`. A dashboard that connects as the app user can write.
CREATE USER IF NOT EXISTS 'reporting'@'%' IDENTIFIED BY 'change-me-in-prod';
GRANT SELECT ON app.* TO 'reporting'@'%';

-- The app user owns its schema but must not be able to drop the database itself.
-- (MYSQL_USER from compose already has ALL on MYSQL_DATABASE; this narrows the
-- obvious footgun without taking away what an app needs.)
REVOKE DROP ON app.* FROM 'app'@'%';

CREATE TABLE IF NOT EXISTS app.smoke (
  id         BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  note       VARCHAR(255)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

INSERT INTO app.smoke (note) VALUES ('created by init/01-init.sql');
GRANT SELECT ON app.smoke TO 'reporting'@'%';
