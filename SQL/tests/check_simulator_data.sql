/*
    check_simulator_data.sql
    task-011: checks that the data written by the simulator (sensor_messages, downtime_issues)
    and by sp_compute_downtime_events (downtime_events) follows the design rules.
    Read-only: only SELECT statements, nothing is changed. Safe to run at any time, as often as needed.
    Each check returns one grid, named in its check_name column. Compare each grid with the
    "Expected" comment above it.
    Weekdays use a day count from 1900-01-01, which was a Monday: % 7 = 5 is Saturday, 6 is Sunday
    (independent of SET DATEFIRST and the server language).
    Run in SSMS with any login that can read ShopfloorDB.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;  -- keeps the Messages tab readable

/* 1. Totals
   Expected: first_message 2024-01-01 00:00:00.000, last_message within the last 2 hours (UTC),
   and growing counts when run again later */
SELECT '1. Totals' AS check_name,
       (SELECT COUNT(*) FROM dbo.sensor_messages)          AS messages,
       (SELECT COUNT(*) FROM dbo.downtime_events)          AS periods,
       (SELECT COUNT(*) FROM dbo.downtime_issues)          AS issues,
       (SELECT MIN(message_date) FROM dbo.sensor_messages) AS first_message,
       (SELECT MAX(message_date) FROM dbo.sensor_messages) AS last_message,
       SYSUTCDATETIME()                                    AS now_utc;

/* 2. No messages on Sundays
   Expected: 0 */
SELECT '2. Sunday messages' AS check_name,
       COUNT(*) AS sunday_messages
FROM dbo.sensor_messages
WHERE DATEDIFF(DAY, '1900-01-01', message_date) % 7 = 6;

/* 3. Each line's periods join up: every period starts exactly where the previous one ended
   (no gap, no overlap), and only the last period of a line can be open.
   Expected: no rows */
WITH ordered AS
(
    SELECT event_id, line_id, downtime_start, downtime_end,
           LAG(downtime_end) OVER (PARTITION BY line_id ORDER BY downtime_start) AS previous_end,
           ROW_NUMBER()      OVER (PARTITION BY line_id ORDER BY downtime_start) AS position
    FROM dbo.downtime_events
)
SELECT TOP (50) '3. Periods that do not join up' AS check_name,
       event_id, line_id, previous_end, downtime_start, downtime_end
FROM ordered
WHERE position > 1
  AND (previous_end IS NULL                 -- the previous period is still open
       OR previous_end <> downtime_start)   -- gap or overlap
ORDER BY line_id, downtime_start;

/* 4. No two periods in a row with the same state (a period closes only on a real change)
   Expected: no rows */
WITH ordered AS
(
    SELECT event_id, line_id, downtime_start, is_running,
           LAG(is_running) OVER (PARTITION BY line_id ORDER BY downtime_start) AS previous_state
    FROM dbo.downtime_events
)
SELECT TOP (50) '4. Same state twice in a row' AS check_name,
       event_id, line_id, downtime_start, previous_state, is_running
FROM ordered
WHERE previous_state = is_running            -- NULL for each line's first period, so it is skipped
ORDER BY line_id, downtime_start;

/* 5. Lines
   Expected: 10 rows; open_periods = 1 on every line; first_period 2024-01-01 00:00:00.000
   (Line 10: 2024-01-02 00:00:00.000, its sensor's install date) */
SELECT '5. Lines' AS check_name,
       l.line_id,
       l.line_num,
       COUNT(ev.event_id)                                       AS periods,
       -- ev.event_id IS NOT NULL: a line with no periods gets one empty row from the LEFT JOIN,
       -- whose downtime_end is NULL too; without this test it counted as 1 open period
       SUM(CASE WHEN ev.event_id IS NOT NULL AND ev.downtime_end IS NULL THEN 1 ELSE 0 END) AS open_periods,
       MIN(ev.downtime_start)                                   AS first_period
FROM dbo.lines AS l
LEFT JOIN dbo.downtime_events AS ev                             -- LEFT JOIN keeps a line with no periods
    ON ev.line_id = l.line_id
GROUP BY l.line_id, l.line_num
ORDER BY l.line_id;

/* 6. Every real stop has an issue
   Real stop = down period, not the Saturday 23:59:59 shutdown, started more than 30 minutes ago
   (the issue is logged 1 to 7 minutes after the start, and the job and the simulator need a few minutes).
   On a Sunday, a stop started late on Saturday is logged on Monday, so it can appear here until then.
   Expected: no rows */
SELECT TOP (50) '6. Stops without an issue' AS check_name,
       ev.event_id, ev.line_id, ev.downtime_start, ev.downtime_end
FROM dbo.downtime_events AS ev
WHERE ev.is_running = 0
  AND NOT (CAST(ev.downtime_start AS TIME(3)) = '23:59:59'
           AND DATEDIFF(DAY, '1900-01-01', ev.downtime_start) % 7 = 5)
  AND ev.downtime_start < DATEADD(MINUTE, -30, SYSUTCDATETIME())
  AND NOT EXISTS (SELECT 1 FROM dbo.downtime_issues AS i WHERE i.event_id = ev.event_id)
ORDER BY ev.downtime_start;

/* 7. Responsible people: everyone with issues, with role and active flag
   Expected: only active Technicians (Karen Doyle and Leo Martins), with similar issue counts */
SELECT '7. Responsible people' AS check_name,
       p.person_id,
       p.first_name + ' ' + p.last_name AS person,
       r.role_name,
       p.active_flag,
       COUNT(*)                         AS issues
FROM dbo.downtime_issues AS i
INNER JOIN dbo.people AS p ON p.person_id = i.person_id
INNER JOIN dbo.roles  AS r ON r.role_id = p.role_id
GROUP BY p.person_id, p.first_name, p.last_name, r.role_name, p.active_flag
ORDER BY p.person_id;

/* 8. Issues per stop
   Expected: 1 issue about 95%, 2 issues about 4.5%, 3 issues about 0.5%; nothing above 3 */
WITH per_stop AS
(
    SELECT event_id, COUNT(*) AS issue_count
    FROM dbo.downtime_issues
    GROUP BY event_id
)
SELECT '8. Issues per stop' AS check_name,
       issue_count,
       COUNT(*)                                                 AS stops,
       CAST(100.0 * COUNT(*) / SUM(COUNT(*)) OVER () AS DECIMAL(5,2)) AS percent_of_stops
FROM per_stop
GROUP BY issue_count
ORDER BY issue_count;

/* 9. Closed issues are complete and in order
   Expected: 0 and 0 (the CHECK constraints of 008 should already make this impossible) */
-- ISNULL(..., 0): SUM over no rows returns NULL, so an empty downtime_issues showed NULL instead of 0
SELECT '9. Closed issues' AS check_name,
       ISNULL(SUM(CASE WHEN fixed_at IS NOT NULL
                        AND (response_started IS NULL OR reason_id IS NULL) THEN 1 ELSE 0 END), 0) AS closed_without_details,
       ISNULL(SUM(CASE WHEN fixed_at < response_started THEN 1 ELSE 0 END), 0)                     AS fixed_before_response
FROM dbo.downtime_issues;

/* 10. Unmapped sensors: one message a day at 12:00:00 UTC, always running, never on Sunday
   Expected per sensor: first_message on its start date at 12:00 (2401013: 2025-06-16, a Monday;
   2607011: 2026-07-01), sunday_messages 0, not_at_noon 0, not_running 0,
   messages = days_without_sunday (up to today, counting today only after 12:00 UTC) */
WITH unmapped AS
(
    SELECT sensor_id, CAST(start_date AS DATETIME2(3)) AS start_date
    FROM (VALUES (2401013, '2025-06-16'), (2607011, '2026-07-01')) AS s (sensor_id, start_date)
),
expected AS
(
    -- Days from the start date up to the last 12:00 that has passed, minus the Sundays among them
    SELECT u.sensor_id, u.start_date,
           d.days_total,
           d.days_total - (d.days_total + DATEDIFF(DAY, '1900-01-01', u.start_date) % 7) / 7 AS days_without_sunday
    FROM unmapped AS u
    CROSS APPLY (SELECT DATEDIFF(DAY, u.start_date, DATEADD(HOUR, -12, SYSUTCDATETIME())) + 1 AS days_total) AS d
)
SELECT '10. Unmapped sensors' AS check_name,
       e.sensor_id,
       COUNT(m.message_id)                                                                  AS messages,
       e.days_without_sunday,
       MIN(m.message_date)                                                                  AS first_message,
       MAX(m.message_date)                                                                  AS last_message,
       SUM(CASE WHEN DATEDIFF(DAY, '1900-01-01', m.message_date) % 7 = 6 THEN 1 ELSE 0 END) AS sunday_messages,
       SUM(CASE WHEN CAST(m.message_date AS TIME(3)) <> '12:00:00' THEN 1 ELSE 0 END)       AS not_at_noon,
       SUM(CASE WHEN m.is_running = 0 THEN 1 ELSE 0 END)                                    AS not_running
FROM expected AS e
LEFT JOIN dbo.sensor_messages AS m
    ON  m.sensor_id = e.sensor_id
    AND m.message_date >= e.start_date      -- 2401013's earlier messages belong to Line 3
GROUP BY e.sensor_id, e.days_without_sunday
ORDER BY e.sensor_id;
GO
