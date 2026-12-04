DECLARE @period_start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
DECLARE @period_end   DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_end);

EXEC dbo.sp_save_downtime_filter
     @filter_name     = :filter_name,
     @created_by      = :created_by,
     @period_start    = @period_start,
     @period_end      = @period_end,
     @exclusions_json = :exclusions_json
