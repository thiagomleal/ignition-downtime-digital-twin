/*
    test_012_sp_compute_downtime_events.sql
    Tests dbo.sp_compute_downtime_events (012) with hand-made messages.
    Everything runs inside one transaction that ends with ROLLBACK, so no test rows are kept.
    The procedure's own transaction is nested inside the test's: its COMMIT only closes the inner level,
    and the final ROLLBACK undoes its writes too. Side effect: IDENTITY numbers used by the test are not reused.
    Stops without changing anything if dbo.sensor_messages or dbo.downtime_events already has rows.
    Run before the SQL Agent job exists (created by 013), so nothing else calls the procedure meanwhile.
    Run as an admin login in SSMS. Compare each result grid with the "Expected" comment above it.
    All dates are UTC and inside the mapping ranges loaded by populate.py.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;     -- keeps the Messages tab readable
SET XACT_ABORT ON;  -- any error cancels the whole test transaction

-- Step 1: safety check. Existing rows would mix with the test rows and make the results unclear
IF EXISTS (SELECT 1 FROM dbo.sensor_messages)
   OR EXISTS (SELECT 1 FROM dbo.downtime_events)
BEGIN
    PRINT 'sensor_messages or downtime_events is not empty - test skipped, nothing changed';
    RETURN;  -- ends this batch
END

-- Highest error_id before the test, so step 7 shows only rows added during the test
DECLARE @last_error_id INT = (SELECT ISNULL(MAX(error_id), 0) FROM dbo.system_error_log);

BEGIN TRY
    -- Step 2: the test transaction; everything below is undone at the end
    BEGIN TRANSACTION;

    -- Step 3: hand-made messages. Insert order matters for the tie on Line 2 (higher message_id wins)
    INSERT INTO dbo.sensor_messages (sensor_id, message_date, is_running)
    VALUES
        -- Line 1 (sensor 2401011): normal sequence with heartbeats
        (2401011, '2024-01-01 08:00:00', 1),   -- running: opens the first period
        (2401011, '2024-01-01 10:00:00', 1),   -- heartbeat, same state: no change
        (2401011, '2024-01-01 10:40:00', 0),   -- down: closes running, opens down
        (2401011, '2024-01-01 12:40:00', 0),   -- heartbeat, same state: no change
        (2401011, '2024-01-01 13:10:00', 1),   -- running again: stays open
        -- Line 2 (sensor 2401012): two states at the same time
        (2401012, '2024-01-01 08:00:00', 1),   -- inserted first: loses the tie
        (2401012, '2024-01-01 08:00:00', 0),   -- inserted second, higher message_id: wins (down)
        (2401012, '2024-01-01 09:00:00', 1),   -- running
        -- Line 3: sensor swap on 2025-06-16 (2401013 replaced by 2506161)
        (2401013, '2025-06-15 08:00:00', 1),   -- old sensor, still mapped: running
        (2401013, '2025-06-16 09:00:00', 0),   -- old sensor after the swap: unmapped, ignored
        (2506161, '2025-06-16 00:00:00', 0),   -- new sensor at the swap moment: belongs to Line 3 (down)
        -- Line 10 (sensor 2401021, mapped from 2024-01-02)
        (2401021, '2024-01-01 12:00:00', 1),   -- before its mapping starts: ignored
        (2401021, '2024-01-02 06:00:00', 1),   -- first mapped message: opens Line 10's first period
        -- Sensor with no mapping at all
        (9999999, '2024-01-01 09:00:00', 0);   -- ignored

    -- Step 4: first run
    EXEC dbo.sp_compute_downtime_events;

    /* Expected: 8 rows (lines 4 to 9 have no messages, so no periods)
       line 1: running 2024-01-01 08:00 -> 10:40 (160.00 min), down 10:40 -> 13:10 (150.00), running 13:10 -> NULL
       line 2: down 2024-01-01 08:00 -> 09:00 (60.00, sensor 2401012, the second 08:00 message), running 09:00 -> NULL
       line 3: running 2025-06-15 08:00 -> 2025-06-16 00:00 (960.00, sensor 2401013), down 2025-06-16 00:00 -> NULL (sensor 2506161)
       line 10: running 2024-01-02 06:00 -> NULL
       duration_min is NULL on every open period */
    SELECT 'After first run' AS test_step,
           ev.event_id, ev.line_id, ev.is_running, ev.downtime_start, ev.downtime_end, ev.duration_min,
           ev.start_message_id,
           msg.sensor_id,            -- traces the period back to the sensor that started it
           ev.updated_at
    FROM dbo.downtime_events AS ev
    INNER JOIN dbo.sensor_messages AS msg
        ON msg.message_id = ev.start_message_id
    ORDER BY ev.line_id, ev.downtime_start;

    -- Step 5: second run with no new messages
    EXEC dbo.sp_compute_downtime_events;

    -- Expected: exactly the same 8 rows as above, with the same event_id and updated_at values
    SELECT 'After second run (no new messages)' AS test_step,
           ev.event_id, ev.line_id, ev.is_running, ev.downtime_start, ev.downtime_end, ev.duration_min,
           ev.start_message_id, ev.updated_at
    FROM dbo.downtime_events AS ev
    ORDER BY ev.line_id, ev.downtime_start;

    -- Step 6: new messages for Line 1 after its open period (running since 13:10)
    INSERT INTO dbo.sensor_messages (sensor_id, message_date, is_running)
    VALUES
        (2401011, '2024-01-01 15:10:00', 1),   -- heartbeat 2 hours after 13:10: no change
        (2401011, '2024-01-01 15:30:00', 0);   -- down: closes the open period

    EXEC dbo.sp_compute_downtime_events;

    /* Expected: Line 1 only, 4 rows
       running 13:10 -> 15:30 (140.00 min), now closed, with a newer updated_at than the other rows
       down 15:30 -> NULL, a new event_id */
    SELECT 'Line 1 after new messages' AS test_step,
           ev.event_id, ev.line_id, ev.is_running, ev.downtime_start, ev.downtime_end, ev.duration_min,
           ev.start_message_id, ev.updated_at
    FROM dbo.downtime_events AS ev
    WHERE ev.line_id = 1
    ORDER BY ev.downtime_start;

    -- Step 7: errors logged during the test. Expected: no rows
    SELECT 'Errors logged during the test' AS test_step,
           error_id, source_object, error_number, error_procedure, error_line, error_message
    FROM dbo.system_error_log
    WHERE error_id > @last_error_id;

    -- Step 8: undo everything
    ROLLBACK TRANSACTION;

    -- Expected: 0 and 0
    SELECT 'After rollback' AS test_step,
           (SELECT COUNT(*) FROM dbo.sensor_messages) AS sensor_messages_rows,
           (SELECT COUNT(*) FROM dbo.downtime_events) AS downtime_events_rows;

    PRINT 'Test finished - all test rows rolled back';
END TRY
BEGIN CATCH
    -- If the procedure failed, its CATCH already rolled back and wrote a row to system_error_log
    IF @@TRANCOUNT > 0
        ROLLBACK TRANSACTION;

    PRINT 'Test failed - all test rows rolled back. Check dbo.system_error_log for the procedure''s error';
    THROW;  -- shows the original error in the Messages tab
END CATCH
GO
