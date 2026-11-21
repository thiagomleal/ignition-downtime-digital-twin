/*
    012_sp_compute_downtime_events.sql
    Creates dbo.sp_compute_downtime_events: turns dbo.sensor_messages into running and down periods
    in dbo.downtime_events. Called only by the SQL Agent job, every 5 minutes.
    Each line's open period (downtime_end NULL) marks where processing stopped, so only newer messages are read.
    Rules kept here, because downtime_events does not enforce them:
    - No overlapping periods: each new period starts where the previous one ends.
    - No two periods in a row with the same state: a period closes only when the state really changes.
    - Closing a period also sets updated_at.
    - A line with no events starts from its first message at or after the mapping's effective_start.
    Messages from unmapped sensors are ignored here and stay in dbo.sensor_messages.
    A message not newer than the line's open period is ignored (known limitation).
    If two messages of a line share the same time, the highest message_id wins.
    Failures: ROLLBACK, log to dbo.system_error_log, then THROW so the job is marked as failed.
    WITH RECOMPILE builds a fresh plan on every run (a few milliseconds every 5 minutes): a plan cached
    while the tables were empty made each run take 35 to 47 s instead of 1 to 2 s once they held about
    126,000 messages, holding locks that slowed the simulator (incident 2026-11-05).
    Needs tables 005, 006, 007 and 011.
    Safe to run more than once: CREATE OR ALTER replaces the procedure; no data is changed by this script.
    Run as an admin login in SSMS (ignition_user cannot create procedures).
*/

USE ShopfloorDB;
GO

-- Saved with the procedure when it is created. Writing to a table with filtered indexes or a persisted
-- computed column needs both ON, whatever tool runs this script (sqlcmd has QUOTED_IDENTIFIER OFF by default)
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_compute_downtime_events
WITH RECOMPILE
AS
BEGIN
    SET NOCOUNT ON;     -- no "rows affected" messages in the job history
    SET XACT_ABORT ON;  -- any error cancels the whole transaction

    DECLARE @run_started DATETIME2(3) = SYSUTCDATETIME();  -- UTC; groups the errors of one run in the log

    BEGIN TRY
        BEGIN TRANSACTION;  -- all or nothing: a failed run leaves no partial periods

        -- Step 1: new messages of each line, matched to the line by date
        WITH line_messages AS
        (
            SELECT
                map.line_id,
                msg.message_id,
                msg.message_date,
                msg.is_running,
                open_period.is_running AS open_is_running,  -- NULL when the line has no open period
                -- 1 = the message that counts when several of a line share the same time
                ROW_NUMBER() OVER (PARTITION BY map.line_id, msg.message_date
                                   ORDER BY msg.message_id DESC) AS tie_rank
            FROM dbo.sensor_line_mapping AS map  -- unmapped sensors have no row here, so they are left out
            LEFT JOIN dbo.downtime_events AS open_period
                ON  open_period.line_id = map.line_id
                AND open_period.downtime_end IS NULL
            INNER JOIN dbo.sensor_messages AS msg
                ON  msg.sensor_id = map.sensor_id
                AND msg.message_date >= map.effective_start
                -- effective_end is exclusive: at a sensor swap, that moment belongs to the new sensor
                AND (map.effective_end IS NULL OR msg.message_date < map.effective_end)
                -- ISNULL wraps the open period's column, not message_date, so the index can still seek.
                -- The very old date means "no limit" for a line with no open period
                AND msg.message_date > ISNULL(open_period.downtime_start, '0001-01-01')
        ),
        -- Step 2: each message next to the state before it
        with_previous AS
        (
            SELECT
                line_id,
                message_id,
                message_date,
                is_running,
                -- The first message of a line compares with the open period (NULL if there is none)
                LAG(is_running, 1, open_is_running)
                    OVER (PARTITION BY line_id ORDER BY message_date) AS previous_state
            FROM line_messages
            WHERE tie_rank = 1
        )
        -- Step 3: keep only real state changes; heartbeats with the same state drop out here.
        -- WHERE runs before LEAD, so next_change is the next state change, not the next message
        SELECT
            line_id,
            message_id,
            message_date,
            is_running,
            LEAD(message_date) OVER (PARTITION BY line_id ORDER BY message_date) AS next_change  -- NULL = last change, period stays open
        INTO #state_changes
        FROM with_previous
        WHERE previous_state IS NULL        -- first message of a line with no events: opens its first period
           OR previous_state <> is_running;

        -- Step 4: close each open period at its line's first state change.
        -- This comes before the INSERT because a line can only have one open period (UQ_downtime_events_open_per_line)
        UPDATE ev
        SET ev.downtime_end = first_change.message_date,
            ev.updated_at   = SYSUTCDATETIME()  -- the default only fills it on INSERT
        FROM dbo.downtime_events AS ev
        INNER JOIN
        (
            SELECT line_id, MIN(message_date) AS message_date
            FROM #state_changes
            GROUP BY line_id
        ) AS first_change
            ON first_change.line_id = ev.line_id
        WHERE ev.downtime_end IS NULL;

        -- Step 5: one new period per state change, ending where the next one starts.
        -- ORDER BY makes event_id follow time within each line
        INSERT INTO dbo.downtime_events (line_id, is_running, downtime_start, downtime_end, start_message_id)
        SELECT line_id, is_running, message_date, next_change, message_id
        FROM #state_changes
        ORDER BY line_id, message_date;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -- ROLLBACK first: a log row inserted before it would be rolled back too
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        INSERT INTO dbo.system_error_log
            (source_object, run_started, error_number, error_severity, error_state,
             error_procedure, error_line, error_message)
        VALUES
            (N'sp_compute_downtime_events', @run_started, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(),
             ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE());

        THROW;  -- sends the original error back, so the SQL Agent job is marked as failed
    END CATCH
END
GO

PRINT 'dbo.sp_compute_downtime_events created or updated';
GO
