/*
    fingerprint_simulator_data.sql
    task-012: a fingerprint of the simulated data, to prove that an interrupted or repeated run
    gives exactly the same rows as an uninterrupted one (nothing duplicated, missing or changed).
    Read-only: only SELECT statements, nothing is changed. Safe to run at any time.

    How to use: run it and record the values; run it again after the test and compare.
    Same row_count and fingerprint = the same rows, whatever order or IDs they were written with.

    Only data before a fixed cutoff is compared, so both runs cover it completely, whenever they were made.
    fingerprint leaves out the IDs: a rolled-back insert uses up IDENTITY numbers, so after an
    interruption the IDs can shift while the data is identical. fingerprint_with_ids shows whether
    the IDs also matched (expected after an interruption in phase 1; not required).
    Issues match only between regenerations made up to the same moment: their seeds use event_id,
    which shifts when a regeneration reaches a later "now" (known limitation, data_generation_procedure.md
    section 7). Messages and periods always match.
    A fingerprint is the sum of a checksum of each row's columns: any changed, missing or extra row
    changes the sum (a coincidence that hides a difference is possible but extremely unlikely).
    Run in SSMS with any login that can read ShopfloorDB.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;  -- keeps the Messages tab readable

DECLARE @cutoff DATETIME2(3) = '2026-11-04 00:00:00.000';  -- UTC; history before it is complete in every run since 2026-11-05

/* 1 to 3. Row counts and fingerprints, one row per table
   Expected: the same values as the reference run recorded in document.md (task-012) */
SELECT '1. Messages' AS part,                  -- message_date before the cutoff
       COUNT(*)     AS row_count,
       SUM(CAST(BINARY_CHECKSUM(m.sensor_id, m.message_date, m.insert_date, m.is_running) AS BIGINT)) AS fingerprint,
       SUM(CAST(BINARY_CHECKSUM(m.message_id, m.sensor_id, m.message_date) AS BIGINT))              AS fingerprint_with_ids
FROM dbo.sensor_messages AS m
WHERE m.message_date < @cutoff

UNION ALL

SELECT '2. Periods',                           -- periods closed before the cutoff
       COUNT(*),
       SUM(CAST(BINARY_CHECKSUM(ev.line_id, ev.is_running, ev.downtime_start, ev.downtime_end) AS BIGINT)),
       SUM(CAST(BINARY_CHECKSUM(ev.event_id, ev.line_id, ev.downtime_start) AS BIGINT))
FROM dbo.downtime_events AS ev
WHERE ev.downtime_end < @cutoff

UNION ALL

-- Issues of those periods: all are fixed by now (the latest fix is about 2 hours after a stop ends).
-- The stop is identified by its line and start, not its event_id, so the fingerprint does not depend on IDs
SELECT '3. Issues',
       COUNT(*),
       SUM(CAST(BINARY_CHECKSUM(ev.line_id, ev.downtime_start, i.person_id, i.logged_at,
                                i.response_started, i.reason_id, i.fixed_at) AS BIGINT)),
       SUM(CAST(BINARY_CHECKSUM(i.issue_id, i.event_id) AS BIGINT))
FROM dbo.downtime_issues AS i
INNER JOIN dbo.downtime_events AS ev
    ON ev.event_id = i.event_id
WHERE ev.downtime_end < @cutoff;

/* 4. Duplicates, over all rows (not only before the cutoff)
   Expected: 0, 0 and 0 */
SELECT '4. Duplicates' AS part,
       -- The simulator never sends two messages from one sensor at the same time
       (SELECT COUNT(*)
        FROM (SELECT m.sensor_id, m.message_date
              FROM dbo.sensor_messages AS m
              GROUP BY m.sensor_id, m.message_date
              HAVING COUNT(*) > 1) AS d)                    AS duplicate_messages,
       -- Two issues of one stop equal in every column: a copy written twice.
       -- Person and logged time alone are not enough: genuine issues of one stop share them about
       -- 1 time in 14 (2 Technicians x 7 logged minutes; 67 such pairs on 2026-11-05). Once closed,
       -- genuine issues of one stop always differ at least in the reason
       (SELECT COUNT(*)
        FROM (SELECT i.event_id, i.person_id, i.logged_at, i.response_started, i.reason_id, i.fixed_at
              FROM dbo.downtime_issues AS i
              GROUP BY i.event_id, i.person_id, i.logged_at, i.response_started, i.reason_id, i.fixed_at
              HAVING COUNT(*) > 1) AS d)                    AS duplicate_issues,
       -- The plan gives a stop 1 to 3 issues; more means rows were written twice
       (SELECT COUNT(*)
        FROM (SELECT i.event_id
              FROM dbo.downtime_issues AS i
              GROUP BY i.event_id
              HAVING COUNT(*) > 3) AS d)                    AS stops_over_3_issues;
GO
