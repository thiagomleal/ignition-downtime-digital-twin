/*
    022_sp_get_downtime_log_options.sql
    Creates dbo.sp_get_downtime_log_options: the items for the downtime log's two checklists
    (report screen, section 7): the reasons and the people found in the log for a period and lines.
    Written 2026-11-18 (approved). Why a procedure and not a Named Query: it must find the stops with
    exactly the same rules as 017 (down periods only, weekend shutdowns left out, same JSON line
    list), and a procedure is tested in SSMS and kept with the build scripts. The stop rules are
    COPIED from 017 step 2 (not shared): a change to them must be made in both scripts.
    Parameters (dates in UTC):
      @period_start, @period_end  the period; @period_start must be before @period_end
      @line_ids                   optional JSON array of line_id values, e.g. N'[1,3]'.
                                  NULL, an empty text or [] = all lines (same as 017)
    Rules:
    - Stops: the chosen lines' down periods overlapping the period, weekend shutdowns left out
      (a down period starting at exactly Saturday 23:59:59), as in 017. Running periods are ignored.
    - Every issue of those stops counts, open or fixed.
    - An issue with no reason yet (Troubleshooting) adds nothing to the reason list (decided
      2026-11-18: Troubleshooting is not a checklist item, because 017's reason filter never
      matches it); its person is still listed.
    - Inactive reasons and people are listed too when they have issues in the period (history).
    Returns ONE result set, sorted by list_name, then label, then id:
      list_name    'person' or 'reason'
      id           person_id or reason_id (INT), the value the checklist sends back to 017
      label        'First Last' for a person, reason_name for a reason
      issue_count  how many issues of those stops use it
    Errors (rejections, not logged):
      50050 the period start is not before its end (or is missing)
      50051 a line in the line list does not exist
      50052 the line list is not a JSON array of whole numbers
    Any other error is logged to dbo.system_error_log (when not called inside a caller's transaction)
    and sent back with THROW. Read-only: the procedure has no transaction of its own.
    Needs database compatibility level 130 or higher (OPENJSON).
    Needs tables 001, 003, 004, 007, 008, 011. EXECUTE for ignition_user is granted in 019.
    Safe to run more than once: CREATE OR ALTER replaces the procedure; no data is changed.
    Run as an admin login in SSMS (ignition_user cannot create procedures).
*/

USE ShopfloorDB;
GO

-- Saved with the procedure when it is created, as in 012 and 017
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_get_downtime_log_options
    @period_start DATETIME2(3),
    @period_end   DATETIME2(3),
    @line_ids     NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;  -- no "rows affected" messages

    DECLARE @run_started DATETIME2(3) = SYSUTCDATETIME();  -- for the error log

    BEGIN TRY
        -- 1. Input
        IF @period_start IS NULL OR @period_end IS NULL OR @period_start >= @period_end
            THROW 50050, N'The log period start must be before its end.', 1;

        -- An empty text means "all lines", the same as NULL (Ignition sends "" for an empty list)
        IF LTRIM(RTRIM(@line_ids)) = N'' SET @line_ids = NULL;

        -- Valid JSON AND an array (ISJSON alone also accepts an object such as {"a":1})
        IF @line_ids IS NOT NULL AND (ISJSON(@line_ids) = 0 OR LEFT(LTRIM(@line_ids), 1) <> N'[')
            THROW 50052, N'The line list is not a JSON array of ids.', 1;

        -- One row per item: [type] 2 = JSON number; TRY_CAST gives NULL for 1.5, "x", too large
        SELECT j.[type] AS json_type, TRY_CAST(j.[value] AS INT) AS id
        INTO #ids
        FROM OPENJSON(ISNULL(@line_ids, N'[]')) AS j;

        IF EXISTS (SELECT 1 FROM #ids WHERE json_type <> 2 OR id IS NULL)
            THROW 50052, N'The line list is not a JSON array of ids.', 1;

        IF EXISTS (SELECT 1 FROM #ids AS i
                   WHERE NOT EXISTS (SELECT 1 FROM dbo.lines AS l WHERE l.line_id = i.id))
            THROW 50051, N'A line in the line filter does not exist.', 1;

        -- Typed list, duplicates removed; the ids exist, so they fit SMALLINT (same type as the column)
        SELECT DISTINCT TRY_CAST(id AS SMALLINT) AS line_id INTO #line_ids FROM #ids;

        -- No line list = all lines
        IF NOT EXISTS (SELECT 1 FROM #line_ids)
            INSERT INTO #line_ids (line_id) SELECT line_id FROM dbo.lines;

        -- 2. The chosen lines' stops overlapping the period: SAME RULES AS 017 step 2 (keep both in step).
        -- 1900-01-01 was a Monday, so a day count % 7 = 5 is a Saturday, whatever SET DATEFIRST says
        SELECT ev.event_id
        INTO #stops
        FROM #line_ids AS sel
        INNER JOIN dbo.downtime_events AS ev
            ON ev.line_id = sel.line_id
        WHERE ev.is_running = 0
          AND ev.downtime_start < @period_end
          AND (ev.downtime_end IS NULL OR ev.downtime_end > @period_start)
          AND NOT (CAST(ev.downtime_start AS TIME(3)) = '23:59:59'
                   AND DATEDIFF(DAY, '1900-01-01', ev.downtime_start) % 7 = 5);

        -- 3. Their issues (only the two columns the lists need)
        SELECT i.reason_id, i.person_id
        INTO #issues
        FROM #stops AS s
        INNER JOIN dbo.downtime_issues AS i
            ON i.event_id = s.event_id;

        -- 4. The two lists in one result set. The INNER JOIN to downtime_reasons drops issues with
        -- no reason yet (reason_id NULL matches nothing), so Troubleshooting is never a reason item
        SELECT list_name, id, label, issue_count
        FROM (SELECT CAST('reason' AS VARCHAR(6))                        AS list_name,
                     CAST(r.reason_id AS INT)                            AS id,
                     CAST(r.reason_name AS NVARCHAR(101))                AS label,
                     COUNT(*)                                            AS issue_count
              FROM #issues AS i
              INNER JOIN dbo.downtime_reasons AS r
                  ON r.reason_id = i.reason_id
              GROUP BY r.reason_id, r.reason_name
              UNION ALL
              SELECT 'person',
                     p.person_id,
                     CAST(CONCAT(p.first_name, N' ', p.last_name) AS NVARCHAR(101)),
                     COUNT(*)
              FROM #issues AS i
              INNER JOIN dbo.people AS p
                  ON p.person_id = i.person_id
              GROUP BY p.person_id, p.first_name, p.last_name) AS x
        ORDER BY list_name, label, id;  -- id last: two people may share a name
    END TRY
    BEGIN CATCH
        -- Rejections (50050 to 50052) are expected answers, not failures: not logged.
        -- Only written when there is no open transaction (as in 016 and 017)
        IF ERROR_NUMBER() NOT BETWEEN 50050 AND 50052 AND @@TRANCOUNT = 0
            INSERT INTO dbo.system_error_log
                (source_object, run_started, error_number, error_severity, error_state,
                 error_procedure, error_line, error_message)
            VALUES
                (N'sp_get_downtime_log_options', @run_started, ERROR_NUMBER(), ERROR_SEVERITY(),
                 ERROR_STATE(), ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE());

        THROW;  -- sends the original error back to the caller (the log screen or SSMS)
    END CATCH
END
GO

PRINT 'dbo.sp_get_downtime_log_options created or updated';
GO
