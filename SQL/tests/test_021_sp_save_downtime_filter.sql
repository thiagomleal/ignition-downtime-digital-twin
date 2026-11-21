/*
    test_021_sp_save_downtime_filter.sql
    Tests dbo.sp_save_downtime_filter (021). Each case runs in its own transaction that ends with
    ROLLBACK, so no test filter is left behind.
    (A rejected call rolls back the caller's transaction too, inside 021's CATCH, so the cases cannot
    share one transaction; same reason as test 015.)
    Rolled-back inserts still use up IDENTITY numbers in downtime_filters and downtime_filter_exclusions;
    this is harmless.
    The test uses the first active person and the first two lines found in the database, and names that
    start with 'TEST 021', which no real filter should use.
    Each case prints PASS, FAIL or SKIP in the Messages tab. Expected: every line PASS.
    Only case 3g shows a result grid (filter_id of its first save) in the Results tab: cases 1 and 2
    capture 021's result with INSERT ... EXEC, so it is not shown.
    Does not touch the SQL Agent job.
    Run as an admin login in SSMS, after 021.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF OBJECT_ID(N'dbo.sp_save_downtime_filter', N'P') IS NULL
BEGIN
    PRINT 'FAIL: the procedure does not exist - run 021 first. Nothing was tested.';
    RETURN;
END

-- State before the tests, compared in case 4
DECLARE @filter_rows    INT = (SELECT COUNT(*) FROM dbo.downtime_filters);
DECLARE @exclusion_rows INT = (SELECT COUNT(*) FROM dbo.downtime_filter_exclusions);
DECLARE @log_rows       INT = (SELECT COUNT(*) FROM dbo.system_error_log);

-- Real ids, so nothing is hard-coded
DECLARE @person_id INT      = (SELECT TOP (1) person_id FROM dbo.people WHERE active_flag = 1 ORDER BY person_id);
DECLARE @line_a    SMALLINT = (SELECT TOP (1) line_id FROM dbo.lines ORDER BY line_id);
DECLARE @line_b    SMALLINT = (SELECT TOP (1) line_id FROM dbo.lines WHERE line_id > @line_a ORDER BY line_id);

DECLARE @start     DATETIME2(3) = '2024-01-03 00:00:00';
DECLARE @end       DATETIME2(3) = '2024-01-04 00:00:00';
DECLARE @json      NVARCHAR(MAX);
DECLARE @returned  INT;           -- filter_id returned by 021
DECLARE @saved_id  INT;           -- filter_id found in the table by name
DECLARE @detail    NVARCHAR(1000);

-- A #temp table lives as long as the SSMS session, so a copy left by an earlier run is removed first
DROP TABLE IF EXISTS #returned;
CREATE TABLE #returned (filter_id INT);  -- 021's result row, captured with INSERT ... EXEC

IF @person_id IS NULL OR @line_b IS NULL
    PRINT 'No active person or fewer than two lines: cases 1, 2, 3e, 3f and 3g will SKIP.';
ELSE
    PRINT CONCAT('Test data: person ', @person_id, ', lines ', @line_a, ' and ', @line_b);

/* 1. Valid save with 3 exclusions: two TOUCHING ones on line A (06:00-08:00 and 08:00-09:00) and one
      on line B. The name has spaces at both ends, which must be removed */
IF @line_b IS NULL OR @person_id IS NULL
    PRINT 'SKIP 1. Valid save with 3 exclusions';
ELSE
BEGIN
    SET @json = CONCAT(N'[{"line_id":', @line_a, N',"exclusion_start":"2024-01-03 06:00:00.000","exclusion_end":"2024-01-03 08:00:00.000"},',
                       N'{"line_id":', @line_a, N',"exclusion_start":"2024-01-03 08:00:00.000","exclusion_end":"2024-01-03 09:00:00.000"},',
                       N'{"line_id":', @line_b, N',"exclusion_start":"2024-01-03 10:00:00.000","exclusion_end":"2024-01-03 12:00:00.000"}]');
    BEGIN TRANSACTION;
    BEGIN TRY
        DELETE FROM #returned;
        INSERT INTO #returned
        EXEC dbo.sp_save_downtime_filter @filter_name = N'  TEST 021 three  ', @created_by = @person_id,
             @period_start = @start, @period_end = @end, @exclusions_json = @json;

        SET @returned = (SELECT filter_id FROM #returned);
        SET @saved_id = (SELECT filter_id FROM dbo.downtime_filters
                         WHERE filter_name = N'TEST 021 three'  -- trimmed
                           AND created_by = @person_id AND period_start = @start AND period_end = @end
                           AND active_flag = 1);

        IF @returned IS NOT NULL AND @returned = @saved_id
           AND (SELECT COUNT(*) FROM dbo.downtime_filter_exclusions WHERE filter_id = @saved_id) = 3
           AND (SELECT COUNT(*) FROM dbo.downtime_filter_exclusions
                WHERE filter_id = @saved_id AND line_id = @line_a) = 2
           AND EXISTS (SELECT 1 FROM dbo.downtime_filter_exclusions
                       WHERE filter_id = @saved_id AND line_id = @line_b
                         AND exclusion_start = '2024-01-03 10:00:00' AND exclusion_end = '2024-01-03 12:00:00')
            PRINT CONCAT('PASS 1. Filter ', @saved_id, ' saved with the trimmed name, its period and 3 exclusions (touching ranges accepted)');
        ELSE
        BEGIN
            SET @detail = CONCAT('returned id ', ISNULL(CAST(@returned AS VARCHAR(10)), 'none'),
                                 ', id found by name ', ISNULL(CAST(@saved_id AS VARCHAR(10)), 'none'),
                                 ', exclusion rows ', (SELECT COUNT(*) FROM dbo.downtime_filter_exclusions WHERE filter_id = @saved_id));
            PRINT 'FAIL 1. Expected the same id twice and 3 exclusion rows; got ' + @detail;
        END
    END TRY
    BEGIN CATCH
        PRINT 'FAIL 1. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 2. Valid save with no exclusions ('' = the period only): 1 filter row, 0 exclusion rows */
IF @person_id IS NULL
    PRINT 'SKIP 2. Valid save with no exclusions';
ELSE
BEGIN
    BEGIN TRANSACTION;
    BEGIN TRY
        DELETE FROM #returned;
        INSERT INTO #returned
        EXEC dbo.sp_save_downtime_filter @filter_name = N'TEST 021 empty', @created_by = @person_id,
             @period_start = @start, @period_end = @end, @exclusions_json = N'';

        SET @returned = (SELECT filter_id FROM #returned);

        IF EXISTS (SELECT 1 FROM dbo.downtime_filters WHERE filter_id = @returned AND filter_name = N'TEST 021 empty')
           AND NOT EXISTS (SELECT 1 FROM dbo.downtime_filter_exclusions WHERE filter_id = @returned)
            PRINT CONCAT('PASS 2. Filter ', @returned, ' saved with no exclusions');
        ELSE
            PRINT 'FAIL 2. Expected 1 filter row and 0 exclusion rows; returned id '
                  + ISNULL(CAST(@returned AS VARCHAR(10)), 'none');
    END TRY
    BEGIN CATCH
        PRINT 'FAIL 2. Error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 3a. A name of spaces only: error 50040 */
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.sp_save_downtime_filter @filter_name = N'   ', @created_by = @person_id,
         @period_start = @start, @period_end = @end;
    PRINT 'FAIL 3a. An empty name was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50040 PRINT 'PASS 3a. Empty name rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL 3a. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 3b. A period ending before it starts: error 50041 */
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.sp_save_downtime_filter @filter_name = N'TEST 021 bad period', @created_by = @person_id,
         @period_start = @end, @period_end = @start;
    PRINT 'FAIL 3b. A reversed period was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50041 PRINT 'PASS 3b. Reversed period rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL 3b. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 3c. A person who does not exist (-1; person ids start at 1): error 50042 */
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.sp_save_downtime_filter @filter_name = N'TEST 021 bad person', @created_by = -1,
         @period_start = @start, @period_end = @end;
    PRINT 'FAIL 3c. A missing person was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50042 PRINT 'PASS 3c. Missing person rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL 3c. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 3d. Text that is not JSON: error 50043 */
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.sp_save_downtime_filter @filter_name = N'TEST 021 bad json', @created_by = @person_id,
         @period_start = @start, @period_end = @end, @exclusions_json = N'not json';
    PRINT 'FAIL 3d. Invalid JSON was accepted';
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() = 50043 PRINT 'PASS 3d. Invalid JSON rejected: ' + ERROR_MESSAGE();
    ELSE PRINT 'FAIL 3d. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

/* 3e. An exclusion with a date that is not a date: error 50044 */
IF @line_b IS NULL OR @person_id IS NULL
    PRINT 'SKIP 3e. Bad exclusion value';
ELSE
BEGIN
    SET @json = CONCAT(N'[{"line_id":', @line_a, N',"exclusion_start":"2024-13-45 06:00:00.000","exclusion_end":"2024-01-03 08:00:00.000"}]');
    BEGIN TRANSACTION;
    BEGIN TRY
        EXEC dbo.sp_save_downtime_filter @filter_name = N'TEST 021 bad exclusion', @created_by = @person_id,
             @period_start = @start, @period_end = @end, @exclusions_json = @json;
        PRINT 'FAIL 3e. An exclusion with a bad date was accepted';
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 50044 PRINT 'PASS 3e. Bad exclusion value rejected: ' + ERROR_MESSAGE();
        ELSE PRINT 'FAIL 3e. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 3f. Two OVERLAPPING exclusions on line A (06:00-08:00 and 07:30-09:00): error 50045 */
IF @line_b IS NULL OR @person_id IS NULL
    PRINT 'SKIP 3f. Overlapping exclusions';
ELSE
BEGIN
    SET @json = CONCAT(N'[{"line_id":', @line_a, N',"exclusion_start":"2024-01-03 06:00:00.000","exclusion_end":"2024-01-03 08:00:00.000"},',
                       N'{"line_id":', @line_a, N',"exclusion_start":"2024-01-03 07:30:00.000","exclusion_end":"2024-01-03 09:00:00.000"}]');
    BEGIN TRANSACTION;
    BEGIN TRY
        EXEC dbo.sp_save_downtime_filter @filter_name = N'TEST 021 overlap', @created_by = @person_id,
             @period_start = @start, @period_end = @end, @exclusions_json = @json;
        PRINT 'FAIL 3f. Overlapping exclusions were accepted';
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 50045 PRINT 'PASS 3f. Overlapping exclusions rejected: ' + ERROR_MESSAGE();
        ELSE PRINT 'FAIL 3f. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 3g. The same name saved twice: the first save works, the second is rejected with 50046.
       The second name differs only in letter case; the database collation treats it as the same name */
IF @person_id IS NULL
    PRINT 'SKIP 3g. Name already used';
ELSE
BEGIN
    BEGIN TRANSACTION;
    BEGIN TRY
        EXEC dbo.sp_save_downtime_filter @filter_name = N'TEST 021 twice', @created_by = @person_id,
             @period_start = @start, @period_end = @end;
        EXEC dbo.sp_save_downtime_filter @filter_name = N'test 021 TWICE', @created_by = @person_id,
             @period_start = @start, @period_end = @end;
        PRINT 'FAIL 3g. A name already in use was accepted';
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 50046 PRINT 'PASS 3g. Name already used rejected: ' + ERROR_MESSAGE();
        ELSE PRINT 'FAIL 3g. Unexpected error ' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
    END CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
END

/* 4. Nothing left behind: row counts as before, nothing logged (rule rejections are not logged) */
IF (SELECT COUNT(*) FROM dbo.downtime_filters) = @filter_rows
   AND (SELECT COUNT(*) FROM dbo.downtime_filter_exclusions) = @exclusion_rows
   AND NOT EXISTS (SELECT 1 FROM dbo.downtime_filters WHERE filter_name LIKE N'TEST 021%')
   AND (SELECT COUNT(*) FROM dbo.system_error_log) = @log_rows
    PRINT 'PASS 4. No test filters left behind and no rows added to system_error_log';
ELSE
    PRINT 'FAIL 4. Test rows were left behind or rows were added to system_error_log';

DROP TABLE IF EXISTS #returned;  -- clean up, so the next run in this session starts fresh
GO
