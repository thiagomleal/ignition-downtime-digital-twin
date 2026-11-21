/*
    021_sp_save_downtime_filter.sql
    Creates dbo.sp_save_downtime_filter: saves a named filter (the report period + its exclusions)
    from the report's EXPORT popup. One row in dbo.downtime_filters and one row per exclusion in
    dbo.downtime_filter_exclusions, written together in one transaction: all of it or nothing.
    Parameters (all dates UTC):
      @filter_name      the name the user typed; spaces at both ends are removed before saving
      @created_by       person_id of the Supervisor saving it (from auth.require_role in Ignition)
      @period_start, @period_end  the report period; start must be before end and not before 2024-01-01
      @exclusions_json  NULL, '' (no exclusions: the filter is the period only) or the SAME JSON the
                        RUN button sends to 016, built by report.exclusions_json (UTC text dates):
                        [{"line_id":3,"exclusion_start":"2026-11-04 06:00:00.000","exclusion_end":"2026-11-04 08:00:00.000"}]
    Rules:
    - Export always creates a new filter, never overwrites (009).
    - No two ACTIVE filters may share a name (009's UQ_downtime_filters_active_name). The name is
      checked inside the transaction with UPDLOCK, HOLDLOCK, so two saves of the same name at the
      same moment cannot both pass; the unique index stays as the last guard.
    - Exclusions of the same line must not overlap (no time subtracted twice, 2026-10-28).
      Touching ranges (one ends 22:45, the next starts 22:45) are allowed, as on the screen.
    - Only Supervisors may save; Ignition checks the role (auth.require_role). This procedure only
      checks that @created_by is an active person.
    Errors (rejections, not logged):
      50040 the name is empty                       50044 an exclusion has a missing or bad value, ends
      50041 the period is missing, not in order,          before it starts, starts before 2024-01-01,
            or starts before 2024-01-01                   or names a line that does not exist
      50042 @created_by is not an active person     50045 two exclusions of the same line overlap
      50043 @exclusions_json is not valid JSON      50046 an active filter already has this name
    Any other error is rolled back, logged to dbo.system_error_log and sent back with THROW.
    Returns one row: filter_id, the id of the new filter.
    Needs tables 001, 003, 009, 010, 011.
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

CREATE OR ALTER PROCEDURE dbo.sp_save_downtime_filter
    @filter_name     NVARCHAR(100),
    @created_by      INT,
    @period_start    DATETIME2(3),
    @period_end      DATETIME2(3),
    @exclusions_json NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;     -- no "rows affected" messages
    SET XACT_ABORT ON;  -- any error cancels the whole transaction

    DECLARE @run_started DATETIME2(3) = SYSUTCDATETIME();
    DECLARE @filter_id   INT;
    DECLARE @message     NVARCHAR(2048);

    BEGIN TRY
        -- 1. Input
        SET @filter_name = NULLIF(LTRIM(RTRIM(@filter_name)), N'');  -- only spaces counts as empty

        IF @filter_name IS NULL
            THROW 50040, N'Type a name for the filter.', 1;

        IF @period_start IS NULL OR @period_end IS NULL OR @period_start >= @period_end
           OR @period_start < '2024-01-01'
            THROW 50041, N'The period start must be before its end, and not before 2024-01-01.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.people AS p
                       WHERE p.person_id = @created_by AND p.active_flag = 1)
        BEGIN
            SET @message = CONCAT(N'Person ', ISNULL(CAST(@created_by AS NVARCHAR(20)), N'NULL'),
                                  N' is not an active person.');
            THROW 50042, @message, 1;
        END

        SET @exclusions_json = NULLIF(LTRIM(RTRIM(@exclusions_json)), N'');  -- '' means no exclusions

        IF @exclusions_json IS NOT NULL AND ISJSON(@exclusions_json) = 0
            THROW 50043, N'The exclusion list is not valid JSON.', 1;

        -- 2. Exclusions: read as text, then converted, so a bad value becomes a clear 50044 error (as in 016).
        -- row_no gives each exclusion its own number, so the overlap check never compares a row with itself
        CREATE TABLE #exclusions
        (
            row_no          INT IDENTITY(1,1) NOT NULL,
            line_id_text    NVARCHAR(50) NULL,
            start_text      NVARCHAR(50) NULL,
            end_text        NVARCHAR(50) NULL,
            line_id         INT          NULL,
            exclusion_start DATETIME2(3) NULL,
            exclusion_end   DATETIME2(3) NULL
        );

        IF @exclusions_json IS NOT NULL
            INSERT INTO #exclusions (line_id_text, start_text, end_text)
            SELECT j.line_id_text, j.start_text, j.end_text
            FROM OPENJSON(@exclusions_json)
                 WITH (line_id_text NVARCHAR(50) N'$.line_id',
                       start_text   NVARCHAR(50) N'$.exclusion_start',
                       end_text     NVARCHAR(50) N'$.exclusion_end') AS j;

        UPDATE #exclusions
        SET line_id         = TRY_CONVERT(INT, line_id_text),
            exclusion_start = TRY_CONVERT(DATETIME2(3), start_text),
            exclusion_end   = TRY_CONVERT(DATETIME2(3), end_text);

        IF EXISTS (SELECT 1 FROM #exclusions AS x
                   WHERE x.line_id IS NULL OR x.exclusion_start IS NULL OR x.exclusion_end IS NULL
                      OR x.exclusion_end <= x.exclusion_start
                      OR x.exclusion_start < '2024-01-01'
                      OR NOT EXISTS (SELECT 1 FROM dbo.lines AS l WHERE l.line_id = x.line_id))
            THROW 50044, N'An exclusion has a missing or bad value, ends before it starts, starts before 2024-01-01, or names a line that does not exist.', 1;

        -- 3. Overlap: two different rows of the same line where each starts before the other ends.
        -- Strict < lets touching ranges through (a.end = b.start is not an overlap)
        IF EXISTS (SELECT 1
                   FROM #exclusions AS a
                   INNER JOIN #exclusions AS b
                       ON  b.line_id = a.line_id
                       AND b.row_no  > a.row_no  -- each pair once, never a row with itself
                   WHERE a.exclusion_start < b.exclusion_end
                     AND b.exclusion_start < a.exclusion_end)
            THROW 50045, N'Two exclusions of the same line overlap. Remove one of them and save again.', 1;

        BEGIN TRANSACTION;

        -- 4. Name free? UPDLOCK, HOLDLOCK keep the name (or its absence) locked until COMMIT, so two
        -- saves with the same name at the same moment cannot both pass
        IF EXISTS (SELECT 1 FROM dbo.downtime_filters AS f WITH (UPDLOCK, HOLDLOCK)
                   WHERE f.filter_name = @filter_name AND f.active_flag = 1)
        BEGIN
            SET @message = CONCAT(N'A filter named "', @filter_name, N'" already exists. Choose another name.');
            THROW 50046, @message, 1;
        END

        -- 5. The filter, then its exclusions (created_at and active_flag take their defaults)
        INSERT INTO dbo.downtime_filters (filter_name, created_by, period_start, period_end)
        VALUES (@filter_name, @created_by, @period_start, @period_end);

        SET @filter_id = SCOPE_IDENTITY();  -- the id just created in this scope

        INSERT INTO dbo.downtime_filter_exclusions (filter_id, line_id, exclusion_start, exclusion_end)
        SELECT @filter_id, x.line_id, x.exclusion_start, x.exclusion_end
        FROM #exclusions AS x
        ORDER BY x.line_id, x.exclusion_start;  -- ids follow the order the screen shows

        COMMIT TRANSACTION;

        -- 6. The new id, for the screen
        SELECT @filter_id AS filter_id;
    END TRY
    BEGIN CATCH
        -- ROLLBACK first: a log row inserted before it would be rolled back too
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        -- Rule rejections (50040 to 50046) are expected answers, not failures: not logged
        IF ERROR_NUMBER() NOT BETWEEN 50040 AND 50046
            INSERT INTO dbo.system_error_log
                (source_object, run_started, error_number, error_severity, error_state,
                 error_procedure, error_line, error_message)
            VALUES
                (N'sp_save_downtime_filter', @run_started, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(),
                 ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE());

        THROW;  -- sends the original error back to the caller (the EXPORT popup or SSMS)
    END CATCH
END
GO

PRINT 'dbo.sp_save_downtime_filter created or updated';
GO
