/*
    test_016_sp_get_downtime_summary.sql
    Tests dbo.sp_get_downtime_summary (016).
    Cases A to F use two test lines (32000 and 32001) with hand-made periods, created inside one
    transaction that ends with ROLLBACK, so the expected minutes are exact and nothing is left behind.
    The report window is 2024-01-03 00:00 to 10:00 UTC (600 minutes):
      line 32000: running 2024-01-02 22:00 - 02:00 (120 min inside the window), down 02:00 - 03:00 (60),
                  running 03:00 - 08:00 (300), down from 08:00, still open (120 up to the window end)
      line 32001: no period before 04:00 (240 min no data), running from 04:00, still open (360)
    The real lines also appear in the results; their values are only used to check the plant row.
    Error cases E1 to E4 need no data and run after the rollback.
    Each case prints PASS or FAIL in the Messages tab. Expected: every line PASS.
    Rolled-back inserts still use up IDENTITY numbers in sensor_line_mapping and downtime_events; harmless.
    counting_end comes back as epoch milliseconds (BIGINT, changed 2026-11-11). Each call is captured in
    #raw (BIGINT, the procedure's exact shape; the capture fails if it is not a number) and copied into
    #r with dbo.fn_epoch_ms_to_utc (020), so the checks compare dates as before.
    Run as an admin login in SSMS, after 016 and 020.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.sp_get_downtime_summary', N'P') IS NULL
BEGIN
    PRINT 'FAIL: the procedure does not exist - run 016 first. Nothing was tested.';
    RETURN;
END

DECLARE @log_rows INT          = (SELECT COUNT(*) FROM dbo.system_error_log);
DECLARE @start    DATETIME2(3) = '2024-01-03 00:00:00';
DECLARE @end      DATETIME2(3) = '2024-01-03 10:00:00';
DECLARE @json     NVARCHAR(MAX);
DECLARE @detail   NVARCHAR(1000);
DECLARE @plant_value VARCHAR(30);  -- one plant-row value for a FAIL message
DECLARE @before   DATETIME2(3);
DECLARE @future_start DATETIME2(3);
DECLARE @future_end   DATETIME2(3);

-- A #temp table lives as long as the SSMS session, so a copy left by an earlier run is removed first
DROP TABLE IF EXISTS #r;
DROP TABLE IF EXISTS #raw;

-- The procedure's result set exactly as returned (counting_end = epoch ms), captured with INSERT ... EXEC
CREATE TABLE #raw
(
    row_type       VARCHAR(5),
    line_id        SMALLINT,
    line_num       SMALLINT,
    run_min        DECIMAL(12, 2),
    down_min       DECIMAL(12, 2),
    excluded_min   DECIMAL(12, 2),
    no_data_min    DECIMAL(12, 2),
    uptime_pct     DECIMAL(5, 2),
    status         VARCHAR(8),
    lines_counted  INT,
    exclusions_cut INT,
    counting_end   BIGINT
);

-- The same rows with counting_end turned back into a UTC date; the checks read this table
CREATE TABLE #r
(
    row_type       VARCHAR(5),
    line_id        SMALLINT,
    line_num       SMALLINT,
    run_min        DECIMAL(12, 2),
    down_min       DECIMAL(12, 2),
    excluded_min   DECIMAL(12, 2),
    no_data_min    DECIMAL(12, 2),
    uptime_pct     DECIMAL(5, 2),
    status         VARCHAR(8),
    lines_counted  INT,
    exclusions_cut INT,
    counting_end   DATETIME2(3)
);

BEGIN TRANSACTION;

INSERT INTO dbo.lines (line_id, line_num) VALUES (32000, 32000), (32001, 32001);

INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
VALUES (9999201, 32000, '2024-01-01 00:00:00', NULL),
       (9999202, 32001, '2024-01-01 00:00:00', NULL);

INSERT INTO dbo.downtime_events (line_id, is_running, downtime_start, downtime_end, start_message_id)
VALUES (32000, 1, '2024-01-02 22:00:00', '2024-01-03 02:00:00', 1),
       (32000, 0, '2024-01-03 02:00:00', '2024-01-03 03:00:00', 1),
       (32000, 1, '2024-01-03 03:00:00', '2024-01-03 08:00:00', 1),
       (32000, 0, '2024-01-03 08:00:00', NULL,                  1),
       (32001, 1, '2024-01-03 04:00:00', NULL,                  1);

/* A. No exclusions: plain split, open period cut at the window end, no data before the first period,
      and the plant row adds up the counted lines */
BEGIN TRY
    DELETE FROM #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_summary @period_start = @start, @period_end = @end;
    INSERT INTO #r SELECT row_type, line_id, line_num, run_min, down_min, excluded_min, no_data_min, uptime_pct,
                          status, lines_counted, exclusions_cut, dbo.fn_epoch_ms_to_utc(counting_end) FROM #raw;

    IF EXISTS (SELECT 1 FROM #r WHERE row_type = 'line' AND line_id = 32000
                 AND run_min = 420 AND down_min = 180 AND excluded_min = 0 AND no_data_min = 0
                 AND uptime_pct = 70.00 AND status = 'normal')
        PRINT 'PASS A1. Line 32000: 420 run, 180 down (open period cut at the window end), 70.00%';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('run ', run_min, ', down ', down_min, ', excluded ', excluded_min,
                                ', no data ', no_data_min, ', uptime ', uptime_pct, ', ', status)
        FROM #r WHERE line_id = 32000;
        PRINT 'FAIL A1. Line 32000 expected 420 / 180 / 0 / 0, 70.00, normal; got ' + ISNULL(@detail, 'no row');
    END

    IF EXISTS (SELECT 1 FROM #r WHERE row_type = 'line' AND line_id = 32001
                 AND run_min = 360 AND down_min = 0 AND excluded_min = 0 AND no_data_min = 240
                 AND uptime_pct = 100.00 AND status = 'normal')
        PRINT 'PASS A2. Line 32001: 360 run, 240 no data before its first period, 100.00%';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('run ', run_min, ', down ', down_min, ', excluded ', excluded_min,
                                ', no data ', no_data_min, ', uptime ', uptime_pct, ', ', status)
        FROM #r WHERE line_id = 32001;
        PRINT 'FAIL A2. Line 32001 expected 360 / 0 / 0 / 240, 100.00, normal; got ' + ISNULL(@detail, 'no row');
    END

    -- The plant row is rounded from the exact totals, the line rows one by one: allow 0.05 minutes
    IF EXISTS (SELECT 1 FROM #r AS p
               WHERE p.row_type = 'plant'
                 AND ABS(p.run_min  - (SELECT SUM(run_min)  FROM #r WHERE row_type = 'line' AND status IN ('normal', 'partial'))) <= 0.05
                 AND ABS(p.down_min - (SELECT SUM(down_min) FROM #r WHERE row_type = 'line' AND status IN ('normal', 'partial'))) <= 0.05
                 AND p.lines_counted = (SELECT COUNT(*) FROM #r WHERE row_type = 'line' AND status IN ('normal', 'partial'))
                 AND p.exclusions_cut = 0
                 AND p.counting_end = @end)
        PRINT 'PASS A3. Plant row adds up the counted lines; no exclusions cut; counting ends at the window end';
    ELSE
        PRINT 'FAIL A3. Plant row does not match the line rows';
END TRY
BEGIN CATCH
    PRINT 'FAIL A. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* B. Two overlapping exclusions on line 32000 (01:00 - 02:30 and 02:00 - 03:30) are merged into
      01:00 - 03:30 (150 min) and subtracted once: run 60 + 30 excluded, down 60 excluded */
-- XACT_STATE() = -1: an error in an earlier case doomed the transaction; it can only be rolled back
IF XACT_STATE() = -1
    PRINT 'SKIP B. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    SET @json = N'[{"line_id":32000,"exclusion_start":"2024-01-03 01:00:00","exclusion_end":"2024-01-03 02:30:00"},
                   {"line_id":32000,"exclusion_start":"2024-01-03 02:00:00","exclusion_end":"2024-01-03 03:30:00"}]';
    DELETE FROM #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_summary @period_start = @start, @period_end = @end, @exclusions_json = @json;
    INSERT INTO #r SELECT row_type, line_id, line_num, run_min, down_min, excluded_min, no_data_min, uptime_pct,
                          status, lines_counted, exclusions_cut, dbo.fn_epoch_ms_to_utc(counting_end) FROM #raw;

    IF EXISTS (SELECT 1 FROM #r WHERE row_type = 'line' AND line_id = 32000
                 AND run_min = 330 AND down_min = 120 AND excluded_min = 150 AND no_data_min = 0
                 AND uptime_pct = 73.33 AND status = 'partial')
        PRINT 'PASS B. Overlapping exclusions merged and subtracted once: 330 run, 120 down, 150 excluded';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('run ', run_min, ', down ', down_min, ', excluded ', excluded_min,
                                ', no data ', no_data_min, ', uptime ', uptime_pct, ', ', status)
        FROM #r WHERE line_id = 32000;
        PRINT 'FAIL B. Expected 330 / 120 / 150 / 0, 73.33, partial (180 excluded = counted twice); got ' + ISNULL(@detail, 'no row');
    END
END TRY
BEGIN CATCH
    PRINT 'FAIL B. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* C. An exclusion reaching outside the window (2024-01-02 00:00 - 2024-01-03 05:00) on line 32001:
      cut to 00:00 - 05:00; only 04:00 - 05:00 falls on a period; counted in exclusions_cut */
IF XACT_STATE() = -1
    PRINT 'SKIP C. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    SET @json = N'[{"line_id":32001,"exclusion_start":"2024-01-02 00:00:00","exclusion_end":"2024-01-03 05:00:00"}]';
    DELETE FROM #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_summary @period_start = @start, @period_end = @end, @exclusions_json = @json;
    INSERT INTO #r SELECT row_type, line_id, line_num, run_min, down_min, excluded_min, no_data_min, uptime_pct,
                          status, lines_counted, exclusions_cut, dbo.fn_epoch_ms_to_utc(counting_end) FROM #raw;

    IF EXISTS (SELECT 1 FROM #r WHERE row_type = 'line' AND line_id = 32001
                 AND run_min = 300 AND down_min = 0 AND excluded_min = 60 AND no_data_min = 240
                 AND status = 'partial')
       AND EXISTS (SELECT 1 FROM #r WHERE row_type = 'plant' AND exclusions_cut = 1)
        PRINT 'PASS C. Exclusion cut to the window and reported (exclusions_cut = 1): 300 run, 60 excluded, 240 no data';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('run ', run_min, ', excluded ', excluded_min, ', no data ', no_data_min, ', ', status)
        FROM #r WHERE line_id = 32001;
        SET @plant_value = NULL;  -- PRINT cannot hold a subquery, so the value is read into a variable first
        SELECT @plant_value = CAST(exclusions_cut AS VARCHAR(30)) FROM #r WHERE row_type = 'plant';
        PRINT 'FAIL C. Expected 300 / 60 excluded / 240 no data, partial, exclusions_cut 1; got '
              + ISNULL(@detail, 'no row') + ', exclusions_cut ' + ISNULL(@plant_value, 'none');
    END
END TRY
BEGIN CATCH
    PRINT 'FAIL C. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* D. Line 32000 excluded for the whole window: status 'excluded', no uptime, left out of the plant row */
IF XACT_STATE() = -1
    PRINT 'SKIP D. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    SET @json = N'[{"line_id":32000,"exclusion_start":"2024-01-03 00:00:00","exclusion_end":"2024-01-03 10:00:00"}]';
    DELETE FROM #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_summary @period_start = @start, @period_end = @end, @exclusions_json = @json;
    INSERT INTO #r SELECT row_type, line_id, line_num, run_min, down_min, excluded_min, no_data_min, uptime_pct,
                          status, lines_counted, exclusions_cut, dbo.fn_epoch_ms_to_utc(counting_end) FROM #raw;

    IF EXISTS (SELECT 1 FROM #r WHERE row_type = 'line' AND line_id = 32000
                 AND run_min = 0 AND down_min = 0 AND excluded_min = 600 AND uptime_pct IS NULL
                 AND status = 'excluded')
       AND EXISTS (SELECT 1 FROM #r AS p
                   WHERE p.row_type = 'plant'
                     AND p.lines_counted = (SELECT COUNT(*) FROM #r WHERE row_type = 'line' AND status IN ('normal', 'partial'))
                     AND ABS(p.run_min - (SELECT SUM(run_min) FROM #r WHERE row_type = 'line' AND status IN ('normal', 'partial'))) <= 0.05)
        PRINT 'PASS D. Fully excluded line: 600 excluded, no uptime, not counted in the plant row';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('run ', run_min, ', down ', down_min, ', excluded ', excluded_min,
                                ', uptime ', ISNULL(CAST(uptime_pct AS VARCHAR(10)), 'NULL'), ', ', status)
        FROM #r WHERE line_id = 32000;
        PRINT 'FAIL D. Expected 0 / 0 / 600, uptime NULL, excluded, not counted; got ' + ISNULL(@detail, 'no row');
    END
END TRY
BEGIN CATCH
    PRINT 'FAIL D. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* F. A period reaching into the future (last hour to tomorrow): counting stops at now, so line 32000's
      open down period counts about 60 minutes, not 25 hours */
IF XACT_STATE() = -1
    PRINT 'SKIP F. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    SET @before       = SYSUTCDATETIME();
    SET @future_start = DATEADD(HOUR, -1, @before);
    SET @future_end   = DATEADD(DAY, 1, @before);
    DELETE FROM #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_summary @period_start = @future_start, @period_end = @future_end;
    INSERT INTO #r SELECT row_type, line_id, line_num, run_min, down_min, excluded_min, no_data_min, uptime_pct,
                          status, lines_counted, exclusions_cut, dbo.fn_epoch_ms_to_utc(counting_end) FROM #raw;

    IF EXISTS (SELECT 1 FROM #r WHERE row_type = 'plant'
                 AND counting_end >= @before AND counting_end <= SYSUTCDATETIME())
       AND EXISTS (SELECT 1 FROM #r WHERE row_type = 'line' AND line_id = 32000
                     AND run_min = 0 AND down_min BETWEEN 59.9 AND 61 AND status = 'normal')
        PRINT 'PASS F. Counting stops at now: the open down period counts about 60 minutes';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('down ', down_min, ', ', status) FROM #r WHERE line_id = 32000;
        SET @plant_value = NULL;
        SELECT @plant_value = CONVERT(VARCHAR(23), counting_end, 121) FROM #r WHERE row_type = 'plant';
        PRINT 'FAIL F. Expected counting_end = now and about 60 down minutes; got ' + ISNULL(@detail, 'no row')
              + ', counting_end ' + ISNULL(@plant_value, 'none');
    END
END TRY
BEGIN CATCH
    PRINT 'FAIL F. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* E1. Period start not before its end: 50020 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_summary @period_start = @end, @period_end = @start;
    PRINT 'FAIL E1. A period ending before it starts was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50020 PRINT 'PASS E1. Bad period rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E1. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E2. Text that is not JSON: 50021 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_summary @period_start = @start, @period_end = @end, @exclusions_json = N'not json';
    PRINT 'FAIL E2. Invalid JSON was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50021 PRINT 'PASS E2. Invalid JSON rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E2. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E3. An exclusion ending before it starts: 50022 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_summary @period_start = @start, @period_end = @end,
         @exclusions_json = N'[{"line_id":1,"exclusion_start":"2024-01-03 05:00:00","exclusion_end":"2024-01-03 04:00:00"}]';
    PRINT 'FAIL E3. An exclusion ending before it starts was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50022 PRINT 'PASS E3. Backwards exclusion rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E3. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E4. An exclusion on a line that does not exist: 50022 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_summary @period_start = @start, @period_end = @end,
         @exclusions_json = N'[{"line_id":31999,"exclusion_start":"2024-01-03 01:00:00","exclusion_end":"2024-01-03 02:00:00"}]';
    PRINT 'FAIL E4. An exclusion on a missing line was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50022 PRINT 'PASS E4. Missing line rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E4. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* G. Nothing left behind, nothing logged */
IF NOT EXISTS (SELECT 1 FROM dbo.lines WHERE line_id IN (32000, 32001))
   AND NOT EXISTS (SELECT 1 FROM dbo.sensor_line_mapping WHERE sensor_id IN (9999201, 9999202))
   AND (SELECT COUNT(*) FROM dbo.system_error_log) = @log_rows
    PRINT 'PASS G. Test lines removed and no rows added to system_error_log';
ELSE
    PRINT 'FAIL G. Test rows were left behind or rows were added to system_error_log';

DROP TABLE IF EXISTS #r;  -- clean up, so the next run in this session starts fresh
DROP TABLE IF EXISTS #raw;
GO
