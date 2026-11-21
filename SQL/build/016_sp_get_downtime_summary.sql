/*
    016_sp_get_downtime_summary.sql
    Creates dbo.sp_get_downtime_summary: the report behind the main screen (plant-wide summary and
    per-line breakdown) for a period, minus the exclusions the user added.
    Parameters (all UTC):
      @period_start, @period_end  the report period; @period_start must be before @period_end
      @exclusions_json            NULL, '' or a JSON array such as
                                  [{"line_id":3,"exclusion_start":"2026-11-01 06:00:00","exclusion_end":"2026-11-01 08:00:00"}]
    Rules (see "Rules the report must keep" in document.md):
    - Counting ends at now: if the period reaches into the future, only time up to now counts,
      and the open period of each line counts up to now.
    - An exclusion reaching outside the period is cut to it; exclusions_cut tells the screen to warn.
    - Overlapping or touching exclusions of the same line are merged first, so no time is ever
      subtracted twice (the old "run_min negative" bug).
    - Lines listed: every line that had a sensor mapping at any time during the period
      (decided 2026-11-05), so a line whose sensor was removed mid-period still shows its history.
    - Time with no period (before a line's first message, or while it had no sensor) is no_data_min
      and is treated as excluded. Excluded time that falls on no period also counts as no data.
    - The Saturday shutdown counts as downtime; planned downtime is only removed with exclusions
      (decided 2026-11-05).
    Returns ONE result set (so it can be captured with INSERT ... EXEC, e.g. by the test):
      one row per line (row_type 'line') and one plant row (row_type 'plant').
      status per line: 'normal'; 'partial' (some exclusion applied); 'excluded' (nothing left to
      count because of exclusions); 'no data' (no period at all in the period).
      uptime_pct = run / (run + down), NULL when there is nothing to count.
      The plant row adds up run and down of the 'normal' and 'partial' lines (lines_counted),
      excluded and no-data minutes of all lines, and gives exclusions_cut and counting_end.
      counting_end is EPOCH MILLISECONDS (BIGINT: milliseconds since 1970-01-01 00:00 UTC), not
      DATETIME2 (changed 2026-11-11; was UTC text from 2026-11-10): Ignition would read a DATETIME2
      as Gateway local time and shift it; a number has no time zone, so each screen shows it in its
      device's own zone. The way in is dbo.fn_epoch_ms_to_utc (020), used by the Named Query.
    Errors (rejections, not logged):
      50020 the period start is not before its end (or is missing)
      50021 @exclusions_json is not valid JSON
      50022 an exclusion has a missing or bad value, its end is not after its start, or its line does not exist
    Any other error is logged to dbo.system_error_log (when not called inside a caller's transaction)
    and sent back with THROW. Read-only: the procedure has no transaction of its own.
    Needs tables 001, 005, 007, 011.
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

CREATE OR ALTER PROCEDURE dbo.sp_get_downtime_summary
    @period_start    DATETIME2(3),
    @period_end      DATETIME2(3),
    @exclusions_json NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;  -- no "rows affected" messages

    DECLARE @run_started    DATETIME2(3) = SYSUTCDATETIME();
    DECLARE @count_end      DATETIME2(3);  -- the earlier of @period_end and now
    DECLARE @exclusions_cut INT = 0;
    DECLARE @message        NVARCHAR(2048);

    BEGIN TRY
        -- 1. Input
        IF @period_start IS NULL OR @period_end IS NULL OR @period_start >= @period_end
            THROW 50020, N'The report period start must be before its end.', 1;

        SET @exclusions_json = NULLIF(LTRIM(RTRIM(@exclusions_json)), N'');  -- '' means no exclusions

        IF @exclusions_json IS NOT NULL AND ISJSON(@exclusions_json) = 0
            THROW 50021, N'The exclusion list is not valid JSON.', 1;

        -- 2. Counting ends at now. A period entirely in the future counts nothing (count_end = start)
        SET @count_end = CASE WHEN @period_end < @run_started THEN @period_end ELSE @run_started END;
        IF @count_end < @period_start
            SET @count_end = @period_start;

        -- 3. Exclusions: read as text, then converted, so a bad value becomes a clear 50022 error
        CREATE TABLE #exclusions_raw
        (
            line_id_text NVARCHAR(50) NULL,
            start_text   NVARCHAR(50) NULL,
            end_text     NVARCHAR(50) NULL,
            line_id      INT          NULL,
            exclusion_start DATETIME2(3) NULL,
            exclusion_end   DATETIME2(3) NULL
        );

        IF @exclusions_json IS NOT NULL
            INSERT INTO #exclusions_raw (line_id_text, start_text, end_text)
            SELECT j.line_id_text, j.start_text, j.end_text
            FROM OPENJSON(@exclusions_json)
                 WITH (line_id_text NVARCHAR(50) N'$.line_id',
                       start_text   NVARCHAR(50) N'$.exclusion_start',
                       end_text     NVARCHAR(50) N'$.exclusion_end') AS j;

        UPDATE #exclusions_raw
        SET line_id         = TRY_CONVERT(INT, line_id_text),
            exclusion_start = TRY_CONVERT(DATETIME2(3), start_text),
            exclusion_end   = TRY_CONVERT(DATETIME2(3), end_text);

        IF EXISTS (SELECT 1 FROM #exclusions_raw AS x
                   WHERE x.line_id IS NULL OR x.exclusion_start IS NULL OR x.exclusion_end IS NULL
                      OR x.exclusion_end <= x.exclusion_start
                      OR NOT EXISTS (SELECT 1 FROM dbo.lines AS l WHERE l.line_id = x.line_id))
            THROW 50022, N'An exclusion has a missing or bad value, ends before it starts, or names a line that does not exist.', 1;

        -- Cut warning: exclusions reaching outside the report period
        SET @exclusions_cut = (SELECT COUNT(*) FROM #exclusions_raw
                               WHERE exclusion_start < @period_start OR exclusion_end > @period_end);

        -- Cut each exclusion to the counting window; drop what falls outside it
        SELECT line_id,
               CASE WHEN exclusion_start > @period_start THEN exclusion_start ELSE @period_start END AS ex_start,
               CASE WHEN exclusion_end   < @count_end    THEN exclusion_end   ELSE @count_end    END AS ex_end
        INTO #exclusions_clipped
        FROM #exclusions_raw;

        DELETE FROM #exclusions_clipped WHERE ex_end <= ex_start;

        -- Merge overlapping or touching exclusions of the same line ("gaps and islands"):
        -- a row starts a new group when it starts after every earlier row of its line has ended
        WITH ordered AS
        (
            SELECT line_id, ex_start, ex_end,
                   MAX(ex_end) OVER (PARTITION BY line_id ORDER BY ex_start, ex_end
                                     ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS previous_max_end
            FROM #exclusions_clipped
        ),
        flagged AS
        (
            SELECT line_id, ex_start, ex_end,
                   CASE WHEN previous_max_end >= ex_start THEN 0 ELSE 1 END AS starts_group  -- NULL (first row) = 1
            FROM ordered
        ),
        grouped AS
        (
            SELECT line_id, ex_start, ex_end,
                   SUM(starts_group) OVER (PARTITION BY line_id ORDER BY ex_start, ex_end
                                           ROWS UNBOUNDED PRECEDING) AS group_number
            FROM flagged
        )
        SELECT line_id, MIN(ex_start) AS ex_start, MAX(ex_end) AS ex_end
        INTO #exclusions
        FROM grouped
        GROUP BY line_id, group_number;

        -- 4. Lines: every line with a sensor mapping at any time during the period
        SELECT l.line_id, l.line_num
        INTO #lines
        FROM dbo.lines AS l
        WHERE EXISTS (SELECT 1 FROM dbo.sensor_line_mapping AS map
                      WHERE map.line_id = l.line_id
                        AND map.effective_start < @period_end
                        AND (map.effective_end IS NULL OR map.effective_end > @period_start));

        -- 5. Periods overlapping the counting window, cut to it (an open period counts up to count_end)
        SELECT ev.line_id, ev.is_running,
               CASE WHEN ev.downtime_start > @period_start THEN ev.downtime_start ELSE @period_start END AS p_start,
               CASE WHEN ISNULL(ev.downtime_end, @count_end) < @count_end
                    THEN ISNULL(ev.downtime_end, @count_end) ELSE @count_end END AS p_end
        INTO #periods
        FROM dbo.downtime_events AS ev
        INNER JOIN #lines AS l
            ON l.line_id = ev.line_id
        WHERE ev.downtime_start < @count_end
          AND (ev.downtime_end IS NULL OR ev.downtime_end > @period_start);

        DELETE FROM #periods WHERE p_end <= p_start;

        -- 6. Per line, in milliseconds: run and down without the excluded part, and the excluded part.
        -- The merged exclusions never overlap each other, so adding up their overlaps is exact.
        -- Each overlap's length is computed first, as a column (CROSS APPLY), and then summed:
        -- an aggregate may not mix outer (p) and inner (x) columns (error 8124, found by the test)
        WITH period_parts AS
        (
            SELECT p.line_id, p.is_running,
                   DATEDIFF_BIG(MILLISECOND, p.p_start, p.p_end) AS period_ms,
                   ISNULL(ex.excluded_ms, 0)                     AS excluded_ms
            FROM #periods AS p
            OUTER APPLY (SELECT SUM(ov.overlap_ms) AS excluded_ms
                         FROM #exclusions AS x
                         CROSS APPLY (SELECT DATEDIFF_BIG(MILLISECOND,
                                          CASE WHEN x.ex_start > p.p_start THEN x.ex_start ELSE p.p_start END,
                                          CASE WHEN x.ex_end   < p.p_end   THEN x.ex_end   ELSE p.p_end   END)
                                          AS overlap_ms) AS ov
                         WHERE x.line_id = p.line_id
                           AND x.ex_start < p.p_end
                           AND x.ex_end   > p.p_start) AS ex
        ),
        line_totals AS
        (
            SELECT line_id,
                   SUM(CASE WHEN is_running = 1 THEN period_ms - excluded_ms ELSE 0 END) AS run_ms,
                   SUM(CASE WHEN is_running = 0 THEN period_ms - excluded_ms ELSE 0 END) AS down_ms,
                   SUM(excluded_ms)                                                      AS excluded_ms
            FROM period_parts
            GROUP BY line_id
        )
        SELECT l.line_id, l.line_num,
               ISNULL(t.run_ms, 0)      AS run_ms,
               ISNULL(t.down_ms, 0)     AS down_ms,
               ISNULL(t.excluded_ms, 0) AS excluded_ms,
               DATEDIFF_BIG(MILLISECOND, @period_start, @count_end)
                   - ISNULL(t.run_ms, 0) - ISNULL(t.down_ms, 0) - ISNULL(t.excluded_ms, 0) AS no_data_ms,
               CASE WHEN ISNULL(t.run_ms, 0) + ISNULL(t.down_ms, 0) = 0 AND ISNULL(t.excluded_ms, 0) > 0 THEN 'excluded'
                    WHEN ISNULL(t.run_ms, 0) + ISNULL(t.down_ms, 0) = 0                                  THEN 'no data'
                    WHEN ISNULL(t.excluded_ms, 0) > 0                                                    THEN 'partial'
                    ELSE 'normal' END AS status
        INTO #line_result
        FROM #lines AS l
        LEFT JOIN line_totals AS t
            ON t.line_id = l.line_id;

        -- 7. One result set: the lines, then the plant row. Minutes with 2 decimals
        SELECT 'line'                                                       AS row_type,
               r.line_id,
               r.line_num,
               CAST(r.run_ms      / 60000.0 AS DECIMAL(12, 2))              AS run_min,
               CAST(r.down_ms     / 60000.0 AS DECIMAL(12, 2))              AS down_min,
               CAST(r.excluded_ms / 60000.0 AS DECIMAL(12, 2))              AS excluded_min,
               CAST(r.no_data_ms  / 60000.0 AS DECIMAL(12, 2))              AS no_data_min,
               CASE WHEN r.run_ms + r.down_ms > 0
                    THEN CAST(100.0 * r.run_ms / (r.run_ms + r.down_ms) AS DECIMAL(5, 2)) END AS uptime_pct,
               r.status,
               CAST(NULL AS INT)                                            AS lines_counted,
               CAST(NULL AS INT)                                            AS exclusions_cut,
               CAST(NULL AS BIGINT)                                         AS counting_end  -- same type as the plant row's epoch number
        FROM #line_result AS r

        UNION ALL

        -- ELSE 0: a line that is not counted adds 0 instead of NULL, so SUM has no NULL to skip
        -- (avoids the "Null value is eliminated by an aggregate" warning; same results)
        SELECT 'plant',
               NULL,
               NULL,
               CAST(ISNULL(SUM(CASE WHEN r.status IN ('normal', 'partial') THEN r.run_ms  ELSE 0 END), 0) / 60000.0 AS DECIMAL(12, 2)),
               CAST(ISNULL(SUM(CASE WHEN r.status IN ('normal', 'partial') THEN r.down_ms ELSE 0 END), 0) / 60000.0 AS DECIMAL(12, 2)),
               CAST(ISNULL(SUM(r.excluded_ms), 0) / 60000.0 AS DECIMAL(12, 2)),
               CAST(ISNULL(SUM(r.no_data_ms), 0)  / 60000.0 AS DECIMAL(12, 2)),
               CASE WHEN SUM(CASE WHEN r.status IN ('normal', 'partial') THEN r.run_ms + r.down_ms ELSE 0 END) > 0
                    THEN CAST(100.0 * SUM(CASE WHEN r.status IN ('normal', 'partial') THEN r.run_ms ELSE 0 END)
                              / SUM(CASE WHEN r.status IN ('normal', 'partial') THEN r.run_ms + r.down_ms ELSE 0 END)
                              AS DECIMAL(5, 2)) END,
               NULL,
               SUM(CASE WHEN r.status IN ('normal', 'partial') THEN 1 ELSE 0 END),
               @exclusions_cut,
               DATEDIFF_BIG(MILLISECOND, '1970-01-01', @count_end)  -- epoch ms, see the header (changed 2026-11-11)
        FROM #line_result AS r
        ORDER BY row_type, line_id;  -- 'line' sorts before 'plant'
    END TRY
    BEGIN CATCH
        -- Rejections (50020 to 50022) are expected answers, not failures: not logged.
        -- Inside a caller's transaction the log row could be rolled back with it, or fail if the
        -- transaction is doomed, so it is only written when there is no open transaction
        IF ERROR_NUMBER() NOT BETWEEN 50020 AND 50022 AND @@TRANCOUNT = 0
            INSERT INTO dbo.system_error_log
                (source_object, run_started, error_number, error_severity, error_state,
                 error_procedure, error_line, error_message)
            VALUES
                (N'sp_get_downtime_summary', @run_started, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(),
                 ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE());

        THROW;  -- sends the original error back to the caller (the report screen or SSMS)
    END CATCH
END
GO

PRINT 'dbo.sp_get_downtime_summary created or updated';
GO
