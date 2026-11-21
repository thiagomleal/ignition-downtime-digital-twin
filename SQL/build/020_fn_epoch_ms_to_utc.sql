/*
    020_fn_epoch_ms_to_utc.sql
    Creates dbo.fn_epoch_ms_to_utc: turns epoch milliseconds (milliseconds since 1970-01-01 00:00 UTC,
    the number a Perspective Date Time Input gives) into a UTC DATETIME2(3).
    Why (decided 2026-11-11): the screens show times in each device's own zone, so dates travel
    between Perspective and SQL Server as epoch numbers, which have no time zone and cannot be
    shifted by the JDBC driver, the Gateway zone or daylight saving. UTC exists only in the database.
    - Used by the Named Queries on their date parameters, e.g.
        DECLARE @start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
        EXEC dbo.sp_get_downtime_summary @period_start = @start, ...
      (EXEC cannot take a function call as a parameter value, hence the DECLARE.)
    - The way back (DATETIME2 to epoch) needs no function: DATEDIFF_BIG(MILLISECOND, '1970-01-01', col),
      as in 016 and 017.
    - NULL in gives NULL out.
    - DATEADD takes an INT, and epoch milliseconds (about 1.8 million million) are too big for it,
      so whole days are added first, then the remaining milliseconds.
    - SCHEMABINDING: the function reads no table; it marks the function as deterministic and lets
      SQL Server inline it.
    Example: dbo.fn_epoch_ms_to_utc(1794268800000) = 2026-11-10 00:00:00.000
    ignition_user needs EXECUTE on it (019).
    Safe to run more than once: CREATE OR ALTER replaces the function; no data is changed.
    Run as an admin login in SSMS.
*/

USE ShopfloorDB;
GO

SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER FUNCTION dbo.fn_epoch_ms_to_utc (@ms BIGINT)
RETURNS DATETIME2(3)
WITH SCHEMABINDING
AS
BEGIN
    RETURN DATEADD(MILLISECOND, CAST(@ms % 86400000 AS INT),            -- milliseconds left after whole days
               DATEADD(DAY, CAST(@ms / 86400000 AS INT),                -- whole days since 1970-01-01
                   CAST('1970-01-01T00:00:00.000' AS DATETIME2(3))));   -- the epoch, in UTC
END
GO

PRINT 'dbo.fn_epoch_ms_to_utc created or updated';
GO
