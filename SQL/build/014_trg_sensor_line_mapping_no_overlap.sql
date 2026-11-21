/*
    014_trg_sensor_line_mapping_no_overlap.sql
    Creates dbo.trg_sensor_line_mapping_no_overlap on dbo.sensor_line_mapping.
    Blocks any insert or update that would leave two rows with overlapping time ranges and:
    - the same line_id: two sensors on one line at the same time, or
    - the same sensor_id: one sensor on two lines (or the same assignment twice) at the same time.
    The filtered unique indexes of 005 only cover current rows (effective_end NULL); this trigger
    also covers past ranges. A CHECK cannot do it, because it cannot compare a row with other rows.
    Ranges include the start and exclude the end, as in the rest of the project: a range ending exactly
    when another starts does not overlap it (e.g. sensor 2401013 -> 2506161 on line 3 at 2025-06-16).
    effective_end NULL = current, treated as "until further notice".
    Gaps (a line with no sensor for a while) are allowed on purpose, e.g. a sensor out for repair.
    On an overlap: THROW error 50001, naming both rows. The trigger runs inside the caller's transaction,
    so the whole statement is undone. Nothing is logged here: a log row written in a trigger would be
    rolled back too; the calling procedure logs the error (rule in "Rules for logging failures").
    Needs table 005.
    Safe to run more than once: CREATE OR ALTER replaces the trigger; no data is changed by this script.
    Run as an admin login in SSMS (ignition_user cannot create triggers).
*/

USE ShopfloorDB;
GO

-- Saved with the trigger when it is created, as in 012
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER TRIGGER dbo.trg_sensor_line_mapping_no_overlap
ON dbo.sensor_line_mapping
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;  -- no "rows affected" messages from the trigger

    -- An UPDATE that matched no rows still fires the trigger, with nothing to check
    IF NOT EXISTS (SELECT 1 FROM inserted)
        RETURN;

    DECLARE @open_end DATETIME2(3) = '9999-12-31 23:59:59.999';  -- stands for effective_end NULL
    DECLARE @message  NVARCHAR(2048);

    -- inserted holds the new or changed rows. After the statement, the table already contains them,
    -- so two new rows that overlap each other are found too. m.id <> i.id skips the row itself.
    -- Two ranges overlap when each one starts before the other one ends.
    SELECT TOP (1)
           @message = CONCAT(
               CASE WHEN m.line_id = i.line_id AND m.sensor_id = i.sensor_id
                         THEN N'The same sensor and line assignment twice at the same time. '
                    WHEN m.line_id = i.line_id
                         THEN N'Two sensors on one line at the same time. '
                    ELSE N'One sensor on two lines at the same time. ' END,
               N'Row ', i.id, N' (sensor ', i.sensor_id, N', line ', i.line_id, N', ',
               CONVERT(VARCHAR(23), i.effective_start, 121), N' to ',
               ISNULL(CONVERT(VARCHAR(23), i.effective_end, 121), N'current'),
               N') overlaps row ', m.id, N' (sensor ', m.sensor_id, N', line ', m.line_id, N', ',
               CONVERT(VARCHAR(23), m.effective_start, 121), N' to ',
               ISNULL(CONVERT(VARCHAR(23), m.effective_end, 121), N'current'), N').')
    FROM inserted AS i
    INNER JOIN dbo.sensor_line_mapping AS m
        ON  m.id <> i.id
        AND (m.line_id = i.line_id OR m.sensor_id = i.sensor_id)
        AND m.effective_start < ISNULL(i.effective_end, @open_end)
        AND i.effective_start < ISNULL(m.effective_end, @open_end)
    ORDER BY i.id, m.id;

    IF @message IS NOT NULL
        THROW 50001, @message, 1;  -- ends the trigger with an error: the statement is undone
END
GO

PRINT 'dbo.trg_sensor_line_mapping_no_overlap created or replaced';
GO
