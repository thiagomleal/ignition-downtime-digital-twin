/*
    017_sp_get_downtime_log.sql
    Creates dbo.sp_get_downtime_log: the downtime log behind the detailed report.
    Lists the stops (down periods) of the chosen lines that overlap a period, ONE ROW PER STOP, with
    all the stop's issues summarized in that row (decided 2026-11-06: several issues share one row, so
    a stop never appears twice).
    Parameters (dates in UTC):
      @period_start, @period_end  the period; @period_start must be before @period_end
      @line_ids                   optional JSON array of line_id values, e.g. N'[1,3]'
      @reason_ids                 optional JSON array of reason_id values (Reason checklist)
      @person_ids                 optional JSON array of person_id values (Responsible checklist)
      For every list, NULL, an empty text or [] means NO FILTER (no line list = all lines).
      Changed 2026-11-17 (decided 2026-11-10): the three lists replace @line_id, @reason_id and
      @person_id, so one call covers one line, "All" or any mix, and the checklists can tick several
      items. JSON, as in 016's exclusions, because Ignition cannot pass a table type.
    Rules:
    - Only down periods. Running periods are left out.
    - Weekend shutdowns are left out (decided 2026-11-06): a planned stop, not a failure. A shutdown
      is a down period starting at exactly Saturday 23:59:59, the same test as operators.py.
      A line already down before Saturday night is a real stop and stays in the log.
    - A stop is shown whole, even when it starts before or ends after the period (a list of events,
      not a sum; 016 does the sums).
    - Issues are summarized per stop:
        issue_count / open_issue_count   how many issues, how many still open (fixed_at NULL)
        issue_status                     'no issue'; 'open' if any issue is open; 'fixed' when all are fixed
        response_started                 the FIRST response (earliest), NULL if none started yet
        fixed_at                         when the LAST issue was fixed; NULL while any issue is open
        reasons / responsible            every issue's reason and person in one text, separated by '; ',
                                         in the order the issues were logged (logged_at, then issue_id),
                                         so position 1 of reasons belongs to position 1 of responsible.
                                         An issue without a reason yet shows 'Troubleshooting'.
        issue_open_min                   minutes the OLDEST open issue has been open (for the
                                         "open too long" limit, still to be decided)
    - Stop columns: line_id and line_num (added 2026-11-17, so the "All" table shows each stop's
      line); duration_min is the stored value, or the minutes so far while the stop is ongoing;
      stop_status 'ongoing' (downtime_end NULL) or 'ended'. An ended stop with an open issue is the
      "line restarted before the fix was logged" case the screen highlights.
    - Filters: a stop is kept when at least ONE of its issues matches. With both lists set, the
      same issue must have a reason in the reason list AND a person in the person list. The row
      still lists ALL of the stop's issues. Stops with no issue drop out when a filter is set.
      An issue with no reason yet (Troubleshooting) never matches a reason list.
    Returns ONE result set (so it can be captured with INSERT ... EXEC, e.g. by the test),
    sorted by downtime_start, then line_num (same moment on two lines: always the same order).
    downtime_start, downtime_end, response_started and fixed_at are EPOCH MILLISECONDS
    (BIGINT: milliseconds since 1970-01-01 00:00 UTC; NULL stays NULL), not DATETIME2
    (changed 2026-11-11; was UTC text from 2026-11-10): Ignition would read a DATETIME2 as Gateway
    local time and shift it; a number has no time zone, so each screen shows it in its device's
    own zone. The way in is dbo.fn_epoch_ms_to_utc (020), used by the Named Query.
    Errors (rejections, not logged):
      50030 the period start is not before its end (or is missing)
      50031 a line in the line list does not exist
      50032 a reason in the reason list does not exist
      50033 a person in the person list does not exist
      50034 a list is not a JSON array of whole numbers (added 2026-11-17)
    Any other error is logged to dbo.system_error_log (when not called inside a caller's transaction)
    and sent back with THROW. Read-only: the procedure has no transaction of its own.
    Needs SQL Server 2017 or later (STRING_AGG ... WITHIN GROUP) and database compatibility level
    130 or higher (OPENJSON, also used by 016).
    Needs tables 001, 003, 004, 007, 008, 011.
    Safe to run more than once: CREATE OR ALTER replaces the procedure (the EXECUTE grant of 019 is
    kept); no data is changed by this script.
    Run as an admin login in SSMS (ignition_user cannot create procedures).
*/

USE ShopfloorDB;
GO

-- Saved with the procedure when it is created, as in 012
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_get_downtime_log
    @period_start DATETIME2(3),
    @period_end   DATETIME2(3),
    @line_ids     NVARCHAR(MAX) = NULL,
    @reason_ids   NVARCHAR(MAX) = NULL,
    @person_ids   NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;  -- no "rows affected" messages

    DECLARE @run_started    DATETIME2(3) = SYSUTCDATETIME();  -- also "now" for ongoing stops and open issues
    DECLARE @filter_reasons BIT;
    DECLARE @filter_people  BIT;

    BEGIN TRY
        -- 1. Input
        IF @period_start IS NULL OR @period_end IS NULL OR @period_start >= @period_end
            THROW 50030, N'The log period start must be before its end.', 1;

        -- An empty text means "no filter", the same as NULL (Ignition sends "" for an empty list).
        -- A NULL list stays NULL: the comparison with N'' is unknown, so nothing is set
        IF LTRIM(RTRIM(@line_ids))   = N'' SET @line_ids   = NULL;
        IF LTRIM(RTRIM(@reason_ids)) = N'' SET @reason_ids = NULL;
        IF LTRIM(RTRIM(@person_ids)) = N'' SET @person_ids = NULL;

        -- Each list must be valid JSON AND an array (ISJSON alone also accepts an object such as {"a":1}).
        -- Checked before OPENJSON, which would stop with its own error on bad JSON
        IF (@line_ids   IS NOT NULL AND (ISJSON(@line_ids)   = 0 OR LEFT(LTRIM(@line_ids), 1)   <> N'['))
        OR (@reason_ids IS NOT NULL AND (ISJSON(@reason_ids) = 0 OR LEFT(LTRIM(@reason_ids), 1) <> N'['))
        OR (@person_ids IS NOT NULL AND (ISJSON(@person_ids) = 0 OR LEFT(LTRIM(@person_ids), 1) <> N'['))
            THROW 50034, N'A filter list is not a JSON array of ids.', 1;

        -- All three lists in one table. OPENJSON on an array gives one row per item: [value] is the
        -- item as text and [type] its JSON type (2 = number). A NULL list reads as [] (no rows).
        -- TRY_CAST gives NULL for anything that is not a whole number (1.5, 1e3, "x", too large)
        SELECT j.list_name,
               j.[type]                    AS json_type,
               TRY_CAST(j.[value] AS INT)  AS id
        INTO #ids
        FROM (SELECT 'line' AS list_name, [value], [type] FROM OPENJSON(ISNULL(@line_ids, N'[]'))
              UNION ALL
              SELECT 'reason', [value], [type] FROM OPENJSON(ISNULL(@reason_ids, N'[]'))
              UNION ALL
              SELECT 'person', [value], [type] FROM OPENJSON(ISNULL(@person_ids, N'[]'))) AS j;

        IF EXISTS (SELECT 1 FROM #ids WHERE json_type <> 2 OR id IS NULL)
            THROW 50034, N'A filter list is not a JSON array of ids.', 1;

        -- Every id must exist. The screen only offers ids it read from the database,
        -- so a missing one is a real error, not something to skip silently
        IF EXISTS (SELECT 1 FROM #ids AS i
                   WHERE i.list_name = 'line'
                     AND NOT EXISTS (SELECT 1 FROM dbo.lines AS l WHERE l.line_id = i.id))
            THROW 50031, N'A line in the line filter does not exist.', 1;

        IF EXISTS (SELECT 1 FROM #ids AS i
                   WHERE i.list_name = 'reason'
                     AND NOT EXISTS (SELECT 1 FROM dbo.downtime_reasons AS r WHERE r.reason_id = i.id))
            THROW 50032, N'A reason in the reason filter does not exist.', 1;

        IF EXISTS (SELECT 1 FROM #ids AS i
                   WHERE i.list_name = 'person'
                     AND NOT EXISTS (SELECT 1 FROM dbo.people AS p WHERE p.person_id = i.id))
            THROW 50033, N'A person in the responsible filter does not exist.', 1;

        -- Typed lists, duplicates removed. The ids exist, so line and reason ids fit SMALLINT.
        -- Same types as the table columns, so the joins below need no conversion of a column.
        -- TRY_CAST, not CAST: SQL Server may compute the conversion before the WHERE removes the
        -- other lists' rows, and a person id above 32767 must not stop the run with an overflow
        SELECT DISTINCT TRY_CAST(id AS SMALLINT) AS line_id   INTO #line_ids   FROM #ids WHERE list_name = 'line';
        SELECT DISTINCT TRY_CAST(id AS SMALLINT) AS reason_id INTO #reason_ids FROM #ids WHERE list_name = 'reason';
        SELECT DISTINCT id                   AS person_id INTO #person_ids FROM #ids WHERE list_name = 'person';

        -- No line list = all lines: fill the list with every line, so step 2 always uses one join
        IF NOT EXISTS (SELECT 1 FROM #line_ids)
            INSERT INTO #line_ids (line_id) SELECT line_id FROM dbo.lines;

        SET @filter_reasons = CASE WHEN EXISTS (SELECT 1 FROM #reason_ids) THEN 1 ELSE 0 END;
        SET @filter_people  = CASE WHEN EXISTS (SELECT 1 FROM #person_ids) THEN 1 ELSE 0 END;

        -- 2. The chosen lines' stops overlapping the period, whole (not cut).
        -- The unique index on (line_id, downtime_start) lets SQL Server seek straight to each line.
        -- Shutdown test as in operators.py: 1900-01-01 was a Monday, so a day count % 7 = 5 is a
        -- Saturday, whatever SET DATEFIRST says
        SELECT ev.event_id, ev.line_id, ev.downtime_start, ev.downtime_end, ev.duration_min
        INTO #stops
        FROM #line_ids AS sel
        INNER JOIN dbo.downtime_events AS ev
            ON ev.line_id = sel.line_id
        WHERE ev.is_running = 0
          AND ev.downtime_start < @period_end
          AND (ev.downtime_end IS NULL OR ev.downtime_end > @period_start)
          AND NOT (CAST(ev.downtime_start AS TIME(3)) = '23:59:59'
                   AND DATEDIFF(DAY, '1900-01-01', ev.downtime_start) % 7 = 5);

        -- 3. Their issues, with the reason name and the person's name
        SELECT i.issue_id, i.event_id, i.person_id, i.reason_id,
               i.logged_at, i.response_started, i.fixed_at,
               ISNULL(r.reason_name, N'Troubleshooting')  AS reason_label,  -- no reason yet
               CONCAT(p.first_name, N' ', p.last_name)    AS person_name
        INTO #issues
        FROM #stops AS s
        INNER JOIN dbo.downtime_issues AS i
            ON i.event_id = s.event_id
        INNER JOIN dbo.people AS p
            ON p.person_id = i.person_id
        LEFT JOIN dbo.downtime_reasons AS r            -- LEFT: reason_id is NULL while troubleshooting
            ON r.reason_id = i.reason_id;

        -- 4. Filters: keep a stop only if ONE of its issues matches every list that is set.
        -- A NULL reason_id (Troubleshooting) is never IN a list, so it never matches a reason filter
        IF @filter_reasons = 1 OR @filter_people = 1
            DELETE s
            FROM #stops AS s
            WHERE NOT EXISTS (SELECT 1 FROM #issues AS i
                              WHERE i.event_id = s.event_id
                                AND (@filter_reasons = 0 OR i.reason_id IN (SELECT reason_id FROM #reason_ids))
                                AND (@filter_people  = 0 OR i.person_id IN (SELECT person_id FROM #person_ids)));

        -- 5. One row per stop, issues summarized. OUTER APPLY with aggregates always returns one row,
        -- so a stop with no issue gets issue_count 0 and NULL summaries.
        -- The MIN/MAX use stand-in dates instead of NULL and turn them back with NULLIF, so no
        -- aggregate skips a NULL (avoids the "Null value is eliminated" warning seen in 016)
        -- Dates leave as epoch milliseconds (BIGINT), see the header (changed 2026-11-11)
        SELECT s.event_id,
               s.line_id,
               l.line_num,                                                           -- the screen builds "L-03"
               DATEDIFF_BIG(MILLISECOND, '1970-01-01', s.downtime_start)             AS downtime_start,
               DATEDIFF_BIG(MILLISECOND, '1970-01-01', s.downtime_end)               AS downtime_end,  -- "Line Restarted"
               CASE WHEN s.downtime_end IS NULL
                    THEN CAST(DATEDIFF_BIG(SECOND, s.downtime_start, @run_started) / 60.0 AS DECIMAL(10, 2))
                    ELSE s.duration_min END                                          AS duration_min,
               CAST(CASE WHEN s.downtime_end IS NULL THEN 'ongoing' ELSE 'ended' END AS VARCHAR(7))
                                                                                     AS stop_status,
               ISNULL(agg.issue_count, 0)                                            AS issue_count,
               ISNULL(agg.open_issue_count, 0)                                       AS open_issue_count,
               CAST(CASE WHEN ISNULL(agg.issue_count, 0) = 0 THEN 'no issue'
                         WHEN agg.open_issue_count > 0      THEN 'open'
                         ELSE 'fixed' END AS VARCHAR(8))                             AS issue_status,
               DATEDIFF_BIG(MILLISECOND, '1970-01-01',
                    NULLIF(agg.first_response, '9999-12-31'))                        AS response_started,
               DATEDIFF_BIG(MILLISECOND, '1970-01-01', CASE WHEN agg.open_issue_count = 0
                    THEN NULLIF(agg.last_fixed, '0001-01-01') END)                   AS fixed_at,
               agg.reasons,
               agg.responsible,
               CASE WHEN agg.open_issue_count > 0
                    THEN CAST(DATEDIFF_BIG(SECOND, agg.oldest_open_logged, @run_started) / 60.0
                              AS DECIMAL(10, 2)) END                                 AS issue_open_min
        FROM #stops AS s
        INNER JOIN dbo.lines AS l
            ON l.line_id = s.line_id
        OUTER APPLY (SELECT COUNT(*)                                                       AS issue_count,
                            SUM(CASE WHEN i.fixed_at IS NULL THEN 1 ELSE 0 END)            AS open_issue_count,
                            MIN(ISNULL(i.response_started, '9999-12-31'))                  AS first_response,
                            MAX(ISNULL(i.fixed_at, '0001-01-01'))                          AS last_fixed,
                            MIN(CASE WHEN i.fixed_at IS NULL THEN i.logged_at
                                     ELSE '9999-12-31' END)                                AS oldest_open_logged,
                            STRING_AGG(i.reason_label, N'; ')
                                WITHIN GROUP (ORDER BY i.logged_at, i.issue_id)            AS reasons,
                            STRING_AGG(i.person_name, N'; ')
                                WITHIN GROUP (ORDER BY i.logged_at, i.issue_id)            AS responsible
                     FROM #issues AS i
                     WHERE i.event_id = s.event_id) AS agg
        ORDER BY s.downtime_start, l.line_num;
    END TRY
    BEGIN CATCH
        -- Rejections (50030 to 50034) are expected answers, not failures: not logged.
        -- Inside a caller's transaction the log row could be rolled back with it, or fail if the
        -- transaction is doomed, so it is only written when there is no open transaction (as in 016)
        IF ERROR_NUMBER() NOT BETWEEN 50030 AND 50034 AND @@TRANCOUNT = 0
            INSERT INTO dbo.system_error_log
                (source_object, run_started, error_number, error_severity, error_state,
                 error_procedure, error_line, error_message)
            VALUES
                (N'sp_get_downtime_log', @run_started, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(),
                 ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE());

        THROW;  -- sends the original error back to the caller (the log screen or SSMS)
    END CATCH
END
GO

PRINT 'dbo.sp_get_downtime_log created or updated';
GO
