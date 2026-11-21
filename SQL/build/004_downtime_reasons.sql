/*
    004_downtime_reasons.sql
    Creates dbo.downtime_reasons: the fixed list of downtime causes used by dbo.downtime_issues.
    Safe to run more than once: if the table exists, it is skipped, never dropped or changed.
    Run as an admin login in SSMS (ignition_user cannot create tables).
*/

USE ShopfloorDB;
GO

-- OBJECT_ID returns NULL when the table does not exist; 'U' = user table
IF OBJECT_ID(N'dbo.downtime_reasons', N'U') IS NOT NULL
BEGIN
    PRINT 'dbo.downtime_reasons already exists - skipped';
END
ELSE
BEGIN
    CREATE TABLE dbo.downtime_reasons
    (
        reason_id   SMALLINT IDENTITY(1,1) NOT NULL,  -- assigned automatically: 1, 2, 3...
        reason_name NVARCHAR(50)           NOT NULL,  -- e.g. Mechanical failure, Changeover
        active_flag BIT                    NOT NULL
            CONSTRAINT DF_downtime_reasons_active_flag DEFAULT (1), -- 1 = active, 0 = no longer used (never deleted)

        CONSTRAINT PK_downtime_reasons             PRIMARY KEY (reason_id),
        CONSTRAINT UQ_downtime_reasons_reason_name UNIQUE (reason_name)  -- the same reason cannot be added twice
    );

    PRINT 'dbo.downtime_reasons created';
END
GO
