/*
    measure_simulator_data.sql
    task-013: measures the real size and speed of the simulated data, to replace the estimates
    in document.md ("Estimates (not measured yet)") and to give a baseline for the two queries
    accepted as speed risks (LINE_STATES_QUERY in sensors.py, STOPS_QUERY in operators.py).
    Read-only: only SELECT statements, nothing is changed. Safe to run at any time.
    Four parts:
      1. Table sizes (rows and MB) and database file sizes.
      2. Actual values against the estimates.
      3. SQL Agent job run times since a given moment.
      4. Speed of the two risky queries: see the Messages tab for "SQL Server Execution Times".
    Run in SSMS with an administrator login (part 1 needs VIEW DATABASE STATE, part 3 reads msdb).
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;  -- keeps the Messages tab readable, so the timings of part 4 are easy to find

DECLARE @now DATETIME2(3) = SYSUTCDATETIME();

/* 1a. Table sizes
   rows: from the table itself (heap or clustered index); data_mb: the table's data pages;
   index_mb: the nonclustered indexes; reserved_mb: all space set aside for the table */
SELECT '1a. Table sizes' AS part,
       t.name AS table_name,
       SUM(CASE WHEN ps.index_id IN (0, 1) THEN ps.row_count ELSE 0 END) AS row_count,
       CAST(SUM(CASE WHEN ps.index_id IN (0, 1)
                     THEN ps.in_row_data_page_count + ps.lob_used_page_count + ps.row_overflow_used_page_count
                     ELSE 0 END) * 8 / 1024.0 AS DECIMAL(10, 2))       AS data_mb,
       CAST(SUM(CASE WHEN ps.index_id > 1 THEN ps.used_page_count ELSE 0 END) * 8 / 1024.0
            AS DECIMAL(10, 2))                                           AS index_mb,
       CAST(SUM(ps.reserved_page_count) * 8 / 1024.0 AS DECIMAL(10, 2))  AS reserved_mb  -- a page is 8 KB
FROM sys.dm_db_partition_stats AS ps
INNER JOIN sys.tables AS t
    ON t.object_id = ps.object_id
WHERE t.name IN ('sensor_messages', 'downtime_events', 'downtime_issues')
GROUP BY t.name
ORDER BY t.name;

/* 1b. Database files: ROWS = the data file, LOG = the transaction log */
SELECT '1b. Database files' AS part,
       type_desc,
       CAST(SUM(size) * 8 / 1024.0 AS DECIMAL(10, 2))                         AS file_mb,
       CAST(SUM(FILEPROPERTY(name, 'SpaceUsed')) * 8 / 1024.0 AS DECIMAL(10, 2)) AS used_mb
FROM sys.database_files
GROUP BY type_desc;

/* 2. Actual values against the estimates (from 2024-01-01 to now)
   Estimates in document.md: messages about 135,000; real stops about 13,500;
   Sunday shutdown periods about 1,260; issues about 14,200; average uptime about 91%.
   Shutdown period = a down period starting Saturday 23:59:59 (1900-01-01 was a Monday, so % 7 = 5).
   uptime_all_pct: running time / all time, over every line's periods (the open period counts up to now).
   uptime_without_shutdown_pct: the same, leaving the shutdown periods out of the total time.
   A stop already down at the Saturday shutdown stays down until Monday; its Sunday hours still count
   as down time in both, so both figures are slightly low */
WITH periods AS
(
    SELECT ev.is_running,
           CASE WHEN ev.is_running = 0
                 AND CAST(ev.downtime_start AS TIME(3)) = '23:59:59'
                 AND DATEDIFF(DAY, '1900-01-01', ev.downtime_start) % 7 = 5
                THEN 1 ELSE 0 END                                                   AS is_shutdown,
           DATEDIFF_BIG(SECOND, ev.downtime_start, ISNULL(ev.downtime_end, @now))   AS seconds
    FROM dbo.downtime_events AS ev
)
SELECT '2. Actual values' AS part,
       (SELECT COUNT(*) FROM dbo.sensor_messages)                              AS messages,
       SUM(CASE WHEN is_running = 0 AND is_shutdown = 0 THEN 1 ELSE 0 END)     AS real_stops,
       SUM(is_shutdown)                                                        AS shutdown_periods,
       (SELECT COUNT(*) FROM dbo.downtime_issues)                              AS issues,
       CAST(100.0 * SUM(CASE WHEN is_running = 1 THEN seconds ELSE 0 END)
            / SUM(seconds) AS DECIMAL(5, 2))                                   AS uptime_all_pct,
       CAST(100.0 * SUM(CASE WHEN is_running = 1 THEN seconds ELSE 0 END)
            / SUM(CASE WHEN is_shutdown = 0 THEN seconds ELSE 0 END) AS DECIMAL(5, 2)) AS uptime_without_shutdown_pct
FROM periods;

/* 3. SQL Agent job run times since @since
   @since is local time (the job history uses the server's local time). Set to the last regeneration's
   job start (2026-11-05 20:41), so the runs before Fix A and the regeneration are left out.
   run_duration is stored as an HHMMSS number (318 = 3 min 18 s); step_id 0 is the whole job's outcome */
DECLARE @since DATETIME = '2026-11-05 20:41:00';

WITH runs AS
(
    SELECT msdb.dbo.agent_datetime(h.run_date, h.run_time)                                    AS started,
           h.run_duration / 10000 * 3600 + h.run_duration / 100 % 100 * 60 + h.run_duration % 100 AS seconds,
           h.run_status                                                                       -- 1 = succeeded
    FROM msdb.dbo.sysjobhistory AS h
    INNER JOIN msdb.dbo.sysjobs AS j
        ON j.job_id = h.job_id
    WHERE j.name = N'ShopfloorDB - compute downtime events'
      AND h.step_id = 0
)
SELECT '3. Job runs' AS part,
       COUNT(*)                                                   AS runs,
       MIN(started)                                               AS first_run,
       MAX(started)                                               AS last_run,
       (SELECT TOP (1) r2.seconds FROM runs AS r2
        WHERE r2.started >= @since ORDER BY r2.started)           AS first_run_seconds,  -- the large first run
       CAST(AVG(seconds * 1.0) AS DECIMAL(6, 2))                  AS avg_seconds,
       MAX(seconds)                                               AS max_seconds,
       SUM(CASE WHEN run_status <> 1 THEN 1 ELSE 0 END)           AS failed_runs         -- expected 0
FROM runs
WHERE started >= @since;

/* 4. Speed of the two queries accepted as speed risks
   Copies of the queries in the Jython modules: keep them in step with sensors.py and operators.py.
   SET STATISTICS TIME ON writes, for each query, "SQL Server parse and compile time" and
   "SQL Server Execution Times" (CPU time and elapsed time, in ms) to the Messages tab.
   Both have OPTION (RECOMPILE), so the compile time is paid on every run, as in the simulator */
DECLARE @batch_rows     INT = 500;  -- simulator.settings.OPERATOR_BATCH_ROWS
DECLARE @after_event_id INT = 0;    -- the first batch of each tick
DECLARE @lookback_hours INT = 24;   -- simulator.settings.OPERATOR_LOOKBACK_HOURS

SET STATISTICS TIME ON;

-- 4a. LINE_STATES_QUERY (sensors.py), run once per message window: expected 10 rows
WITH line_messages AS
(
    SELECT map.line_id, msg.message_id, msg.message_date, msg.is_running
    FROM dbo.sensor_line_mapping AS map
    INNER JOIN dbo.sensor_messages AS msg
        ON  msg.sensor_id = map.sensor_id
        AND msg.message_date >= map.effective_start
        AND (map.effective_end IS NULL OR msg.message_date < map.effective_end)
)
SELECT '4a. LINE_STATES_QUERY' AS part,
       l.line_id,
       CONVERT(VARCHAR(23), last_msg.message_date, 121)    AS last_date,
       last_msg.is_running                                 AS last_state,
       CONVERT(VARCHAR(23), state_first.message_date, 121) AS state_start
FROM dbo.lines AS l
OUTER APPLY (SELECT TOP (1) lm.message_date, lm.is_running
             FROM line_messages AS lm
             WHERE lm.line_id = l.line_id
             ORDER BY lm.message_date DESC, lm.message_id DESC) AS last_msg
OUTER APPLY (SELECT TOP (1) lm.message_date
             FROM line_messages AS lm
             WHERE lm.line_id = l.line_id
               AND lm.is_running <> last_msg.is_running
             ORDER BY lm.message_date DESC) AS last_change
OUTER APPLY (SELECT TOP (1) lm.message_date
             FROM line_messages AS lm
             WHERE lm.line_id = l.line_id
               AND lm.message_date > ISNULL(last_change.message_date, '0001-01-01')
             ORDER BY lm.message_date) AS state_first
WHERE EXISTS (SELECT 1 FROM dbo.sensor_line_mapping AS map WHERE map.line_id = l.line_id)
OPTION (RECOMPILE);

-- 4b. STOPS_QUERY (operators.py), the first issue batch of a tick: unfinished stops, up to 500 rows
SELECT TOP (@batch_rows) '4b. STOPS_QUERY' AS part,
       ev.event_id,
       CONVERT(VARCHAR(23), ev.downtime_start, 121) AS downtime_start,
       CONVERT(VARCHAR(23), ev.downtime_end, 121)   AS downtime_end
FROM dbo.downtime_events AS ev
OUTER APPLY (SELECT COUNT(*)                                            AS issue_count,
                    SUM(CASE WHEN i.fixed_at IS NULL THEN 1 ELSE 0 END) AS open_count
             FROM dbo.downtime_issues AS i
             WHERE i.event_id = ev.event_id) AS iss
WHERE ev.is_running = 0
  AND ev.event_id > @after_event_id
  AND NOT (CAST(ev.downtime_start AS TIME(3)) = '23:59:59'
           AND DATEDIFF(DAY, '1900-01-01', ev.downtime_start) % 7 = 5)
  AND (   iss.issue_count = 0
       OR iss.open_count > 0
       OR ev.downtime_end IS NULL
       OR ev.downtime_end >= DATEADD(HOUR, -@lookback_hours, @now))
ORDER BY ev.event_id
OPTION (RECOMPILE);

SET STATISTICS TIME OFF;
GO
