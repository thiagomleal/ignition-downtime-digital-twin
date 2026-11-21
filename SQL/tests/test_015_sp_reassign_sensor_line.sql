/*
    test_015_sp_reassign_sensor_line.sql
    Tests dbo.sp_reassign_sensor_line (015). Each case runs in its own transaction that ends with
    ROLLBACK, so the simulator and the job never see the test moves and no rows are left behind.
    (A rejected call dooms its transaction, so the cases cannot share one transaction.)
    Rolled-back inserts still use up IDENTITY numbers in sensor_line_mapping; this is harmless.
    Each case prints PASS, FAIL or SKIP in the Messages tab. Expected: every line PASS.
    The successful cases (1 and 2) also show the procedure's result grid ('opened' / 'closed' rows).
    The data is live, so the test picks two lines that are idle right now (current sensor, open period
    running, no open issue). If fewer than two are idle, the cases that need them print SKIP.
    Test sensors use unused numbers 9999101 to 9999104.
    Run as an admin login in SSMS, after 014 and 015.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.sp_reassign_sensor_line', N'P') IS NULL
BEGIN
    PRINT 'FAIL: the procedure does not exist - run 015 first. Nothing was tested.';
    RETURN;
END

-- State before the tests, compared in case 6
DECLARE @mapping_check BIGINT = (SELECT SUM(CAST(BINARY_CHECKSUM(id, sensor_id, line_id, effective_start, effective_end)
                                                 AS BIGINT)) FROM dbo.sensor_line_mapping);
DECLARE @mapping_rows  INT    = (SELECT COUNT(*) FROM dbo.sensor_line_mapping);
DECLARE @log_rows      INT    = (SELECT COUNT(*) FROM dbo.system_error_log);

-- Two idle lines and their current sensors
DECLARE @idle TABLE (position INT, line_id SMALLINT, sensor_id INT);
INSERT INTO @idle (position, line_id, sensor_id)
SELECT TOP (2) ROW_NUMBER() OVER (ORDER BY map.line_id), map.line_id, map.sensor_id
FROM dbo.sensor_line_mapping AS map
WHERE map.effective_end IS NULL
  AND EXISTS (SELECT 1 FROM dbo.downtime_events AS ev
              WHERE ev.line_id = map.line_id AND ev.downtime_end IS NULL AND ev.is_running = 1)
  AND NOT EXISTS (SELECT 1 FROM dbo.downtime_issues AS i
                  INNER JOIN dbo.downtime_events AS ev ON ev.event_id = i.event_id
                  WHERE ev.line_id = map.line_id AND i.fixed_at IS NULL)
ORDER BY map.line_id;

DECLARE @line_a   SMALLINT = (SELECT line_id   FROM @idle WHERE position = 1);
DECLARE @sensor_a INT      = (SELECT sensor_id FROM @idle WHERE position = 1);
DECLARE @line_b   SMALLINT = (SELECT line_id   FROM @idle WHERE position = 2);
DECLARE @sensor_b INT      = (SELECT sensor_id FROM @idle WHERE position = 2);
DECLARE @event_id BIGINT;
DECLARE @person_id INT;

IF @line_b IS NULL
    PRINT 'Fewer than two idle lines right now: cases 1, 2, 3c, 4 and 5 will SKIP. Run again in a few minutes.';
ELSE
    PRINT CONCAT('Idle lines used: line ', @line_a, ' (sensor ', @sensor_a, ') and line ', @line_b,
                 ' (sensor ', @sensor_b, ')');

/* 1. Replace line A's sensor with a new sensor: old row closed, new row current */
IF @line_b IS NULL
    PRINT 'SKIP 1. Replace a line''s sensor';
ELSE
BEGIN
    BEGIN TRANSACTION;
    BEGIN TRY
        EXEC dbo.sp_reassign_sensor_line @sensor_id = 9999101, @new_line_id = @line_a;

        IF EXISTS (SELECT 1 FROM dbo.sensor_line_mapping
                   WHERE sensor_id = 9999101 AND line_id = @line_a AND effective_end IS NULL)
           AND NOT EXISTS (SELECT 1 FROM dbo.sensor_line_mapping
                           WHERE sensor_id = @sensor_a AND effective_end IS NULL)
            PRINT 'PASS 1. Replace a line''s sensor: new sensor current, old sensor closed';
        ELSE
            PRINT 'FAIL 1. Replace a line''s sensor: the mappings are not as expected';
    END TRY
    BEGIN CATCH
        PRINT 'FAIL 1. Replace a line''s sensor raised an error: ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 2. Move line A's sensor to line B: both old rows closed, line A left with no sensor */
IF @line_b IS NULL
    PRINT 'SKIP 2. Move a sensor to another line';
ELSE
BEGIN
    BEGIN TRANSACTION;
    BEGIN TRY
        EXEC dbo.sp_reassign_sensor_line @sensor_id = @sensor_a, @new_line_id = @line_b;

        IF EXISTS (SELECT 1 FROM dbo.sensor_line_mapping
                   WHERE sensor_id = @sensor_a AND line_id = @line_b AND effective_end IS NULL)
           AND NOT EXISTS (SELECT 1 FROM dbo.sensor_line_mapping
                           WHERE sensor_id = @sensor_b AND effective_end IS NULL)
           AND NOT EXISTS (SELECT 1 FROM dbo.sensor_line_mapping
                           WHERE line_id = @line_a AND effective_end IS NULL)
            PRINT 'PASS 2. Move a sensor: it is current on line B, line B''s old sensor closed, line A has no sensor';
        ELSE
            PRINT 'FAIL 2. Move a sensor: the mappings are not as expected';
    END TRY
    BEGIN CATCH
        PRINT 'FAIL 2. Move a sensor raised an error: ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 3a. Sensor number outside 1 to 9999999: error 50010 */
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.sp_reassign_sensor_line @sensor_id = 0, @new_line_id = 1;
    PRINT 'FAIL 3a. Bad sensor number accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50010
        PRINT 'PASS 3a. Bad sensor number rejected: ' + ERROR_MESSAGE();
    ELSE
        PRINT 'FAIL 3a. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 3b. A line that does not exist: error 50011 */
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.sp_reassign_sensor_line @sensor_id = 9999102, @new_line_id = 32767;
    PRINT 'FAIL 3b. Missing line accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50011
        PRINT 'PASS 3b. Missing line rejected: ' + ERROR_MESSAGE();
    ELSE
        PRINT 'FAIL 3b. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 3c. The sensor is already the current sensor of that line: error 50012 */
IF @line_b IS NULL
    PRINT 'SKIP 3c. Already on that line';
ELSE
BEGIN
    BEGIN TRANSACTION;
    BEGIN TRY
        EXEC dbo.sp_reassign_sensor_line @sensor_id = @sensor_a, @new_line_id = @line_a;
        PRINT 'FAIL 3c. A move to the same line accepted';
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 50012
            PRINT 'PASS 3c. Already on that line rejected: ' + ERROR_MESSAGE();
        ELSE
            PRINT 'FAIL 3c. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 4. Open downtime on the line: error 50013 (line A's open period is set to down inside the transaction) */
IF @line_b IS NULL
    PRINT 'SKIP 4. Open downtime';
ELSE
BEGIN
    BEGIN TRANSACTION;
    BEGIN TRY
        UPDATE dbo.downtime_events
        SET is_running = 0
        WHERE line_id = @line_a AND downtime_end IS NULL;

        EXEC dbo.sp_reassign_sensor_line @sensor_id = 9999103, @new_line_id = @line_a;
        PRINT 'FAIL 4. A move on a line with open downtime accepted';
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 50013
            PRINT 'PASS 4. Open downtime rejected: ' + ERROR_MESSAGE();
        ELSE
            PRINT 'FAIL 4. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 5. Open issue on the line: error 50014 (an open issue is added to line A's latest stop inside the transaction) */
IF @line_b IS NULL
    PRINT 'SKIP 5. Open issue';
ELSE
BEGIN
    SET @event_id  = (SELECT TOP (1) event_id FROM dbo.downtime_events
                      WHERE line_id = @line_a AND is_running = 0 ORDER BY event_id DESC);
    SET @person_id = (SELECT TOP (1) person_id FROM dbo.people WHERE active_flag = 1 ORDER BY person_id);

    BEGIN TRANSACTION;
    BEGIN TRY
        INSERT INTO dbo.downtime_issues (event_id, person_id)  -- fixed_at NULL = open
        VALUES (@event_id, @person_id);

        EXEC dbo.sp_reassign_sensor_line @sensor_id = 9999104, @new_line_id = @line_a;
        PRINT 'FAIL 5. A move on a line with an open issue accepted';
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 50014
            PRINT 'PASS 5. Open issue rejected: ' + ERROR_MESSAGE();
        ELSE
            PRINT 'FAIL 5. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 6. Nothing left behind: mappings unchanged, nothing logged (rule rejections are not logged) */
IF (SELECT COUNT(*) FROM dbo.sensor_line_mapping) = @mapping_rows
   AND (SELECT SUM(CAST(BINARY_CHECKSUM(id, sensor_id, line_id, effective_start, effective_end) AS BIGINT))
        FROM dbo.sensor_line_mapping) = @mapping_check
   AND (SELECT COUNT(*) FROM dbo.system_error_log) = @log_rows
    PRINT 'PASS 6. Mappings unchanged and no rows added to system_error_log';
ELSE
    PRINT 'FAIL 6. Mappings changed or rows were added to system_error_log';
GO
