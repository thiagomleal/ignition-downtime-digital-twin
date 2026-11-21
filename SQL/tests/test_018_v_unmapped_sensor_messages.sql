/*
    test_018_v_unmapped_sensor_messages.sql
    Tests dbo.v_unmapped_sensor_messages (018).
    Cases A1 to A5 use two test lines (32000, 32001), three test sensors and hand-made messages,
    created inside one transaction that ends with ROLLBACK, so nothing is left behind:
      9999301  never mapped                                   message 2024-01-15 12:00  -> listed
      9999302  mapped to 32000 from 2024-02-01 to 2024-03-01  message 2024-01-15 12:00  -> listed (before the start)
                                                              message 2024-02-10 12:00  -> not listed (inside)
                                                              message 2024-03-01 00:00  -> listed (end is excluded)
                                                              message 2024-02-01 00:00  -> not listed (start is included)
      9999303  mapped to 32001 from 2024-02-01, no end        message 2024-05-01 12:00  -> not listed (current mapping)
    Case R checks the real data after the rollback: only the simulator's two unmapped sensors,
    2401013 (Line 3's old sensor, after 2025-06-16) and 2607011 (never mapped), should appear.
    Each case prints PASS or FAIL in the Messages tab. Expected: every line PASS.
    Rolled-back inserts still use up IDENTITY numbers (sensor_line_mapping, sensor_messages); harmless.
    Run as an admin login in SSMS, after 018.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.v_unmapped_sensor_messages', N'V') IS NULL
BEGIN
    PRINT 'FAIL: the view does not exist - run 018 first. Nothing was tested.';
    RETURN;
END

DECLARE @detail NVARCHAR(1000);

BEGIN TRANSACTION;

BEGIN TRY
    INSERT INTO dbo.lines (line_id, line_num) VALUES (32000, 32000), (32001, 32001);

    INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
    VALUES (9999302, 32000, '2024-02-01 00:00:00', '2024-03-01 00:00:00'),
           (9999303, 32001, '2024-02-01 00:00:00', NULL);

    INSERT INTO dbo.sensor_messages (sensor_id, message_date, is_running)
    VALUES (9999301, '2024-01-15 12:00:00', 1),
           (9999302, '2024-01-15 12:00:00', 1),
           (9999302, '2024-02-10 12:00:00', 1),
           (9999302, '2024-03-01 00:00:00', 0),
           (9999302, '2024-02-01 00:00:00', 1),
           (9999303, '2024-05-01 12:00:00', 1);

    /* A1. A sensor that was never mapped is listed */
    IF EXISTS (SELECT 1 FROM dbo.v_unmapped_sensor_messages
               WHERE sensor_id = 9999301 AND message_date = '2024-01-15 12:00')
        PRINT 'PASS A1. Never-mapped sensor 9999301 listed';
    ELSE
        PRINT 'FAIL A1. Never-mapped sensor 9999301 is missing from the view';

    /* A2. A message before the mapping starts is listed */
    IF EXISTS (SELECT 1 FROM dbo.v_unmapped_sensor_messages
               WHERE sensor_id = 9999302 AND message_date = '2024-01-15 12:00')
        PRINT 'PASS A2. Message before the mapping start listed';
    ELSE
        PRINT 'FAIL A2. Message before the mapping start is missing from the view';

    /* A3. A message at exactly effective_end is listed (the end is excluded) */
    IF EXISTS (SELECT 1 FROM dbo.v_unmapped_sensor_messages
               WHERE sensor_id = 9999302 AND message_date = '2024-03-01 00:00')
        PRINT 'PASS A3. Message at exactly effective_end listed (end excluded, as in 012)';
    ELSE
        PRINT 'FAIL A3. Message at exactly effective_end is missing from the view';

    /* A4. Messages inside the mapping, including exactly at effective_start, are not listed */
    IF NOT EXISTS (SELECT 1 FROM dbo.v_unmapped_sensor_messages
                   WHERE sensor_id = 9999302
                     AND message_date IN ('2024-02-10 12:00', '2024-02-01 00:00'))
        PRINT 'PASS A4. Messages inside the mapping (and at its start) not listed';
    ELSE
        PRINT 'FAIL A4. A message inside the mapping, or at its start, was listed';

    /* A5. A message under a current mapping (no end) is not listed; and exactly 3 test rows in all */
    IF NOT EXISTS (SELECT 1 FROM dbo.v_unmapped_sensor_messages WHERE sensor_id = 9999303)
       AND (SELECT COUNT(*) FROM dbo.v_unmapped_sensor_messages
            WHERE sensor_id IN (9999301, 9999302, 9999303)) = 3
        PRINT 'PASS A5. Current mapping not listed; exactly 3 test messages listed';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('9999303 rows: ',
                                (SELECT COUNT(*) FROM dbo.v_unmapped_sensor_messages WHERE sensor_id = 9999303),
                                ', test rows: ',
                                (SELECT COUNT(*) FROM dbo.v_unmapped_sensor_messages
                                 WHERE sensor_id IN (9999301, 9999302, 9999303)));
        PRINT 'FAIL A5. Expected 0 rows for 9999303 and 3 test rows; got ' + @detail;
    END
END TRY
BEGIN CATCH
    PRINT 'FAIL A. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* R. Real data: only the simulator's two unmapped sensors appear */
IF (SELECT COUNT(DISTINCT sensor_id) FROM dbo.v_unmapped_sensor_messages) = 2
   AND NOT EXISTS (SELECT 1 FROM dbo.v_unmapped_sensor_messages
                   WHERE sensor_id NOT IN (2401013, 2607011))
    PRINT 'PASS R. Real data: only sensors 2401013 and 2607011 are unmapped';
ELSE
BEGIN
    SELECT @detail = STRING_AGG(CAST(sensor_id AS VARCHAR(10)), ', ')
    FROM (SELECT DISTINCT sensor_id FROM dbo.v_unmapped_sensor_messages) AS s;
    PRINT 'FAIL R. Expected only 2401013 and 2607011; got ' + ISNULL(@detail, 'none');
END

/* G. Nothing left behind */
IF NOT EXISTS (SELECT 1 FROM dbo.lines WHERE line_id IN (32000, 32001))
   AND NOT EXISTS (SELECT 1 FROM dbo.sensor_line_mapping WHERE sensor_id IN (9999302, 9999303))
   AND NOT EXISTS (SELECT 1 FROM dbo.sensor_messages WHERE sensor_id IN (9999301, 9999302, 9999303))
    PRINT 'PASS G. Test lines, mappings and messages removed';
ELSE
    PRINT 'FAIL G. Test rows were left behind';

-- Optional look at the real data: one row per unmapped sensor (shown in the Results tab)
SELECT sensor_id,
       COUNT(*)          AS messages,
       MIN(message_date) AS first_message,
       MAX(message_date) AS last_message
FROM dbo.v_unmapped_sensor_messages
GROUP BY sensor_id
ORDER BY sensor_id;
GO
