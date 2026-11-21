/*
    019_grants_ignition_user.sql
    Lets the Ignition login run the procedures its screens call.
    ignition_user has db_datareader + db_datawriter only (decided 2026-10-22: least privilege), which
    covers tables and views (e.g. 018) but not procedures. This script grants EXECUTE on exactly:
      dbo.sp_reassign_sensor_line   (015, sensor reassignment screen, Supervisors)
      dbo.sp_get_downtime_summary   (016, report)
      dbo.sp_get_downtime_log       (017, downtime log)
      dbo.fn_epoch_ms_to_utc        (020, called directly by the Named Queries on their date
                                    parameters; added 2026-11-11)
      dbo.sp_save_downtime_filter   (021, EXPORT popup on the report, Supervisors; added 2026-11-17)
      dbo.sp_get_downtime_log_options (022, the downtime log's checklists; added 2026-11-18)
    Not granted: dbo.sp_compute_downtime_events (012): only the SQL Agent job runs it, as its owner.
    EXECUTE is enough: the procedures and the tables they use are all owned by dbo, so SQL Server
    checks only the caller's right to run the procedure (ownership chaining), not the tables
    (e.g. 015 writing sensor_line_mapping, any procedure writing system_error_log).
    - Stops without changes if the database user ignition_user does not exist in ShopfloorDB.
    - A procedure that does not exist is reported and skipped.
    - Safe to run more than once: granting a permission already held changes nothing.
    - Ends with a list of ignition_user's permissions on procedures and functions (Results tab) as the check.
    Run as an admin login in SSMS, after 015 to 017 and 020 to 022.
*/

USE ShopfloorDB;
GO

SET NOCOUNT ON;

IF DATABASE_PRINCIPAL_ID(N'ignition_user') IS NULL
BEGIN
    PRINT 'STOPPED: database user ignition_user not found in ShopfloorDB - nothing was granted.';
    RETURN;
END

IF OBJECT_ID(N'dbo.sp_reassign_sensor_line', N'P') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::dbo.sp_reassign_sensor_line TO ignition_user;
    PRINT 'EXECUTE on dbo.sp_reassign_sensor_line granted to ignition_user';
END
ELSE
    PRINT 'SKIPPED: dbo.sp_reassign_sensor_line does not exist - run 015 first';

IF OBJECT_ID(N'dbo.sp_get_downtime_summary', N'P') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::dbo.sp_get_downtime_summary TO ignition_user;
    PRINT 'EXECUTE on dbo.sp_get_downtime_summary granted to ignition_user';
END
ELSE
    PRINT 'SKIPPED: dbo.sp_get_downtime_summary does not exist - run 016 first';

IF OBJECT_ID(N'dbo.sp_get_downtime_log', N'P') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::dbo.sp_get_downtime_log TO ignition_user;
    PRINT 'EXECUTE on dbo.sp_get_downtime_log granted to ignition_user';
END
ELSE
    PRINT 'SKIPPED: dbo.sp_get_downtime_log does not exist - run 017 first';

-- 'FN' = scalar function (added 2026-11-11)
IF OBJECT_ID(N'dbo.fn_epoch_ms_to_utc', N'FN') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::dbo.fn_epoch_ms_to_utc TO ignition_user;
    PRINT 'EXECUTE on dbo.fn_epoch_ms_to_utc granted to ignition_user';
END
ELSE
    PRINT 'SKIPPED: dbo.fn_epoch_ms_to_utc does not exist - run 020 first';

-- Added 2026-11-17: the EXPORT popup saves filters through 021
IF OBJECT_ID(N'dbo.sp_save_downtime_filter', N'P') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::dbo.sp_save_downtime_filter TO ignition_user;
    PRINT 'EXECUTE on dbo.sp_save_downtime_filter granted to ignition_user';
END
ELSE
    PRINT 'SKIPPED: dbo.sp_save_downtime_filter does not exist - run 021 first';

-- Added 2026-11-18: the downtime log's Reason and Responsible checklists read 022
IF OBJECT_ID(N'dbo.sp_get_downtime_log_options', N'P') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::dbo.sp_get_downtime_log_options TO ignition_user;
    PRINT 'EXECUTE on dbo.sp_get_downtime_log_options granted to ignition_user';
END
ELSE
    PRINT 'SKIPPED: dbo.sp_get_downtime_log_options does not exist - run 022 first';

-- Check: every permission ignition_user holds on a procedure or scalar function.
-- Expected: 6 rows, EXECUTE, GRANT
SELECT o.name              AS object_name,
       p.permission_name,                    -- EXECUTE
       p.state_desc                          -- GRANT (DENY would block it)
FROM sys.database_permissions AS p
INNER JOIN sys.objects AS o
    ON o.object_id = p.major_id
WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'ignition_user')
  AND p.class_desc = 'OBJECT_OR_COLUMN'
  AND o.type IN ('P', 'FN')  -- procedures and scalar functions
ORDER BY o.name;
GO
