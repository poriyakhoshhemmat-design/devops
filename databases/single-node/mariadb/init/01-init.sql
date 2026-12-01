-- 01-init.sql — runs once, on an empty data directory, as root.
--
-- MariaDB differences from MySQL that show up in real schemas:
--   * JSON is an alias for LONGTEXT + a CHECK (json_valid); there is no binary type
--   * utf8mb4_uca1400_* collations (11.x) are not interchangeable with MySQL's 0900_*
--   * sequences are first-class objects (CREATE SEQUENCE), not just AUTO_INCREMENT

CREATE USER IF NOT EXISTS 'reporting'@'%' IDENTIFIED BY 'change-me-in-prod';
GRANT SELECT ON app.* TO 'reporting'@'%';

CREATE TABLE IF NOT EXISTS app.smoke (
  id         BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  payload    LONGTEXT NULL CHECK (payload IS NULL OR json_valid(payload)),
  note       VARCHAR(255)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_uca1400_ai_ci;

INSERT INTO app.smoke (note, payload) VALUES ('created by init/01-init.sql', '{"engine":"mariadb"}');
GRANT SELECT ON app.smoke TO 'reporting'@'%';
