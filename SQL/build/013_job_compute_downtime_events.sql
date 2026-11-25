/*
    013_job_compute_downtime_events.sql
    Creates the SQL Server Agent job "ShopfloorDB - compute downtime events": runs
    dbo.sp_compute_downtime_events every 5 minutes, all day, always on.
    It is the only caller of the procedure.
    Jobs are stored in msdb (SQL Server's system database), so this is the only script that writes outside ShopfloorDB.
    No retries: if a run fails, the next run 5 minutes later starts again from the same open periods.
    The error stays in dbo.system_error_log and in the job history.
    The job runs as its owner (the admin login that runs this script), so ignition_user needs no grant for it.
    Needs 012_sp_compute_downtime_events.sql, and the SQL Server Agent service running (Start Mode Automatic, so the job runs again after a restart).
    Safe to run more than once: if the job exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS.
*/

USE msdb;
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;  -- any error cancels the whole transaction

IF EXISTS (SELECT 1 FROM dbo.sysjobs WHERE name = N'ShopfloorDB - compute downtime events')
BEGIN
    PRINT 'Job "ShopfloorDB - compute downtime events" already exists - skipped';
END
ELSE
BEGIN
    DECLARE @job_id      UNIQUEIDENTIFIER;  -- filled by sp_add_job
    DECLARE @schedule_id INT;               -- filled by sp_add_schedule
    DECLARE @rc          INT;               -- return code of each msdb procedure: 0 = success

    BEGIN TRY
        BEGIN TRANSACTION;  -- all or nothing: no half-created job

        -- The job itself; the owner defaults to the login running this script
        EXEC @rc = dbo.sp_add_job
            @job_name    = N'ShopfloorDB - compute downtime events',
            @enabled     = 1,
            @description = N'Turns sensor_messages into periods in downtime_events (dbo.sp_compute_downtime_events).',
            @job_id      = @job_id OUTPUT;
        IF @rc <> 0 THROW 50001, 'sp_add_job failed', 1;

        -- One T-SQL step. A failure marks the job as failed (the procedure THROWs after logging)
        EXEC @rc = dbo.sp_add_jobstep
            @job_id            = @job_id,
            @step_name         = N'Run sp_compute_downtime_events',
            @subsystem         = N'TSQL',
            @database_name     = N'ShopfloorDB',
            @command           = N'EXEC dbo.sp_compute_downtime_events;',
            @on_success_action = 1,  -- 1 = quit reporting success
            @on_fail_action    = 2,  -- 2 = quit reporting failure
            @retry_attempts    = 0;  -- no retry: the next scheduled run picks up the same work
        IF @rc <> 0 THROW 50002, 'sp_add_jobstep failed', 1;

        -- Every day, every 5 minutes, from 00:00:00 to 23:59:59.
        -- Agent schedules use the server's local time, which does not matter for an all-day interval
        EXEC @rc = dbo.sp_add_schedule
            @schedule_name        = N'ShopfloorDB - every 5 minutes',
            @enabled              = 1,
            @freq_type            = 4,       -- 4 = daily
            @freq_interval        = 1,       -- every 1 day
            @freq_subday_type     = 4,       -- 4 = repeat in minutes
            @freq_subday_interval = 5,       -- every 5 minutes
            @active_start_time    = 0,       -- 00:00:00 (HHMMSS)
            @active_end_time      = 235959,  -- 23:59:59
            @schedule_id          = @schedule_id OUTPUT;
        IF @rc <> 0 THROW 50003, 'sp_add_schedule failed', 1;

        EXEC @rc = dbo.sp_attach_schedule
            @job_id      = @job_id,
            @schedule_id = @schedule_id;
        IF @rc <> 0 THROW 50004, 'sp_attach_schedule failed', 1;

        -- Without a target server, the job exists but never runs
        EXEC @rc = dbo.sp_add_jobserver
            @job_id      = @job_id,
            @server_name = N'(local)';
        IF @rc <> 0 THROW 50005, 'sp_add_jobserver failed', 1;

        COMMIT TRANSACTION;
        PRINT 'Job "ShopfloorDB - compute downtime events" created';
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        PRINT 'Job creation failed - nothing was kept';
        THROW;  -- shows the original error in the Messages tab
    END CATCH
END
GO
