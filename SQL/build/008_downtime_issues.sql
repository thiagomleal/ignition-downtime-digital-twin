/*
    008_downtime_issues.sql
    Creates dbo.downtime_issues: one row per cause logged by a person against a downtime period.
    A downtime can have several causes, so one event can have several issues.
    A row is created only when the responsible person logs the issue against the event (never
    assumed from the downtime itself; some downtimes are planned maintenance).
    Required when logged: the event and the responsible person. The response time, the reason
    (unknown while troubleshooting) and the fix time are filled in later; an issue cannot be
    closed (fixed_at filled) without a response time and a reason.
    fixed_at NULL = open issue.
    Issues must only point at down periods (is_running = 0). A CHECK cannot look into another
    table, so the gateway script and the Perspective form must make sure of this.
    Needs dbo.downtime_events, dbo.downtime_reasons and dbo.people (run 003, 004 and 007 first).
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.downtime_issues', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.downtime_issues already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.downtime_issues
    (
        issue_id         INT IDENTITY(1,1)    NOT NULL,  -- assigned automatically
        event_id         BIGINT               NOT NULL,  -- downtime period this cause belongs to (dbo.downtime_events)
        person_id        INT                  NOT NULL,  -- person responsible for the fix (dbo.people)
        logged_at        DATETIME2(3)         NOT NULL
            CONSTRAINT DF_downtime_issues_logged_at DEFAULT (SYSUTCDATETIME()),  -- UTC; when the issue was logged
        response_started DATETIME2(3)         NULL,      -- UTC; NULL until the response starts
        reason_id        SMALLINT             NULL,      -- cause (dbo.downtime_reasons); NULL while troubleshooting
        fixed_at         DATETIME2(3)         NULL,      -- UTC; NULL = open issue
        updated_at       DATETIME2(3)         NOT NULL
            CONSTRAINT DF_downtime_issues_updated_at DEFAULT (SYSUTCDATETIME()), -- UTC; last time the row was written

        CONSTRAINT PK_downtime_issues         PRIMARY KEY (issue_id),
        CONSTRAINT FK_downtime_issues_events  FOREIGN KEY (event_id)  REFERENCES dbo.downtime_events (event_id),
        CONSTRAINT FK_downtime_issues_reasons FOREIGN KEY (reason_id) REFERENCES dbo.downtime_reasons (reason_id),
        CONSTRAINT FK_downtime_issues_people  FOREIGN KEY (person_id) REFERENCES dbo.people (person_id),
        -- A CHECK only rejects a row when it is false; a comparison with NULL is unknown, so
        -- these rules apply only once the columns are filled
        CONSTRAINT CK_downtime_issues_fixed_after_response
            CHECK (fixed_at IS NULL OR fixed_at >= response_started), -- cannot be fixed before the response started
        CONSTRAINT CK_downtime_issues_fixed_requires_details
            CHECK (fixed_at IS NULL OR (response_started IS NOT NULL AND reason_id IS NOT NULL)), -- closing needs a response time and a reason
        CONSTRAINT CK_downtime_issues_response_min
            CHECK (response_started >= '2024-01-01')                  -- catches junk dates such as 1900-01-01
    );

    -- Not unique: one downtime can have several causes.
    -- Covers the foreign key and the downtime log join (events + issues).
    CREATE NONCLUSTERED INDEX IX_downtime_issues_event_id
        ON dbo.downtime_issues (event_id);

    -- Filtered index: only open issues are stored in it, so it stays small.
    -- Used to find issues open too long (oldest logged_at first).
    CREATE NONCLUSTERED INDEX IX_downtime_issues_open
        ON dbo.downtime_issues (logged_at)
        INCLUDE (event_id)
        WHERE fixed_at IS NULL;

    PRINT 'dbo.downtime_issues created';
END
GO
