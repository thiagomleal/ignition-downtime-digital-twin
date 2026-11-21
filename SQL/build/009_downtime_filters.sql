/*
    009_downtime_filters.sql
    Creates dbo.downtime_filters: one row per named filter set saved from the report's exclusion tool.
    A filter set is the period + the exclusions together; the exclusion rows are in
    dbo.downtime_filter_exclusions (next script), linked by filter_id.
    The report buttons (Last 24 Hours / 7 Days / 30 Days) only fill the start and end fields
    (e.g. start = now - 24h, end = now); the saved row always stores the actual dates.
    Export always creates a new row (never overwrites). Delete is a soft delete: active_flag = 0,
    with deleted_by and deleted_at; the row is kept.
    Needs dbo.people (run 003 first).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.downtime_filters', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.downtime_filters already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.downtime_filters
    (
        filter_id    INT IDENTITY(1,1)    NOT NULL,  -- assigned automatically; referenced by downtime_filter_exclusions
        filter_name  NVARCHAR(100)        NOT NULL,  -- name the user gives the filter; shown in the import picker
        created_by   INT                  NOT NULL,  -- person who saved it (dbo.people)
        created_at   DATETIME2(3)         NOT NULL
            CONSTRAINT DF_downtime_filters_created_at DEFAULT (SYSUTCDATETIME()), -- UTC; when it was saved
        period_start DATETIME2(3)         NOT NULL,  -- UTC; report period start
        period_end   DATETIME2(3)         NOT NULL,  -- UTC; report period end
        active_flag  BIT                  NOT NULL
            CONSTRAINT DF_downtime_filters_active_flag DEFAULT (1),               -- 0 = deleted (soft delete)
        deleted_by   INT                  NULL,      -- person who deleted it (dbo.people); NULL while active
        deleted_at   DATETIME2(3)         NULL,      -- UTC; when it was deleted; NULL while active

        CONSTRAINT PK_downtime_filters            PRIMARY KEY (filter_id),
        CONSTRAINT FK_downtime_filters_created_by FOREIGN KEY (created_by) REFERENCES dbo.people (person_id),
        CONSTRAINT FK_downtime_filters_deleted_by FOREIGN KEY (deleted_by) REFERENCES dbo.people (person_id),
        CONSTRAINT CK_downtime_filters_end_after_start
            CHECK (period_end > period_start),         -- cannot end before it starts
        CONSTRAINT CK_downtime_filters_period_start_min
            CHECK (period_start >= '2024-01-01'),      -- catches junk dates such as 1900-01-01
        -- active: no delete data; deleted: who and when are both required
        CONSTRAINT CK_downtime_filters_soft_delete
            CHECK (   (active_flag = 1 AND deleted_by IS NULL     AND deleted_at IS NULL)
                   OR (active_flag = 0 AND deleted_by IS NOT NULL AND deleted_at IS NOT NULL) )
    );

    -- Filtered unique index: no two ACTIVE filters can share a name;
    -- a deleted filter's name can be used again
    CREATE UNIQUE NONCLUSTERED INDEX UQ_downtime_filters_active_name
        ON dbo.downtime_filters (filter_name)
        WHERE active_flag = 1;

    PRINT 'dbo.downtime_filters created';
END
GO
