/*
    005_sensor_line_mapping.sql
    Creates dbo.sensor_line_mapping: which sensor belongs to which line, and from when to when.
    effective_end NULL = current assignment; a date = past assignment (sensor replaced or moved).
    Rules: one current sensor per line, one current line per sensor.
    Overlapping past ranges are blocked by the trigger in 014_trg_sensor_line_mapping_no_overlap.sql.
    Needs dbo.lines (run 001_lines.sql first).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.sensor_line_mapping', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.sensor_line_mapping already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.sensor_line_mapping
    (
        id              INT IDENTITY(1,1) NOT NULL,  -- assigned automatically: 1, 2, 3...
        sensor_id       INT               NOT NULL,  -- 7-digit sensor number
        line_id         SMALLINT          NOT NULL,  -- system line (dbo.lines)
        effective_start DATETIME2(3)      NOT NULL
            CONSTRAINT DF_sensor_line_mapping_effective_start DEFAULT (SYSUTCDATETIME()), -- UTC; live assignments only, historical rows must give the real date
        effective_end   DATETIME2(3)      NULL,      -- UTC; NULL = current assignment

        CONSTRAINT PK_sensor_line_mapping        PRIMARY KEY (id),
        CONSTRAINT FK_sensor_line_mapping_lines  FOREIGN KEY (line_id) REFERENCES dbo.lines (line_id),
        CONSTRAINT CK_sensor_line_mapping_sensor_id
            CHECK (sensor_id BETWEEN 1 AND 9999999),                   -- up to 7 digits
        CONSTRAINT CK_sensor_line_mapping_dates
            CHECK (effective_end IS NULL OR effective_end > effective_start) -- cannot end before it starts
    );

    -- Lookup used by sp_compute_downtime_events: "this sensor at this time -> which line?"
    -- INCLUDE keeps effective_end and line_id in the index, so the table is not touched
    CREATE NONCLUSTERED INDEX IX_sensor_line_mapping_sensor
        ON dbo.sensor_line_mapping (sensor_id, effective_start)
        INCLUDE (effective_end, line_id);

    -- Foreign keys are not indexed automatically; covers current and past rows
    CREATE NONCLUSTERED INDEX IX_sensor_line_mapping_line_id
        ON dbo.sensor_line_mapping (line_id);

    -- Filtered unique indexes: the rule only applies to rows WHERE effective_end IS NULL
    CREATE UNIQUE NONCLUSTERED INDEX UQ_sensor_line_mapping_current_sensor
        ON dbo.sensor_line_mapping (sensor_id)
        WHERE effective_end IS NULL;   -- one current line per sensor

    CREATE UNIQUE NONCLUSTERED INDEX UQ_sensor_line_mapping_current_line
        ON dbo.sensor_line_mapping (line_id)
        WHERE effective_end IS NULL;   -- one current sensor per line

    PRINT 'dbo.sensor_line_mapping created';
END
GO
