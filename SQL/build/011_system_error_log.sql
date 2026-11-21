/*
    011_system_error_log.sql
    Creates dbo.system_error_log: one row per failure of a stored procedure or trigger.
    It protects the system from itself: rows are added only when database code fails while running,
    never for production events (plant alarms are handled in Ignition).
    Replaces the old pipeline_error_log (there is no pipeline any more: everything is in ShopfloorDB).
    How rows are written:
    - Procedures: in the CATCH block, ROLLBACK first, then INSERT the log row, then THROW
      (a row inserted before the rollback would be rolled back too; THROW keeps the SQL Agent job "failed").
    - Triggers: a trigger runs inside the caller's transaction, so its error is logged by the calling
      procedure's CATCH block (error_procedure holds the trigger's name).
    No foreign keys: the log must accept a row whatever state the rest of the database is in.
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.system_error_log', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.system_error_log already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.system_error_log
    (
        error_id        INT IDENTITY(1,1)    NOT NULL,  -- assigned automatically; grows with time, so ORDER BY error_id DESC = latest first
        source_object   NVARCHAR(128)        NOT NULL,  -- procedure or trigger whose CATCH block logged the error
        run_started     DATETIME2(3)         NOT NULL,  -- UTC; when that execution began (groups errors of one run)
        error_number    INT                  NOT NULL,  -- ERROR_NUMBER()
        error_severity  INT                  NOT NULL,  -- ERROR_SEVERITY()
        error_state     INT                  NOT NULL,  -- ERROR_STATE()
        error_procedure NVARCHAR(128)        NULL,      -- ERROR_PROCEDURE(): where the error happened (can be a nested procedure or a trigger); NULL in some cases
        error_line      INT                  NULL,      -- ERROR_LINE()
        error_message   NVARCHAR(4000)       NOT NULL,  -- ERROR_MESSAGE() (4000 characters max)
        logged_at       DATETIME2(3)         NOT NULL
            CONSTRAINT DF_system_error_log_logged_at DEFAULT (SYSUTCDATETIME()), -- UTC; when the row was written

        CONSTRAINT PK_system_error_log PRIMARY KEY (error_id)
    );

    PRINT 'dbo.system_error_log created';
END
GO
