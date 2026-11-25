/*
    test_022_sp_get_downtime_log_options.sql
    Tests dbo.sp_get_downtime_log_options (022). Written 2026-11-18 (approved).
    Cases A to C use two test lines (32000, 32001), three test people and three test reasons, created
    inside one transaction that ends with ROLLBACK, so the expected values are exact and nothing is
    left behind. Reason B and person Two are created INACTIVE (they must still be listed).
    The window is 2024-01-03 00:00 (Wednesday) to 2024-01-09 00:00 UTC.
    Line 32000:
      S0 down    2024-01-01 10:00 - 11:00   before the window       issue Three / C        -> ignored
      S1 down    2024-01-03 02:00 - 03:00                           issues One / A, Two / B
      .. running 03:00 - 04:00              running period          issue One / C (artificial,
                                                                    proves running periods are ignored)
      S2 down    04:00 - 05:00                                      issue One / no reason (open)
      S7 down    Sat 2024-01-06 23:59:59 - Mon 01-08 00:00  shutdown issue Three / C       -> ignored
    Line 32001:
      T1 down    2024-01-03 02:00 - 02:30                           issue Two / A
    Expected for [32000]:        person One 2, person Two 1, reason A 1, reason B 1 (4 rows, in that order)
    Expected for both lines:     person One 2, person Two 2, reason A 2, reason B 1
    Never expected: reason C, person Three, a row for the issue with no reason.
    Each call is captured in #raw; row_no (IDENTITY, last column) numbers the rows in arrival order.
    The checks compare a "signature" text of the test rows, e.g.
    'person:Test022 One:2|person:Test022 Two:1|reason:Test 022 reason A:1|reason:Test 022 reason B:1',
    built in arrival order, so it checks the items, their counts and the sort order at once.
    Error cases E1 to E5 need no data and run after the rollback.
    Each case prints PASS, FAIL or SKIP in the Messages tab. Expected: every line PASS (12 checks).
    Rolled-back inserts still use up IDENTITY numbers; harmless.
    Disable the SQL Agent job before running this test and enable it again afterwards (it writes to
    downtime_events inside its open transaction; see Documentation\database.md, section 9).
    Run as an admin login in SSMS, after 022.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.sp_get_downtime_log_options', N'P') IS NULL
BEGIN
    PRINT 'FAIL: the procedure does not exist - run 022 first. Nothing was tested.';
    RETURN;
END

DECLARE @log_rows   INT           = (SELECT COUNT(*) FROM dbo.system_error_log);
DECLARE @start      DATETIME2(3)  = '2024-01-03 00:00:00';
DECLARE @end        DATETIME2(3)  = '2024-01-09 00:00:00';
DECLARE @role_id    SMALLINT      = (SELECT MIN(role_id) FROM dbo.roles);  -- any role; people needs one
DECLARE @p_one      INT;
DECLARE @p_two      INT;
DECLARE @p_three    INT;
DECLARE @reason_a   SMALLINT;
DECLARE @reason_b   SMALLINT;
DECLARE @reason_c   SMALLINT;
DECLARE @lines_one  NVARCHAR(100) = N'[32000]';
DECLARE @lines_both NVARCHAR(100) = N'[32000, 32001]';
DECLARE @sig        NVARCHAR(1000);  -- signature of the test rows of one call
DECLARE @sig_null   NVARCHAR(1000);  -- C: the three "all lines" calls
DECLARE @sig_empty  NVARCHAR(1000);
DECLARE @sig_blank  NVARCHAR(1000);
DECLARE @row_count  INT;
DECLARE @expected_one  NVARCHAR(1000) =
    N'person:Test022 One:2|person:Test022 Two:1|reason:Test 022 reason A:1|reason:Test 022 reason B:1';
DECLARE @expected_both NVARCHAR(1000) =
    N'person:Test022 One:2|person:Test022 Two:2|reason:Test 022 reason A:2|reason:Test 022 reason B:1';

-- A #temp table lives as long as the SSMS session, so a copy left by an earlier run is removed first
DROP TABLE IF EXISTS #raw;

-- The procedure's result set exactly as returned; row_no is skipped by INSERT ... EXEC (IDENTITY)
CREATE TABLE #raw
(
    list_name   VARCHAR(6),
    id          INT,
    label       NVARCHAR(101),
    issue_count INT,
    row_no      INT IDENTITY(1, 1)
);

BEGIN TRANSACTION;

INSERT INTO dbo.lines (line_id, line_num) VALUES (32000, 32000), (32001, 32001);

INSERT INTO dbo.people (login, password, first_name, last_name, role_id)
VALUES (N'test022_one', 'x', N'Test022', N'One', @role_id);
SET @p_one = SCOPE_IDENTITY();

INSERT INTO dbo.people (login, password, first_name, last_name, role_id, active_flag)
VALUES (N'test022_two', 'x', N'Test022', N'Two', @role_id, 0);                     -- inactive
SET @p_two = SCOPE_IDENTITY();

INSERT INTO dbo.people (login, password, first_name, last_name, role_id)
VALUES (N'test022_three', 'x', N'Test022', N'Three', @role_id);
SET @p_three = SCOPE_IDENTITY();

INSERT INTO dbo.downtime_reasons (reason_name) VALUES (N'Test 022 reason A');
SET @reason_a = SCOPE_IDENTITY();

INSERT INTO dbo.downtime_reasons (reason_name, active_flag) VALUES (N'Test 022 reason B', 0);  -- inactive
SET @reason_b = SCOPE_IDENTITY();

INSERT INTO dbo.downtime_reasons (reason_name) VALUES (N'Test 022 reason C');
SET @reason_c = SCOPE_IDENTITY();

INSERT INTO dbo.downtime_events (line_id, is_running, downtime_start, downtime_end, start_message_id)
VALUES (32000, 0, '2024-01-01 10:00:00', '2024-01-01 11:00:00', 1),  -- S0 before the window
       (32000, 0, '2024-01-03 02:00:00', '2024-01-03 03:00:00', 1),  -- S1
       (32000, 1, '2024-01-03 03:00:00', '2024-01-03 04:00:00', 1),  -- running
       (32000, 0, '2024-01-03 04:00:00', '2024-01-03 05:00:00', 1),  -- S2
       (32000, 0, '2024-01-06 23:59:59', '2024-01-08 00:00:00', 1),  -- S7 shutdown
       (32001, 0, '2024-01-03 02:00:00', '2024-01-03 02:30:00', 1);  -- T1

-- Issues, matched to their period by line and start. A fixed issue needs response_started and
-- reason_id (CHECK of 008)
INSERT INTO dbo.downtime_issues (event_id, person_id, logged_at, response_started, reason_id, fixed_at)
SELECT ev.event_id, v.person_id, v.logged_at, v.response_started, v.reason_id, v.fixed_at
FROM (VALUES
        (32000, CAST('2024-01-01 10:00' AS DATETIME2(3)), @p_three, CAST('2024-01-01 10:02' AS DATETIME2(3)),
                CAST('2024-01-01 10:03' AS DATETIME2(3)), @reason_c, CAST('2024-01-01 10:50' AS DATETIME2(3))), -- S0
        (32000, '2024-01-03 02:00', @p_one,   '2024-01-03 02:02', '2024-01-03 02:03', @reason_a, '2024-01-03 02:50'), -- S1
        (32000, '2024-01-03 02:00', @p_two,   '2024-01-03 02:04', '2024-01-03 02:05', @reason_b, '2024-01-03 02:55'), -- S1
        (32000, '2024-01-03 03:00', @p_one,   '2024-01-03 03:05', NULL,               @reason_c, NULL),               -- running
        (32000, '2024-01-03 04:00', @p_one,   '2024-01-03 04:05', NULL,               NULL,      NULL),               -- S2
        (32000, '2024-01-06 23:59:59', @p_three, '2024-01-07 00:05', NULL,            @reason_c, NULL),               -- S7
        (32001, '2024-01-03 02:00', @p_two,   '2024-01-03 02:05', '2024-01-03 02:06', @reason_a, '2024-01-03 02:25')  -- T1
     ) AS v (line_id, downtime_start, person_id, logged_at, response_started, reason_id, fixed_at)
INNER JOIN dbo.downtime_events AS ev
    ON ev.line_id = v.line_id AND ev.downtime_start = v.downtime_start;

/* A. Line 32000 only */
BEGIN TRY
    TRUNCATE TABLE #raw;  -- TRUNCATE (not DELETE) also restarts row_no at 1
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end,
                                                          @line_ids = @lines_one;
    SET @row_count = (SELECT COUNT(*) FROM #raw);
    SELECT @sig = STRING_AGG(CONCAT(list_name, ':', label, ':', issue_count), '|')
                      WITHIN GROUP (ORDER BY row_no)
    FROM #raw;

    -- A1. Exactly the 4 expected items, counts and order (only test data exists on line 32000)
    IF @row_count = 4 AND @sig = @expected_one
        PRINT 'PASS A1. Line 32000: One 2, Two 1, reason A 1, reason B 1, sorted by list then label';
    ELSE
        PRINT 'FAIL A1. Expected ' + @expected_one + '; got ' + ISNULL(@sig, 'no rows');

    -- A2. Nothing from the stop before the window, the running period or the shutdown
    IF NOT EXISTS (SELECT 1 FROM #raw
                   WHERE (list_name = 'reason' AND id = @reason_c)
                      OR (list_name = 'person' AND id = @p_three))
        PRINT 'PASS A2. Reason C and person Three left out (stop before the window, running period, shutdown)';
    ELSE
        PRINT 'FAIL A2. Reason C or person Three was listed';

    -- A3. The issue with no reason adds no reason row (no NULL id or label), but counts for its person
    IF NOT EXISTS (SELECT 1 FROM #raw WHERE id IS NULL OR label IS NULL)
       AND EXISTS (SELECT 1 FROM #raw WHERE list_name = 'person' AND id = @p_one AND issue_count = 2)
        PRINT 'PASS A3. No Troubleshooting row; its person (One) still counted';
    ELSE
        PRINT 'FAIL A3. Expected no NULL row and person One with 2 issues';

    -- A4. Inactive reason B and inactive person Two are listed (history)
    IF EXISTS (SELECT 1 FROM #raw WHERE list_name = 'reason' AND id = @reason_b)
       AND EXISTS (SELECT 1 FROM #raw WHERE list_name = 'person' AND id = @p_two)
        PRINT 'PASS A4. Inactive reason B and inactive person Two listed';
    ELSE
        PRINT 'FAIL A4. Inactive reason B or person Two missing';
END TRY
BEGIN CATCH
    PRINT 'FAIL A. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* B. Both test lines: line 32001's issue adds to reason A and person Two */
-- XACT_STATE() = -1: an error in an earlier case doomed the transaction; it can only be rolled back
IF XACT_STATE() = -1
    PRINT 'SKIP B. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end,
                                                          @line_ids = @lines_both;
    SET @row_count = (SELECT COUNT(*) FROM #raw);
    SELECT @sig = STRING_AGG(CONCAT(list_name, ':', label, ':', issue_count), '|')
                      WITHIN GROUP (ORDER BY row_no)
    FROM #raw;

    IF @row_count = 4 AND @sig = @expected_both
        PRINT 'PASS B. Both lines: One 2, Two 2, reason A 2, reason B 1';
    ELSE
        PRINT 'FAIL B. Expected ' + @expected_both + '; got ' + ISNULL(@sig, 'no rows');
END TRY
BEGIN CATCH
    PRINT 'FAIL B. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

/* C. No line list = all lines: NULL (left out), [] and an empty text give the same test rows as B.
      Real lines' items of that week come back too; only the test rows are compared */
IF XACT_STATE() = -1
    PRINT 'SKIP C. The transaction was doomed by an earlier error; fix that first';
ELSE
BEGIN
BEGIN TRY
    TRUNCATE TABLE #raw;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end;
    SELECT @sig_null = STRING_AGG(CONCAT(list_name, ':', label, ':', issue_count), '|')
                           WITHIN GROUP (ORDER BY row_no)
    FROM #raw
    WHERE (list_name = 'reason' AND id IN (@reason_a, @reason_b, @reason_c))
       OR (list_name = 'person' AND id IN (@p_one, @p_two, @p_three));

    TRUNCATE TABLE #raw;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end,
                                                          @line_ids = N'[]';
    SELECT @sig_empty = STRING_AGG(CONCAT(list_name, ':', label, ':', issue_count), '|')
                            WITHIN GROUP (ORDER BY row_no)
    FROM #raw
    WHERE (list_name = 'reason' AND id IN (@reason_a, @reason_b, @reason_c))
       OR (list_name = 'person' AND id IN (@p_one, @p_two, @p_three));

    TRUNCATE TABLE #raw;
    INSERT INTO #raw EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end,
                                                          @line_ids = N'';
    SELECT @sig_blank = STRING_AGG(CONCAT(list_name, ':', label, ':', issue_count), '|')
                            WITHIN GROUP (ORDER BY row_no)
    FROM #raw
    WHERE (list_name = 'reason' AND id IN (@reason_a, @reason_b, @reason_c))
       OR (list_name = 'person' AND id IN (@p_one, @p_two, @p_three));

    IF @sig_null = @expected_both AND @sig_empty = @expected_both AND @sig_blank = @expected_both
        PRINT 'PASS C. No line list = all lines: NULL, [] and empty text give the both-lines test rows';
    ELSE
        PRINT 'FAIL C. Expected ' + @expected_both + ' three times; got NULL: ' + ISNULL(@sig_null, 'no rows')
              + ' / []: ' + ISNULL(@sig_empty, 'no rows') + ' / empty: ' + ISNULL(@sig_blank, 'no rows');
END TRY
BEGIN CATCH
    PRINT 'FAIL C. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
END

IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* E1. Period start not before its end: 50050 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log_options @period_start = @end, @period_end = @start;
    PRINT 'FAIL E1. A period ending before it starts was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50050 PRINT 'PASS E1. Bad period rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E1. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E2. One missing line among good ones: 50051 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end, @line_ids = N'[1, 31999]';
    PRINT 'FAIL E2. A list with a missing line was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50051 PRINT 'PASS E2. Missing line rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E2. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E3. Not JSON at all: 50052 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end, @line_ids = N'abc';
    PRINT 'FAIL E3. Text that is not JSON was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50052 PRINT 'PASS E3. Text that is not JSON rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E3. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E4. Valid JSON but an object, not an array: 50052 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end, @line_ids = N'{"a": 1}';
    PRINT 'FAIL E4. A JSON object was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50052 PRINT 'PASS E4. JSON object rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E4. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* E5. A number that is not whole: 50052 */
BEGIN TRY
    EXEC dbo.sp_get_downtime_log_options @period_start = @start, @period_end = @end, @line_ids = N'[1.5]';
    PRINT 'FAIL E5. A number that is not whole was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50052 PRINT 'PASS E5. Number that is not whole rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL E5. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH

/* G. Nothing left behind, nothing logged */
IF NOT EXISTS (SELECT 1 FROM dbo.lines WHERE line_id IN (32000, 32001))
   AND NOT EXISTS (SELECT 1 FROM dbo.people WHERE login LIKE N'test022[_]%')
   AND NOT EXISTS (SELECT 1 FROM dbo.downtime_reasons WHERE reason_name LIKE N'Test 022 %')
   AND (SELECT COUNT(*) FROM dbo.system_error_log) = @log_rows
    PRINT 'PASS G. Test lines, people and reasons removed; no rows added to system_error_log';
ELSE
    PRINT 'FAIL G. Test rows were left behind or rows were added to system_error_log';

DROP TABLE IF EXISTS #raw;  -- clean up, so the next run in this session starts fresh
GO
