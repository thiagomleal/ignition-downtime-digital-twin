DECLARE @period_start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
DECLARE @period_end   DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_end);

EXEC dbo.sp_get_downtime_summary
     @period_start    = @period_start,
     @period_end      = @period_end,
     @exclusions_json = :exclusions_json
