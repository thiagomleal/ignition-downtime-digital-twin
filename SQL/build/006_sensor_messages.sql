/*
    006_sensor_messages.sql
    Creates dbo.sensor_messages: raw sensor readings inserted by the Ignition gateway script.
    Includes repeated "no change" messages (heartbeats). If two messages for a sensor ever share
    the same time, the highest message_id wins.
    Rows are never edited or deleted; this is the largest table in the database.
    No FK to dbo.sensor_line_mapping on purpose: readings from unmapped sensors are kept
    so the pipeline can notice and log them.
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.sensor_messages', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.sensor_messages already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.sensor_messages
    (
        message_id   BIGINT IDENTITY(1,1) NOT NULL,  -- assigned automatically; BIGINT because this table grows fastest
        sensor_id    INT                  NOT NULL,  -- up to 7 digits
        message_date DATETIME2(3)         NOT NULL,  -- UTC; when the sensor took the reading (no default: must come from the sensor)
        insert_date  DATETIME2(3)         NOT NULL
            CONSTRAINT DF_sensor_messages_insert_date DEFAULT (SYSUTCDATETIME()), -- UTC; when the row reached the database
        is_running   BIT                  NOT NULL,  -- 1 = running, 0 = down

        CONSTRAINT PK_sensor_messages PRIMARY KEY (message_id),
        CONSTRAINT CK_sensor_messages_sensor_id
            CHECK (sensor_id BETWEEN 1 AND 9999999)  -- up to 7 digits
    );

    -- Lookup used by sp_compute_downtime_events: "messages for this sensor after its line's last event"
    -- message_id (the clustered key) is carried by every nonclustered index automatically,
    -- so the "highest message_id wins" tie-break is covered too
    CREATE NONCLUSTERED INDEX IX_sensor_messages_sensor_date
        ON dbo.sensor_messages (sensor_id, message_date)
        INCLUDE (is_running);

    PRINT 'dbo.sensor_messages created';
END
GO
