/*
    test_014_trg_sensor_line_mapping_no_overlap.sql
    Tests dbo.trg_sensor_line_mapping_no_overlap (014). Each case runs in its own transaction that
    ends with ROLLBACK, so no rows are left behind. (A rejected statement dooms its transaction,
    so the cases cannot share one transaction.) Rolled-back inserts still use up IDENTITY numbers,
    so the next real mapping row may skip a few ids; this is harmless.
    Each case prints PASS or FAIL in the Messages tab. Expected: every line PASS.
    Test rows use line 10 on 2024-01-01, the day before its sensor 2401021 was installed,
    and unused sensor numbers 9999001 to 9999005.
    Run as an admin login in SSMS, after 014.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.trg_sensor_line_mapping_no_overlap', N'TR') IS NULL
BEGIN
    PRINT 'FAIL: the trigger does not exist - run 014 first. Nothing was tested.';
    RETURN;
END

DECLARE @rows_before INT = (SELECT COUNT(*) FROM dbo.sensor_line_mapping);

/* 0. The current mappings have no overlaps (read-only, same rule as the trigger) */
IF EXISTS (SELECT 1
           FROM dbo.sensor_line_mapping AS a
           INNER JOIN dbo.sensor_line_mapping AS b
               ON  b.id > a.id
               AND (b.line_id = a.line_id OR b.sensor_id = a.sensor_id)
               AND b.effective_start < ISNULL(a.effective_end, '9999-12-31 23:59:59.999')
               AND a.effective_start < ISNULL(b.effective_end, '9999-12-31 23:59:59.999'))
    PRINT 'FAIL 0. The current mappings already overlap';
ELSE
    PRINT 'PASS 0. The current mappings have no overlaps';

/* 1. A valid row, touching nothing: accepted */
BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
    VALUES (9999001, 10, '2024-01-01 06:00:00', '2024-01-01 12:00:00');
    PRINT 'PASS 1. Valid row accepted';
END TRY
BEGIN CATCH
    PRINT 'FAIL 1. Valid row rejected: ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 2. A range ending exactly when another starts (2401021 on line 10 at 2024-01-02 00:00): accepted */
BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
    VALUES (9999002, 10, '2024-01-01 12:00:00', '2024-01-02 00:00:00');
    PRINT 'PASS 2. Touching range accepted';
END TRY
BEGIN CATCH
    PRINT 'FAIL 2. Touching range rejected: ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 3. A second sensor on line 1 while 2401011 is its current sensor: rejected */
BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
    VALUES (9999003, 1, '2025-01-01 00:00:00', '2025-02-01 00:00:00');
    PRINT 'FAIL 3. Two sensors on one line accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50001
        PRINT 'PASS 3. Two sensors on one line rejected: ' + ERROR_MESSAGE();
    ELSE
        PRINT 'FAIL 3. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 4. Sensor 2401011 (line 1 since 2024-01-01) also on line 10, which is free at that time: rejected */
BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
    VALUES (2401011, 10, '2024-01-01 06:00:00', '2024-01-01 12:00:00');
    PRINT 'FAIL 4. One sensor on two lines accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50001
        PRINT 'PASS 4. One sensor on two lines rejected: ' + ERROR_MESSAGE();
    ELSE
        PRINT 'FAIL 4. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 5. UPDATE stretching 2401013's past range on line 3 into 2506161's (from 2025-06-16): rejected */
BEGIN TRANSACTION;
BEGIN TRY
    UPDATE dbo.sensor_line_mapping
    SET effective_end = '2025-07-01 00:00:00'
    WHERE sensor_id = 2401013 AND line_id = 3;
    PRINT 'FAIL 5. Overlapping update accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50001
        PRINT 'PASS 5. Overlapping update rejected: ' + ERROR_MESSAGE();
    ELSE
        PRINT 'FAIL 5. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 6. Two new rows in one INSERT that overlap each other on line 10: rejected */
BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
    VALUES (9999004, 10, '2024-01-01 06:00:00', '2024-01-01 12:00:00'),
           (9999005, 10, '2024-01-01 09:00:00', '2024-01-01 11:00:00');
    PRINT 'FAIL 6. Overlapping rows in one insert accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50001
        PRINT 'PASS 6. Overlapping rows in one insert rejected: ' + ERROR_MESSAGE();
    ELSE
        PRINT 'FAIL 6. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 7. Nothing left behind */
IF (SELECT COUNT(*) FROM dbo.sensor_line_mapping) = @rows_before
   AND NOT EXISTS (SELECT 1 FROM dbo.sensor_line_mapping WHERE sensor_id BETWEEN 9999001 AND 9999005)
   AND EXISTS (SELECT 1 FROM dbo.sensor_line_mapping
               WHERE sensor_id = 2401013 AND line_id = 3 AND effective_end = '2025-06-16 00:00:00')
    PRINT 'PASS 7. No test rows left; 2401013''s range unchanged';
ELSE
    PRINT 'FAIL 7. Test rows were left behind or a row was changed';
GO
