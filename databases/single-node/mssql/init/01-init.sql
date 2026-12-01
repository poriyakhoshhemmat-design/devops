-- 01-init.sql — schema bootstrap for SQL Server, run by the one-shot `init` service.
--
-- Unlike MySQL/Postgres there is no initdb hook: sqlservr is the entrypoint and it
-- runs nothing but itself. Hence `docker compose --profile init run --rm init`.
--
-- Written to be re-runnable (IF NOT EXISTS everywhere) so an accidental second run
-- is a no-op rather than an error. DDL in SQL Server is not transactional across
-- batches, so each batch is guarded individually rather than relying on a rollback.

IF DB_ID('app') IS NULL
BEGIN
    CREATE DATABASE app;
END
GO

-- Snapshot isolation: readers do not block writers. Without it, a reporting query
-- takes shared locks and the app's writes queue behind it - the classic "the
-- dashboard froze the app" incident.
ALTER DATABASE app SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
GO

USE app;
GO

IF NOT EXISTS (SELECT 1 FROM sys.tables WHERE name = 'smoke' AND schema_id = SCHEMA_ID('dbo'))
BEGIN
    CREATE TABLE dbo.smoke (
        id         BIGINT IDENTITY(1,1) PRIMARY KEY,
        created_at DATETIME2(3) NOT NULL CONSTRAINT df_smoke_created DEFAULT SYSUTCDATETIME(),
        note       NVARCHAR(255) NULL
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM dbo.smoke)
    INSERT INTO dbo.smoke (note) VALUES (N'created by init/01-init.sql');
GO

-- A login for the application, with exactly the rights it needs: read/write on its
-- schema, nothing at the server level. sa is for the init container, not the app.
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = 'app')
BEGIN
    -- CHECK_POLICY also rejects a password that CONTAINS the login name - a real
    -- trap: 'ChangeMe-App-Pass' fails for login `app` with the generic "not complex
    -- enough" message. The password below avoids every account name on purpose.
    CREATE LOGIN app WITH PASSWORD = 'ChangeMe-LoginOne-2026!', CHECK_POLICY = ON;
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'app')
BEGIN
    CREATE USER app FOR LOGIN app;
    ALTER ROLE db_datareader ADD MEMBER app;
    ALTER ROLE db_datawriter ADD MEMBER app;
END
GO

-- Read-only login for dashboards, and the grant that makes it actually read-only.
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = 'reporting')
    CREATE LOGIN reporting WITH PASSWORD = 'ChangeMe-LoginTwo-2026!', CHECK_POLICY = ON;
GO
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'reporting')
BEGIN
    CREATE USER reporting FOR LOGIN reporting;
    ALTER ROLE db_datareader ADD MEMBER reporting;
    DENY INSERT, UPDATE, DELETE ON SCHEMA::dbo TO reporting;
END
GO

SELECT DB_NAME() AS database_name, @@VERSION AS version;
GO
