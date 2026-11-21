/*
    test_020_fn_epoch_ms_to_utc.sql
    Tests dbo.fn_epoch_ms_to_utc (020).
    Known epoch values must give the exact UTC date, NULL must stay NULL, and a date turned into
    epoch ms the way 016 and 017 do it (DATEDIFF_BIG) must come back unchanged (round trip).
    Reads and writes no table, so it needs no transaction and does not touch the SQL Agent job.
    Each case prints PASS or FAIL in the Messages tab. Expected: every line PASS.
    Run as an admin login in SSMS, after 020.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.fn_epoch_ms_to_utc', N'FN') IS NULL
BEGIN
    PRINT 'FAIL: the function does not exist - run 020 first. Nothing was tested.';
    RETURN;
END

DECLARE @got DATETIME2(3);

/* A. Known values */
DECLARE @cases TABLE (case_name VARCHAR(10), ms BIGINT, expected DATETIME2(3));
INSERT INTO @cases (case_name, ms, expected)
VALUES ('A1', 0,             '1970-01-01T00:00:00.000'),  -- the epoch itself
       ('A2', 86399999,      '1970-01-01T23:59:59.999'),  -- last millisecond of the first day
       ('A3', 1704067200000, '2024-01-01T00:00:00.000'),  -- first day of the simulated data
       ('A4', 1794268800000, '2026-11-10T00:00:00.000'),  -- the Date Time Input test (2026-11-11)
       ('A5', 1794268800123, '2026-11-10T00:00:00.123');  -- milliseconds kept

DECLARE @name VARCHAR(10), @ms BIGINT, @expected DATETIME2(3);
DECLARE case_cursor CURSOR LOCAL FAST_FORWARD FOR
    SELECT case_name, ms, expected FROM @cases ORDER BY case_name;
OPEN case_cursor;
FETCH NEXT FROM case_cursor INTO @name, @ms, @expected;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @got = dbo.fn_epoch_ms_to_utc(@ms);
    IF @got = @expected
        PRINT 'PASS ' + @name + '. ' + CAST(@ms AS VARCHAR(20)) + ' = ' + CONVERT(VARCHAR(23), @got, 121);
    ELSE
        PRINT 'FAIL ' + @name + '. ' + CAST(@ms AS VARCHAR(20)) + ' expected ' + CONVERT(VARCHAR(23), @expected, 121)
              + ', got ' + ISNULL(CONVERT(VARCHAR(23), @got, 121), 'NULL');
    FETCH NEXT FROM case_cursor INTO @name, @ms, @expected;
END
CLOSE case_cursor;
DEALLOCATE case_cursor;

/* B. NULL in, NULL out (an empty date input, or an open stop's downtime_end) */
IF dbo.fn_epoch_ms_to_utc(NULL) IS NULL
    PRINT 'PASS B. NULL gives NULL';
ELSE
    PRINT 'FAIL B. NULL did not give NULL';

/* C. Round trip: date -> epoch ms (as 016/017 send it) -> date (as the Named Query reads it) */
DECLARE @dates TABLE (d DATETIME2(3));
INSERT INTO @dates (d)
VALUES ('2024-01-06T23:59:59.000'),  -- the weekly shutdown moment
       ('2025-06-16T12:00:00.000'),  -- the Line 3 sensor swap
       ('2026-11-11T18:30:45.678'),  -- milliseconds kept
       (SYSUTCDATETIME());           -- now

IF NOT EXISTS (SELECT 1 FROM @dates
               WHERE dbo.fn_epoch_ms_to_utc(DATEDIFF_BIG(MILLISECOND, '1970-01-01', d)) <> d)
    PRINT 'PASS C. Round trip: 4 dates came back unchanged';
ELSE
    PRINT 'FAIL C. A date changed on the round trip';
GO
