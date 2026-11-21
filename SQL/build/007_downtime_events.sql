/*
    007_downtime_events.sql
    Creates dbo.downtime_events: one row per period of a line, running or down.
    Filled by sp_compute_downtime_events from dbo.sensor_messages; read by the report.
    downtime_end NULL = open period. Each line's open period marks where processing stopped,
    so there is at most one open period per line.
    No FK to dbo.sensor_messages on purpose: old messages can be archived later without being blocked.
    Needs dbo.lines (run 001_lines.sql first).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.downtime_events', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.downtime_events already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.downtime_events
    (
        event_id         BIGINT IDENTITY(1,1) NOT NULL,  -- assigned automatically; referenced by downtime_issues
        line_id          SMALLINT             NOT NULL,  -- system line (dbo.lines)
        is_running       BIT                  NOT NULL,  -- 1 = running period, 0 = down period
        downtime_start   DATETIME2(3)         NOT NULL,  -- UTC; when the period started
        downtime_end     DATETIME2(3)         NULL,      -- UTC; NULL = open period
        -- Calculated by SQL Server from start and end, so it can never disagree with them;
        -- NULL while the period is open. PERSISTED = stored, not recalculated on every read.
        -- Counted in seconds (error under 1 second per period); MINUTE would count minute
        -- boundaries crossed, not time passed, so it could be off by almost a full minute
        duration_min     AS CAST(DATEDIFF(SECOND, downtime_start, downtime_end) / 60.0
                                 AS DECIMAL(10,2)) PERSISTED,
        start_message_id BIGINT               NOT NULL,  -- sensor_messages.message_id that started the period
        updated_at       DATETIME2(3)         NOT NULL
            CONSTRAINT DF_downtime_events_updated_at DEFAULT (SYSUTCDATETIME()), -- UTC; last time the row was written

        CONSTRAINT PK_downtime_events        PRIMARY KEY (event_id),
        CONSTRAINT FK_downtime_events_lines  FOREIGN KEY (line_id) REFERENCES dbo.lines (line_id),
        CONSTRAINT CK_downtime_events_end_after_start
            CHECK (downtime_end IS NULL OR downtime_end > downtime_start), -- cannot end before it starts
        CONSTRAINT CK_downtime_events_start_message_id
            CHECK (start_message_id > 0),                -- message IDs start at 1
        CONSTRAINT CK_downtime_events_start_min
            CHECK (downtime_start >= '2024-01-01')       -- catches junk dates such as 1900-01-01
    );

    -- A line cannot have two periods starting at the same moment.
    -- Also the lookup used by the procedure and the report: "periods of this line by time"
    -- (it starts with line_id, so it covers the foreign key too)
    CREATE UNIQUE NONCLUSTERED INDEX UQ_downtime_events_line_start
        ON dbo.downtime_events (line_id, downtime_start);

    -- Filtered unique index: the rule only applies to rows WHERE downtime_end IS NULL
    CREATE UNIQUE NONCLUSTERED INDEX UQ_downtime_events_open_per_line
        ON dbo.downtime_events (line_id)
        WHERE downtime_end IS NULL;   -- at most one open period per line

    PRINT 'dbo.downtime_events created';
END
GO
