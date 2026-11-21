/*
    018_v_unmapped_sensor_messages.sql
    Creates dbo.v_unmapped_sensor_messages: every sensor message for which no sensor-to-line mapping
    covers that moment. sp_compute_downtime_events (012) ignores these messages, so they never become
    downtime periods; this view makes them visible instead of silently dropped (decided 2026-10-30:
    a view, no log table; the raw rows stay in dbo.sensor_messages, so nothing is logged twice and
    nothing goes stale).
    Mapping rule, the same as 012:
    - effective_start is included, effective_end is excluded: at a sensor swap, that moment belongs
      to the new sensor, so the old sensor's message at exactly effective_end is unmapped.
    - effective_end NULL = the current mapping, no end.
    Columns: message_id, sensor_id, message_date, insert_date, is_running (as in dbo.sensor_messages).
    No ORDER BY (a view cannot guarantee one): the caller sorts, e.g. ORDER BY message_date DESC,
    and can group by sensor_id for a per-sensor summary.
    Speed: NOT EXISTS uses IX_sensor_line_mapping_sensor (sensor_id, effective_start), so each message
    is one small index lookup; the view still reads every message, so it gets slower as the table grows
    (accepted in the design).
    ignition_user can read it through db_datareader; no grant needed.
    Needs tables 005 and 006.
    Safe to run more than once: CREATE OR ALTER replaces the view; no data is changed by this script.
    Run as an admin login in SSMS (ignition_user cannot create views).
*/

USE ShopfloorDB;
GO

-- Saved with the view when it is created, as for the procedures
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW dbo.v_unmapped_sensor_messages
AS
SELECT msg.message_id,
       msg.sensor_id,
       msg.message_date,
       msg.insert_date,
       msg.is_running
FROM dbo.sensor_messages AS msg
WHERE NOT EXISTS (SELECT 1
                  FROM dbo.sensor_line_mapping AS map
                  WHERE map.sensor_id = msg.sensor_id
                    AND map.effective_start <= msg.message_date
                    AND (map.effective_end IS NULL OR map.effective_end > msg.message_date));
GO

PRINT 'dbo.v_unmapped_sensor_messages created or updated';
GO
