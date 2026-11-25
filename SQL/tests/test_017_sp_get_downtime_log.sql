/*
    test_017_sp_get_downtime_log.sql
    Tests dbo.sp_get_downtime_log (017).
    Updated 2026-11-17 for the list parameters (@line_ids, @reason_ids, @person_ids, JSON arrays):
    cases A1 to A6 and B1 to B3 keep their meaning, written with the new parameters; added A7 (line
    columns), B4 (two reasons), C1 (two lines in one call, sort order), C2 (no line list = all lines)
    and E5 to E9 (bad lists).
    Cases A to C use two test lines (32000, 32001), two test people and two test reasons, created inside
    one transaction that ends with ROLLBACK, so the expected values are exact and nothing is left behind.
    The log window is 2024-01-03 00:00 (Wednesday) to 2024-01-09 00:00 UTC. Periods of line 32000:
      S0 down    2024-01-01 10:00 - 11:00   ends before the window: left out
      S1 down    2024-01-02 23:00 - 01-03 01:00  starts before the window: shown whole (120 min);
                 1 issue: reason A, person One, fixed
      .. running 01:00 - 02:00              left out (running)
      S3 down    02:00 - 03:00              2 issues, both fixed, logged in the opposite order to their
                 insert order: issue a (One, reason A, logged 02:05) inserted first, issue b
                 (Two, reason B, logged 02:03) second, so the summary must follow logged_at, not issue_id
      .. running 03:00 - 04:00              left out (running)
      S5 down    04:00 - 05:00              no issue
      S6 down    06:00 - 07:00              ended, 2 issues: One / reason B fixed, Two still open (no reason)
                                            = line restarted before the fix was logged
      S7 down    Sat 2024-01-06 23:59:59 - Mon 01-08 00:00  weekend shutdown: left out
      .. running 2024-01-08 00:00 - 06:00   left out (running)
      S8 down    2024-01-08 06:00 - open    ongoing, 1 open issue (One, no reason)
    Periods of line 32001 (no issues):
      T1 down    2024-01-03 02:00 - 02:30   same start as S3: sorted after it (line_num 32001 > 32000)
      .. running 02:30 - 05:30              left out (running)
      T2 down    05:30 - 05:45
    Expected for line 32000 without filters: S1, S3, S5, S6, S8 (5 rows).
    Expected for both lines, in this order: S1, S3, T1, S5, T2, S6, S8 (7 rows).
    Error cases E1 to E9 need no data and run after the rollback.
    Each case prints PASS, FAIL or SKIP in the Messages tab. Expected: every line PASS.
    Rolled-back inserts still use up IDENTITY numbers (people, reasons, events, issues); harmless.
    The four dates come back as epoch milliseconds (BIGINT, changed 2026-11-11). Each call is captured
    in #raw (BIGINT, the procedure's exact shape; the capture fails if they are not numbers) and copied
    into #r with dbo.fn_epoch_ms_to_utc (020), so the checks compare dates as before.
    #raw has an extra IDENTITY column, row_no, at the end: INSERT ... EXEC fills the other columns and
    numbers the rows in the order the procedure sends them, so C1 can check the sort order.
    Disable the SQL Agent job before running this test and enable it again afterwards (it writes to
    downtime_events inside its open transaction; see Documentation\database.md, section 9).
    Run as an admin login in SSMS, after 017 and 020.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.sp_get_downtime_log', N'P') IS NULL
BEGIN
    PRINT 'FAIL: the procedure does not exist - run 017 first. Nothing was tested.';
    RETURN;
END

DECLARE @log_rows        INT           = (SELECT COUNT(*) FROM dbo.system_error_log);
DECLARE @start           DATETIME2(3)  = '2024-01-03 00:00:00';
DECLARE @end             DATETIME2(3)  = '2024-01-09 00:00:00';
DECLARE @role_id         SMALLINT      = (SELECT MIN(role_id) FROM dbo.roles);  -- any role; people needs one
DECLARE @p_one           INT;
DECLARE @p_two           INT;
DECLARE @reason_a        SMALLINT;
DECLARE @reason_b        SMALLINT;
DECLARE @lines_one       NVARCHAR(100) = N'[32000]';         -- JSON lists passed to the procedure
DECLARE @lines_both      NVARCHAR(100) = N'[32000, 32001]';  -- (EXEC takes variables, not expressions)
DECLARE @reasons_a       NVARCHAR(100);
DECLARE @reasons_b       NVARCHAR(100);
DECLARE @reasons_ab      NVARCHAR(100);
DECLARE @people_two      NVARCHAR(100);
DECLARE @before          DATETIME2(3);  -- "now" just before and just after each call,
DECLARE @after           DATETIME2(3);  -- to check the minutes counted up to now
DECLARE @detail          NVARCHAR(1000);
DECLARE @row_count       INT;
DECLARE @count_empty     INT;           -- C2: rows for [], NULL and an empty text
DECLARE @count_null      INT;
DECLARE @count_blank     INT;

-- A #temp table lives as long as the SSMS session, so a copy left by an earlier run is removed first
DROP TABLE IF EXISTS #r;
DROP TABLE IF EXISTS #raw;

-- The procedure's result set exactly as returned (dates = epoch ms), captured with INSERT ... EXEC.
-- row_no is skipped by INSERT ... EXEC (IDENTITY) and numbers the rows in arrival order
CREATE TABLE #raw
(
    event_id         BIGINT,
    line_id          SMALLINT,
    line_num         SMALLINT,
    downtime_start   BIGINT,
    downtime_end     BIGINT,
    duration_min     DECIMAL(10, 2),
    stop_status      VARCHAR(7),
    issue_count      INT,
    open_issue_count INT,
    issue_status     VARCHAR(8),
    response_started BIGINT,
    fixed_at         BIGINT,
    reasons          NVARCHAR(4000),
    responsible      NVARCHAR(4000),
    issue_open_min   DECIMAL(10, 2),
    row_no           INT IDENTITY(1, 1)
);

-- The same rows with the dates turned back into UTC DATETIME2; the checks read this table
CREATE TABLE #r
(
    row_no           INT,
    event_id         BIGINT,
    line_id          SMALLINT,
    line_num         SMALLINT,
    downtime_start   DATETIME2(3),
    downtime_end     DATETIME2(3),
    duration_min     DECIMAL(10, 2),
    stop_status      VARCHAR(7),
    issue_count      INT,
    open_issue_count INT,
    issue_status     VARCHAR(8),
    response_started DATETIME2(3),
    fixed_at         DATETIME2(3),
    reasons          NVARCHAR(4000),
    responsible      NVARCHAR(4000),
    issue_open_min   DECIMAL(10, 2)
);

BEGIN TRANSACTION;

INSERT INTO dbo.lines (line_id, line_num) VALUES (32000, 32000), (32001, 32001);

INSERT INTO dbo.people (login, password, first_name, last_name, role_id)
VALUES (N'test017_one', 'x', N'Test', N'One', @role_id);
SET @p_one = SCOPE_IDENTITY();

INSERT INTO dbo.people (login, password, first_name, last_name, role_id)
VALUES (N'test017_two', 'x', N'Test', N'Two', @role_id);
SET @p_two = SCOPE_IDENTITY();

INSERT INTO dbo.downtime_reasons (reason_name) VALUES (N'Test 017 reason A');
SET @reason_a = SCOPE_IDENTITY();

INSERT INTO dbo.downtime_reasons (reason_name) VALUES (N'Test 017 reason B');
SET @reason_b = SCOPE_IDENTITY();

-- The JSON lists built from the new ids, e.g. N'[57]' and N'[57, 58]'
SET @reasons_a  = CONCAT(N'[', @reason_a, N']');
SET @reasons_b  = CONCAT(N'[', @reason_b, N']');
SET @reasons_ab = CONCAT(N'[', @reason_a, N', ', @reason_b, N']');
SET @people_two = CONCAT(N'[', @p_two, N']');

INSERT INTO dbo.downtime_events (line_id, is_running, downtime_start, downtime_end, start_message_id)
VALUES (32000, 0, '2024-01-01 10:00:00', '2024-01-01 11:00:00', 1),  -- S0
       (32000, 0, '2024-01-02 23:00:00', '2024-01-03 01:00:00', 1),  -- S1
       (32000, 1, '2024-01-03 01:00:00', '2024-01-03 02:00:00', 1),
       (32000, 0, '2024-01-03 02:00:00', '2024-01-03 03:00:00', 1),  -- S3
       (32000, 1, '2024-01-03 03:00:00', '2024-01-03 04:00:00', 1),
       (32000, 0, '2024-01-03 04:00:00', '2024-01-03 05:00:00', 1),  -- S5
       (32000, 0, '2024-01-03 06:00:00', '2024-01-03 07:00:00', 1),  -- S6
       (32000, 0, '2024-01-06 23:59:59', '2024-01-08 00:00:00', 1),  -- S7 shutdown
       (32000, 1, '2024-01-08 00:00:00', '2024-01-08 06:00:00', 1),
       (32000, 0, '2024-01-08 06:00:00', NULL,                  1),  -- S8 ongoing
       (32001, 0, '2024-01-03 02:00:00', '2024-01-03 02:30:00', 1),  -- T1
       (32001, 1, '2024-01-03 02:30:00', '2024-01-03 05:30:00', 1),
       (32001, 0, '2024-01-03 05:30:00', '2024-01-03 05:45:00', 1);  -- T2

-- Issues, matched to their stop by downtime_start. S3's issue b is inserted separately, after the
-- others, so it surely gets a higher issue_id than issue a although it was logged earlier
INSERT INTO dbo.downtime_issues (event_id, person_id, logged_at, response_started, reason_id, fixed_at)
SELECT ev.event_id, v.person_id, v.logged_at, v.response_started, v.reason_id, v.fixed_at
FROM (VALUES
        (CAST('2024-01-02 23:00' AS DATETIME2(3)), @p_one, CAST('2024-01-02 23:03' AS DATETIME2(3)),
         CAST('2024-01-02 23:05' AS DATETIME2(3)), @reason_a, CAST('2024-01-03 00:55' AS DATETIME2(3))), -- S1
        ('2024-01-03 02:00', @p_one, '2024-01-03 02:05', '2024-01-03 02:08', @reason_a, '2024-01-03 02:58'), -- S3 a
        ('2024-01-03 06:00', @p_one, '2024-01-03 06:02', '2024-01-03 06:04', @reason_b, '2024-01-03 06:50'), -- S6 fixed
        ('2024-01-03 06:00', @p_two, '2024-01-03 06:10', NULL,               NULL,      NULL),               -- S6 open
        ('2024-01-08 06:00', @p_one, '2024-01-08 06:05', NULL,               NULL,      NULL)                -- S8 open
     ) AS v (downtime_start, person_id, logged_at, response_started, reason_id, fixed_at)
INNER JOIN dbo.downtime_events AS ev
    ON ev.line_id = 32000 AND ev.downtime_start = v.downtime_start;

INSERT INTO dbo.downtime_issues (event_id, person_id, logged_at, response_started, reason_id, fixed_at)
SELECT ev.event_id, @p_two, '2024-01-03 02:03', '2024-01-03 02:06', @reason_b, '2024-01-03 02:50'      -- S3 b
FROM dbo.downtime_events AS ev
WHERE ev.line_id = 32000 AND ev.downtime_start = '2024-01-03 02:00';

/* A. Line 32000, no filters: one row per stop, running periods, the shutdown and the stop outside
      the window left out; each stop's issues summarized in its row */
BEGIN TRY
    TRUNCATE TABLE #raw;  -- TRUNCATE (not DELETE) also restarts row_no at 1
    DELETE FROM #r;
    SET @before = SYSUTCDATETIME();
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = @lines_one;
    SET @after = SYSUTCDATETIME();
    INSERT INTO #r SELECT row_no, event_id, line_id, line_num,
                          dbo.fn_epoch_ms_to_utc(downtime_start), dbo.fn_epoch_ms_to_utc(downtime_end),
                          duration_min, stop_status, issue_count, open_issue_count, issue_status,
                          dbo.fn_epoch_ms_to_utc(response_started), dbo.fn_epoch_ms_to_utc(fixed_at),
                          reasons, responsible, issue_open_min FROM #raw;

    -- A1. Exactly the 5 expected stops
    SET @row_count = (SELECT COUNT(*) FROM #r);
    IF @row_count = 5
       AND (SELECT COUNT(*) FROM #r
            WHERE downtime_start IN ('2024-01-02 23:00', '2024-01-03 02:00', '2024-01-03 04:00',
                                     '2024-01-03 06:00', '2024-01-08 06:00')) = 5
        PRINT 'PASS A1. 5 stops; running periods, the weekend shutdown and the stop before the window left out';
    ELSE
        PRINT 'FAIL A1. Expected 5 rows (S1, S3, S5, S6, S8); got ' + CAST(@row_count AS VARCHAR(10));

    -- A2. S1 starts before the window and is shown whole
    IF EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-02 23:00'
                 AND downtime_end = '2024-01-03 01:00' AND duration_min = 120.00 AND stop_status = 'ended'
                 AND issue_count = 1 AND issue_status = 'fixed' AND reasons = N'Test 017 reason A'
                 AND responsible = N'Test One' AND fixed_at = '2024-01-03 00:55')
        PRINT 'PASS A2. S1 shown whole (120 min), one fixed issue';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('duration ', duration_min, ', ', stop_status, ', issues ', issue_count, ', ',
                                issue_status, ', ', reasons, ' / ', responsible)
        FROM #r WHERE downtime_start = '2024-01-02 23:00';
        PRINT 'FAIL A2. Expected 120.00, ended, 1 issue, fixed, reason A / Test One; got ' + ISNULL(@detail, 'no row');
    END

    -- A3. S3: two issues in ONE row, listed in logged order (b before a), first response, last fix
    IF EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-03 02:00'
                 AND issue_count = 2 AND open_issue_count = 0 AND issue_status = 'fixed'
                 AND reasons     = N'Test 017 reason B; Test 017 reason A'
                 AND responsible = N'Test Two; Test One'
                 AND response_started = '2024-01-03 02:06' AND fixed_at = '2024-01-03 02:58'
                 AND issue_open_min IS NULL)
        PRINT 'PASS A3. S3: 2 issues in one row, in logged order; first response 02:06, last fix 02:58';
    ELSE
    BEGIN
        SELECT @detail = CONCAT('issues ', issue_count, ', ', issue_status, ', [', reasons, '] [', responsible,
                                '], response ', CONVERT(VARCHAR(23), response_started, 121),
                                ', fixed ', CONVERT(VARCHAR(23), fixed_at, 121))
        FROM #r WHERE downtime_start = '2024-01-03 02:00';
        PRINT 'FAIL A3. Expected 2 issues, fixed, [reason B; reason A] [Test Two; Test One], 02:06, 02:58; got '
              + ISNULL(@detail, 'no row');
    END

    -- A4. S5: no issue, one row with empty issue columns
    IF EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-03 04:00'
                 AND issue_count = 0 AND open_issue_count = 0 AND issue_status = 'no issue'
                 AND reasons IS NULL AND responsible IS NULL AND response_started IS NULL
                 AND fixed_at IS NULL AND issue_open_min IS NULL AND duration_min = 60.00)
        PRINT 'PASS A4. S5: stop with no issue gives one row, issue_status ''no issue''';
    ELSE
        PRINT 'FAIL A4. S5 expected one row with issue_count 0, ''no issue'' and empty issue columns';

    -- A5. S6: line restarted, one issue fixed and one still open
    IF EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-03 06:00'
                 AND stop_status = 'ended' AND issue_count = 2 AND open_issue_count = 1
                 AND issue_status = 'open' AND fixed_at IS NULL
                 AND reasons     = N'Test 017 reason B; Troubleshooting'
                 AND responsible = N'Test One; Test Two'
                 AND response_started = '2024-01-03 06:04'
                 AND issue_open_min BETWEEN DATEDIFF_BIG(SECOND, '2024-01-03 06:10', @before) / 60.0 - 0.02
                                        AND DATEDIFF_BIG(SECOND, '2024-01-03 06:10', @after)  / 60.0 + 0.02)
        PRINT 'PASS A5. S6: ended stop with an open issue: status open, no fixed_at, ''Troubleshooting'', open minutes from 06:10';
    ELSE
    BEGIN
        SELECT @detail = CONCAT(stop_status, ', issues ', issue_count, '/', open_issue_count, ' open, ', issue_status,
                                ', fixed ', ISNULL(CONVERT(VARCHAR(23), fixed_at, 121), 'NULL'),
                                ', [', reasons, '] [', responsible, '], open min ', issue_open_min)
        FROM #r WHERE downtime_start = '2024-01-03 06:00';
        PRINT 'FAIL A5. Expected ended, 2/1 open, open, fixed NULL, [reason B; Troubleshooting] [Test One; Test Two]; got '
              + ISNULL(@detail, 'no row');
    END

    -- A6. S8: ongoing stop, duration counted up to now
    IF EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-08 06:00'
                 AND downtime_end IS NULL AND stop_status = 'ongoing' AND issue_status = 'open'
                 AND reasons = N'Troubleshooting' AND responsible = N'Test One'
                 AND duration_min BETWEEN DATEDIFF_BIG(SECOND, '2024-01-08 06:00', @before) / 60.0 - 0.02
                                      AND DATEDIFF_BIG(SECOND, '2024-01-08 06:00', @after)  / 60.0 + 0.02)
        PRINT 'PASS A6. S8: ongoing stop, duration counted up to now, open issue';
    ELSE
    BEGIN
        SELECT @detail = CONCAT(stop_status, ', duration ', duration_min, ', ', issue_status, ', [', reasons, ']')
        FROM #r WHERE downtime_start = '2024-01-08 06:00';
        PRINT 'FAIL A6. Expected ongoing, duration up to now, open, [Troubleshooting]; got ' + ISNULL(@detail, 'no row');
    END

    -- A7. The line columns (added 2026-11-17) are filled on every row
    IF @row_count > 0
       AND NOT EXISTS (SELECT 1 FROM #r WHERE line_id IS NULL OR line_id <> 32000
                                           OR line_num IS NULL OR line_num <> 32000)
        PRINT 'PASS A7. line_id and line_num are 32000 on every row';
    ELSE
        PRINT 'FAIL A7. Expected line_id = line_num = 32000 on every row';
END TRY
BEGIN CATCH
    PRINT 'FAIL A. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* B1. Reason list [A]: S1 and S3 (S3 still lists both of its issues); S5 (no issue) drops out */
-- XACT_STATE() = -1: an error in an earlier case doomed the transaction; it can only be rolled back
IF XACT_STATE() = -1
    PRINT 'SKIP B1. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = @lines_one, @reason_ids = @reasons_a;
    INSERT INTO #r SELECT row_no, event_id, line_id, line_num,
                          dbo.fn_epoch_ms_to_utc(downtime_start), dbo.fn_epoch_ms_to_utc(downtime_end),
                          duration_min, stop_status, issue_count, open_issue_count, issue_status,
                          dbo.fn_epoch_ms_to_utc(response_started), dbo.fn_epoch_ms_to_utc(fixed_at),
                          reasons, responsible, issue_open_min FROM #raw;
    SET @row_count = (SELECT COUNT(*) FROM #r);

    IF @row_count = 2
       AND EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-02 23:00')
       AND EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-03 02:00'
                     AND issue_count = 2 AND reasons = N'Test 017 reason B; Test 017 reason A')
        PRINT 'PASS B1. Reason filter: S1 and S3 only; S3 still shows both issues';
    ELSE
        PRINT 'FAIL B1. Expected 2 rows (S1, S3 with both issues); got ' + CAST(@row_count AS VARCHAR(10));
END TRY
BEGIN CATCH
    PRINT 'FAIL B1. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* B2. Responsible list [Two]: S3 (issue b) and S6 (open issue) */
IF XACT_STATE() = -1
    PRINT 'SKIP B2. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = @lines_one, @person_ids = @people_two;
    INSERT INTO #r SELECT row_no, event_id, line_id, line_num,
                          dbo.fn_epoch_ms_to_utc(downtime_start), dbo.fn_epoch_ms_to_utc(downtime_end),
                          duration_min, stop_status, issue_count, open_issue_count, issue_status,
                          dbo.fn_epoch_ms_to_utc(response_started), dbo.fn_epoch_ms_to_utc(fixed_at),
                          reasons, responsible, issue_open_min FROM #raw;
    SET @row_count = (SELECT COUNT(*) FROM #r);

    IF @row_count = 2
       AND EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-03 02:00')
       AND EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-03 06:00')
        PRINT 'PASS B2. Responsible filter: S3 and S6 only';
    ELSE
        PRINT 'FAIL B2. Expected 2 rows (S3, S6); got ' + CAST(@row_count AS VARCHAR(10));
END TRY
BEGIN CATCH
    PRINT 'FAIL B2. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* B3. Both lists (reason [B] and person [Two]) must match the SAME issue: only S3 (issue b).
       S6 has reason B (by One) and an issue by Two (no reason), but no single issue with both */
IF XACT_STATE() = -1
    PRINT 'SKIP B3. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = @lines_one, @reason_ids = @reasons_b,
                                                  @person_ids = @people_two;
    INSERT INTO #r SELECT row_no, event_id, line_id, line_num,
                          dbo.fn_epoch_ms_to_utc(downtime_start), dbo.fn_epoch_ms_to_utc(downtime_end),
                          duration_min, stop_status, issue_count, open_issue_count, issue_status,
                          dbo.fn_epoch_ms_to_utc(response_started), dbo.fn_epoch_ms_to_utc(fixed_at),
                          reasons, responsible, issue_open_min FROM #raw;
    SET @row_count = (SELECT COUNT(*) FROM #r);

    IF @row_count = 1
       AND EXISTS (SELECT 1 FROM #r WHERE downtime_start = '2024-01-03 02:00')
        PRINT 'PASS B3. Both filters match the same issue: S3 only (S6 left out)';
    ELSE
        PRINT 'FAIL B3. Expected 1 row (S3); got ' + CAST(@row_count AS VARCHAR(10));
END TRY
BEGIN CATCH
    PRINT 'FAIL B3. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* B4. Reason list [A, B]: S1, S3 and S6 (S6's fixed issue has reason B); S5 and S8 drop out
       (S8's only issue has no reason yet, and Troubleshooting never matches a reason list) */
IF XACT_STATE() = -1
    PRINT 'SKIP B4. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = @lines_one, @reason_ids = @reasons_ab;
    INSERT INTO #r SELECT row_no, event_id, line_id, line_num,
                          dbo.fn_epoch_ms_to_utc(downtime_start), dbo.fn_epoch_ms_to_utc(downtime_end),
                          duration_min, stop_status, issue_count, open_issue_count, issue_status,
                          dbo.fn_epoch_ms_to_utc(response_started), dbo.fn_epoch_ms_to_utc(fixed_at),
                          reasons, responsible, issue_open_min FROM #raw;
    SET @row_count = (SELECT COUNT(*) FROM #r);

    IF @row_count = 3
       AND (SELECT COUNT(*) FROM #r
            WHERE downtime_start IN ('2024-01-02 23:00', '2024-01-03 02:00', '2024-01-03 06:00')) = 3
        PRINT 'PASS B4. Two reasons in the list: S1, S3 and S6';
    ELSE
        PRINT 'FAIL B4. Expected 3 rows (S1, S3, S6); got ' + CAST(@row_count AS VARCHAR(10));
END TRY
BEGIN CATCH
    PRINT 'FAIL B4. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* C1. Two lines in one call: 7 rows in the order S1, S3, T1, S5, T2, S6, S8. S3 and T1 both start
       at 02:00, so the second sort key (line_num) puts line 32000 first */
IF XACT_STATE() = -1
    PRINT 'SKIP C1. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    DELETE FROM #r;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = @lines_both;
    INSERT INTO #r SELECT row_no, event_id, line_id, line_num,
                          dbo.fn_epoch_ms_to_utc(downtime_start), dbo.fn_epoch_ms_to_utc(downtime_end),
                          duration_min, stop_status, issue_count, open_issue_count, issue_status,
                          dbo.fn_epoch_ms_to_utc(response_started), dbo.fn_epoch_ms_to_utc(fixed_at),
                          reasons, responsible, issue_open_min FROM #raw;
    SET @row_count = (SELECT COUNT(*) FROM #r);

    -- Each expected row at its expected position (row_no = arrival order)
    IF @row_count = 7
       AND (SELECT COUNT(*) FROM #r AS r
            INNER JOIN (VALUES (1, 32000, CAST('2024-01-02 23:00' AS DATETIME2(3))),
                               (2, 32000, '2024-01-03 02:00'),
                               (3, 32001, '2024-01-03 02:00'),
                               (4, 32000, '2024-01-03 04:00'),
                               (5, 32001, '2024-01-03 05:30'),
                               (6, 32000, '2024-01-03 06:00'),
                               (7, 32000, '2024-01-08 06:00')) AS x (row_no, line_id, downtime_start)
                ON  x.row_no = r.row_no
                AND x.line_id = r.line_id
                AND x.downtime_start = r.downtime_start
            WHERE r.line_num = r.line_id) = 7
        PRINT 'PASS C1. Two lines in one call: 7 rows, line columns filled, sorted by start then line_num';
    ELSE
    BEGIN
        SELECT @detail = STRING_AGG(CONCAT(row_no, ':', line_id, ' ', CONVERT(VARCHAR(16), downtime_start, 121)), ', ')
                             WITHIN GROUP (ORDER BY row_no)
        FROM #r;
        PRINT 'FAIL C1. Expected S1, S3, T1, S5, T2, S6, S8; got ' + ISNULL(@detail, 'no rows');
    END
END TRY
BEGIN CATCH
    PRINT 'FAIL C1. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* C2. No line list = all lines: [], NULL (parameter left out) and an empty text give the same rows,
       including the 5 stops of line 32000 and the 2 of line 32001 (the real lines' stops of that
       week come back too; their number is not checked) */
IF XACT_STATE() = -1
    PRINT 'SKIP C2. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = N'[]';
    SET @count_empty = (SELECT COUNT(*) FROM #raw);
    SET @row_count   = (SELECT COUNT(*) FROM #raw WHERE line_id = 32000) * 10
                     + (SELECT COUNT(*) FROM #raw WHERE line_id = 32001);  -- 52 = 5 and 2

    TRUNCATE TABLE #raw;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end;
    SET @count_null = (SELECT COUNT(*) FROM #raw);

    TRUNCATE TABLE #raw;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end,
                                                  @line_ids = N'';
    SET @count_blank = (SELECT COUNT(*) FROM #raw);

    IF @row_count = 52 AND @count_null = @count_empty AND @count_blank = @count_empty
        PRINT 'PASS C2. No line list = all lines: [], NULL and empty text each gave '
              + CAST(@count_empty AS VARCHAR(10)) + ' rows, including both test lines';
    ELSE
        PRINT 'FAIL C2. Expected the same count for [], NULL and empty text, with 5 + 2 test stops; got '
              + CONCAT(@count_empty, ' / ', @count_null, ' / ', @count_blank, ', test lines code ', @row_count);
END TRY
BEGIN CATCH
    PRINT 'FAIL C2. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* E1. Period start not before its end: 50030 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @end, @period_end = @start, @line_ids = N'[1]';
    PRINT 'FAIL E1. A period ending before it starts was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50030 PRINT 'PASS E1. Bad period rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E1. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E2. A line that does not exist: 50031 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @line_ids = N'[31999]';
    PRINT 'FAIL E2. A missing line was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50031 PRINT 'PASS E2. Missing line rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E2. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E3. A reason that does not exist: 50032 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @line_ids = N'[1]',
                                 @reason_ids = N'[-1]';
    PRINT 'FAIL E3. A missing reason was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50032 PRINT 'PASS E3. Missing reason rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E3. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E4. A person who does not exist: 50033 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @line_ids = N'[1]',
                                 @person_ids = N'[-1]';
    PRINT 'FAIL E4. A missing person was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50033 PRINT 'PASS E4. Missing person rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E4. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E5. One missing line among good ones: 50031 (the whole call is rejected, not just that id) */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @line_ids = N'[1, 31999]';
    PRINT 'FAIL E5. A list with a missing line was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50031 PRINT 'PASS E5. List with one missing line rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E5. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E6. Not JSON at all: 50034 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @line_ids = N'abc';
    PRINT 'FAIL E6. Text that is not JSON was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50034 PRINT 'PASS E6. Text that is not JSON rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E6. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E7. Valid JSON but an object, not an array: 50034 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @reason_ids = N'{"a": 1}';
    PRINT 'FAIL E7. A JSON object was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50034 PRINT 'PASS E7. JSON object rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E7. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E8. An array with a text item: 50034 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @person_ids = N'[1, "x"]';
    PRINT 'FAIL E8. A text item in the list was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50034 PRINT 'PASS E8. Text item rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E8. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E9. An array with a number that is not whole: 50034 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log @period_start = @start, @period_end = @end, @line_ids = N'[1.5]';
    PRINT 'FAIL E9. A number that is not whole was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50034 PRINT 'PASS E9. Number that is not whole rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E9. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* G. Nothing left behind, nothing logged */
IF NOT EXISTS (SELECT 1 FROM dbo.lines WHERE line_id IN (32000, 32001))
   AND NOT EXISTS (SELECT 1 FROM dbo.people WHERE login LIKE N'test017[_]%')
   AND NOT EXISTS (SELECT 1 FROM dbo.downtime_reasons WHERE reason_name LIKE N'Test 017 %')
   AND (SELECT COUNT(*) FROM dbo.system_error_log) = @log_rows
    PRINT 'PASS G. Test lines, people and reasons removed; no rows added to system_error_log';
ELSE
    PRINT 'FAIL G. Test rows were left behind or rows were added to system_error_log';

DROP TABLE IF EXISTS #r;  -- clean up, so the next run in this session starts fresh
DROP TABLE IF EXISTS #raw;
GO
