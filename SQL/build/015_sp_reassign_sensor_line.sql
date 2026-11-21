/*
    015_sp_reassign_sensor_line.sql
    Creates dbo.sp_reassign_sensor_line: makes @sensor_id the current sensor of @new_line_id, from now.
    Covers both real cases:
    - replacing a line's sensor (e.g. 2401013 -> 2506161 on line 3): the line's old sensor is closed;
    - moving a sensor to another line: its old mapping is closed, and its old line is left without
      a sensor (gaps are allowed by design).
    The move always happens now (SYSUTCDATETIME()), never back-dated: a back-dated move would contradict
    the periods sp_compute_downtime_events has already built.
    Blocked (error, nothing changed) when either line (the sensor's current line or the new line):
    - has open downtime (its open period in downtime_events is down), or
    - has an open issue (downtime_issues.fixed_at NULL).
    Known limitation: downtime_events is updated by the job every 5 minutes, so a line that went down
    in the last few minutes may not show as down yet.
    Errors:
      50010 sensor number outside 1 to 9999999      50013 open downtime on one of the lines
      50011 the line does not exist                 50014 open issue on one of the lines
      50012 the sensor is already the current sensor of that line
    50010 to 50014 are rule rejections, not failures, so they are not logged. Any other error (including
    the 014 trigger's 50001, which the checks should make impossible) is rolled back, logged to
    dbo.system_error_log and sent back with THROW.
    Returns the rows it changed: the new mapping ('opened') and the mappings it closed ('closed').
    Only Supervisors may reassign sensors; the Perspective screen enforces that, not this procedure.
    Needs tables 001, 005, 007, 008, 011 and the trigger 014.
    Safe to run more than once: CREATE OR ALTER replaces the procedure; no data is changed by this script.
    Run as an admin login in SSMS (ignition_user cannot create procedures).
*/

USE ShopfloorDB;
GO

-- Saved with the procedure when it is created, as in 012
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_reassign_sensor_line
    @sensor_id   INT,
    @new_line_id SMALLINT
AS
BEGIN
    SET NOCOUNT ON;     -- no "rows affected" messages
    SET XACT_ABORT ON;  -- any error cancels the whole transaction

    DECLARE @run_started         DATETIME2(3) = SYSUTCDATETIME();
    DECLARE @now                 DATETIME2(3) = @run_started;  -- the moment of the move, used for every row
    DECLARE @old_mapping_id      INT;       -- the sensor's current mapping, if any
    DECLARE @old_line_id         SMALLINT;  -- the sensor's current line, if any
    DECLARE @replaced_mapping_id INT;       -- the new line's current mapping, if any (its old sensor)
    DECLARE @new_mapping_id      INT;
    DECLARE @busy_line_id        SMALLINT;
    DECLARE @message             NVARCHAR(2048);

    BEGIN TRY
        BEGIN TRANSACTION;

        -- 1. Input
        IF @sensor_id IS NULL OR @sensor_id NOT BETWEEN 1 AND 9999999
        BEGIN
            SET @message = CONCAT(N'Sensor number ', ISNULL(CAST(@sensor_id AS NVARCHAR(20)), N'NULL'),
                                  N' is outside 1 to 9999999.');
            THROW 50010, @message, 1;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.lines WHERE line_id = @new_line_id)
        BEGIN
            SET @message = CONCAT(N'Line ', ISNULL(CAST(@new_line_id AS NVARCHAR(10)), N'NULL'), N' does not exist.');
            THROW 50011, @message, 1;
        END

        -- 2. Current mappings of the sensor and of the new line.
        -- UPDLOCK, HOLDLOCK keep these rows (or their absence) locked until COMMIT, so two moves
        -- made at the same moment cannot both pass the checks
        SELECT @old_mapping_id = map.id,
               @old_line_id    = map.line_id
        FROM dbo.sensor_line_mapping AS map WITH (UPDLOCK, HOLDLOCK)
        WHERE map.sensor_id = @sensor_id
          AND map.effective_end IS NULL;

        SELECT @replaced_mapping_id = map.id
        FROM dbo.sensor_line_mapping AS map WITH (UPDLOCK, HOLDLOCK)
        WHERE map.line_id = @new_line_id
          AND map.effective_end IS NULL;

        IF @old_line_id = @new_line_id
        BEGIN
            SET @message = CONCAT(N'Sensor ', @sensor_id, N' is already the current sensor of line ',
                                  @new_line_id, N'. Nothing was changed.');
            THROW 50012, @message, 1;
        END

        -- 3. Both lines must be idle. IN ignores @old_line_id when it is NULL (a sensor with no line yet)
        SELECT TOP (1) @busy_line_id = ev.line_id
        FROM dbo.downtime_events AS ev
        WHERE ev.line_id IN (@old_line_id, @new_line_id)
          AND ev.downtime_end IS NULL
          AND ev.is_running = 0;

        IF @busy_line_id IS NOT NULL
        BEGIN
            SET @message = CONCAT(N'Line ', @busy_line_id, N' has open downtime. ',
                                  N'Reassign the sensor once the line is running again.');
            THROW 50013, @message, 1;
        END

        SELECT TOP (1) @busy_line_id = ev.line_id
        FROM dbo.downtime_issues AS i
        INNER JOIN dbo.downtime_events AS ev
            ON ev.event_id = i.event_id
        WHERE ev.line_id IN (@old_line_id, @new_line_id)
          AND i.fixed_at IS NULL;

        IF @busy_line_id IS NOT NULL
        BEGIN
            SET @message = CONCAT(N'Line ', @busy_line_id, N' has an open issue. ',
                                  N'Reassign the sensor once the issue is fixed.');
            THROW 50014, @message, 1;
        END

        -- 4. Close the sensor's current mapping and the new line's current mapping, at the same moment
        UPDATE dbo.sensor_line_mapping
        SET effective_end = @now
        WHERE id IN (@old_mapping_id, @replaced_mapping_id);

        -- 5. Open the new mapping. It starts exactly where the closed ones end, so the 014 trigger
        -- sees touching ranges, not overlaps
        INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
        VALUES (@sensor_id, @new_line_id, @now, NULL);

        SET @new_mapping_id = SCOPE_IDENTITY();  -- the id just created in this scope

        COMMIT TRANSACTION;

        -- 6. What changed, for the screen
        SELECT CASE WHEN map.id = @new_mapping_id THEN 'opened' ELSE 'closed' END AS change,
               map.id, map.sensor_id, map.line_id, map.effective_start, map.effective_end
        FROM dbo.sensor_line_mapping AS map
        WHERE map.id IN (@new_mapping_id, @old_mapping_id, @replaced_mapping_id)
        ORDER BY map.effective_start, map.id;
    END TRY
    BEGIN CATCH
        -- ROLLBACK first: a log row inserted before it would be rolled back too
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        -- Rule rejections (50010 to 50014) are expected answers, not failures: not logged
        IF ERROR_NUMBER() NOT BETWEEN 50010 AND 50014
            INSERT INTO dbo.system_error_log
                (source_object, run_started, error_number, error_severity, error_state,
                 error_procedure, error_line, error_message)
            VALUES
                (N'sp_reassign_sensor_line', @run_started, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(),
                 ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE());

        THROW;  -- sends the original error back to the caller (the Perspective screen or SSMS)
    END CATCH
END
GO

PRINT 'dbo.sp_reassign_sensor_line created or updated';
GO
