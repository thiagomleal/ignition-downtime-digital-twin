/*
    010_downtime_filter_exclusions.sql
    Creates dbo.downtime_filter_exclusions: one row per exclusion (a line left out of the report
    for a time range) in a saved filter set. The period is in dbo.downtime_filters, linked by filter_id.
    A filter can be saved with no exclusions (period only).
    Rows are never changed: export always creates a new filter, and a soft-deleted filter keeps its rows.
    Rules the table does not enforce (kept by the Perspective save query and the report):
    - No overlapping exclusions for the same line in the same filter. A CHECK cannot compare rows,
      so the save query rejects an overlap before inserting.
    - An exclusion may reach outside the filter's period; the report counts only the part inside
      the period and warns the user that the exclusion was cut.
    Needs dbo.lines and dbo.downtime_filters (run 001 and 009 first).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.downtime_filter_exclusions', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.downtime_filter_exclusions already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.downtime_filter_exclusions
    (
        exclusion_id    INT IDENTITY(1,1)    NOT NULL,  -- assigned automatically
        filter_id       INT                  NOT NULL,  -- saved filter this exclusion belongs to (dbo.downtime_filters)
        line_id         SMALLINT             NOT NULL,  -- line left out of the report (dbo.lines)
        exclusion_start DATETIME2(3)         NOT NULL,  -- UTC; start of the excluded range
        exclusion_end   DATETIME2(3)         NOT NULL,  -- UTC; end of the excluded range

        CONSTRAINT PK_downtime_filter_exclusions         PRIMARY KEY (exclusion_id),
        CONSTRAINT FK_downtime_filter_exclusions_filters FOREIGN KEY (filter_id) REFERENCES dbo.downtime_filters (filter_id),
        CONSTRAINT FK_downtime_filter_exclusions_lines   FOREIGN KEY (line_id)   REFERENCES dbo.lines (line_id),
        CONSTRAINT CK_downtime_filter_exclusions_end_after_start
            CHECK (exclusion_end > exclusion_start),       -- cannot end before it starts
        CONSTRAINT CK_downtime_filter_exclusions_start_min
            CHECK (exclusion_start >= '2024-01-01')        -- catches junk dates such as 1900-01-01
    );

    -- Covers the foreign key and the import: "all exclusions of filter X"
    CREATE NONCLUSTERED INDEX IX_downtime_filter_exclusions_filter_id
        ON dbo.downtime_filter_exclusions (filter_id);

    PRINT 'dbo.downtime_filter_exclusions created';
END
GO
