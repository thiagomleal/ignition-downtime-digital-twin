/*
    check_reset_simulator_data.sql
    Read-only check after maintenance\reset_simulator_data.sql (@commit = 1), before enabling the timer.
    Confirms the three simulated tables are empty, their IDENTITY counters restart at 1,
    the SQL Agent job is still disabled, and the kept tables were not touched.
    Changes nothing. Run in SSMS.
    Expected values are in the comments; first verified 2026-11-05.
*/

USE ShopfloorDB;
GO

SELECT
    -- 1. Simulated tables: expected 0 / 0 / 0 (only while the timer is still disabled)
    (SELECT COUNT(*) FROM dbo.sensor_messages)        AS sensor_messages_rows,   -- expected 0
    (SELECT COUNT(*) FROM dbo.downtime_events)        AS downtime_events_rows,   -- expected 0
    (SELECT COUNT(*) FROM dbo.downtime_issues)        AS downtime_issues_rows,   -- expected 0

    -- 2. IDENTITY counters: 0 means the next row gets ID 1
    IDENT_CURRENT('dbo.sensor_messages')              AS sensor_messages_ident,  -- expected 0
    IDENT_CURRENT('dbo.downtime_events')              AS downtime_events_ident,  -- expected 0
    IDENT_CURRENT('dbo.downtime_issues')              AS downtime_issues_ident,  -- expected 0

    -- 3. SQL Agent job: must stay disabled until "History complete" appears in the Gateway log
    (SELECT enabled FROM msdb.dbo.sysjobs
     WHERE name = N'ShopfloorDB - compute downtime events') AS job_enabled,      -- expected 0 (NULL = job name not found)

    -- 4. Kept tables: the reset must not delete them, so they still have rows
    (SELECT COUNT(*) FROM dbo.lines)                  AS lines_rows,             -- expected 10
    (SELECT COUNT(*) FROM dbo.sensor_line_mapping)    AS mapping_rows,           -- still has rows (11 on 2026-11-05)
    (SELECT COUNT(*) FROM dbo.people)                 AS people_rows,            -- still has rows (15 on 2026-11-05)
    (SELECT COUNT(*) FROM dbo.downtime_reasons)       AS reasons_rows;           -- still has rows (13 on 2026-11-05)
GO
