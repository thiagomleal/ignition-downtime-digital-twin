/*
    reset_simulator_data.sql
    Empties the three simulated tables so the simulator rebuilds the whole history on its next tick:
    dbo.downtime_issues, then dbo.downtime_events (issues point to events), then dbo.sensor_messages.
    The IDENTITY counters are reset, so the new rows start again at ID 1, as in a new database.
    Not touched: lines, roles, people, downtime_reasons, sensor_line_mapping, the filter tables
    and system_error_log.
    DESTRUCTIVE: deleted rows cannot be recovered. They are simulated and are rebuilt by the simulator.

    How to use:
    1. Designer: disable the Gateway timer "simulator_tick" and save (SQL cannot check it).
    2. SSMS: disable the SQL Agent job "ShopfloorDB - compute downtime events" (this script checks it).
    3. Run with @commit = 0: a preview. Everything is done inside a transaction and rolled back.
    4. Run with @commit = 1: the same, but committed.
    5. Check the reset with tests\check_reset_simulator_data.sql.
    6. Enable the timer "simulator_tick" and wait for "History complete up to ..." in the Gateway log
       (filter: simulator), then enable the job. History first, then the job (two-phase process).
    Run as an admin login in SSMS.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;  -- any error cancels the whole transaction

DECLARE @commit BIT = 0;  -- 0 = preview (ROLLBACK), 1 = keep the changes (COMMIT)

-- The job could build periods from messages in the middle of the delete
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs
           WHERE name = N'ShopfloorDB - compute downtime events' AND enabled = 1)
BEGIN
    PRINT 'The SQL Agent job is still enabled - disable it first. Nothing was changed.';
    RETURN;  -- ends this batch
END

SELECT 'Before' AS moment,
       (SELECT COUNT(*) FROM dbo.sensor_messages) AS sensor_messages_rows,
       (SELECT COUNT(*) FROM dbo.downtime_events) AS downtime_events_rows,
       (SELECT COUNT(*) FROM dbo.downtime_issues) AS downtime_issues_rows;

BEGIN TRY
    BEGIN TRANSACTION;

    -- Children first: downtime_issues.event_id is a foreign key to downtime_events.
    -- DELETE, not TRUNCATE: a table referenced by a foreign key cannot be truncated
    DELETE FROM dbo.downtime_issues;
    DELETE FROM dbo.downtime_events;
    DELETE FROM dbo.sensor_messages;

    -- RESEED 0 on a table that has had rows: the next row gets ID 1
    DBCC CHECKIDENT ('dbo.downtime_issues', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.downtime_events', RESEED, 0) WITH NO_INFOMSGS;
    DBCC CHECKIDENT ('dbo.sensor_messages', RESEED, 0) WITH NO_INFOMSGS;

    -- Expected: 0, 0, 0
    SELECT 'After (inside the transaction)' AS moment,
           (SELECT COUNT(*) FROM dbo.sensor_messages) AS sensor_messages_rows,
           (SELECT COUNT(*) FROM dbo.downtime_events) AS downtime_events_rows,
           (SELECT COUNT(*) FROM dbo.downtime_issues) AS downtime_issues_rows;

    IF @commit = 1
    BEGIN
        COMMIT TRANSACTION;
        PRINT 'Committed: the simulated tables are empty. Enable the timer, wait for ''History complete'', then enable the job.';
    END
    ELSE
    BEGIN
        ROLLBACK TRANSACTION;
        PRINT 'Preview only: rolled back, nothing was changed. Set @commit = 1 to run it for real.';
    END
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0
        ROLLBACK TRANSACTION;

    PRINT 'Reset failed - rolled back, nothing was changed.';
    THROW;  -- shows the original error in the Messages tab
END CATCH
GO
