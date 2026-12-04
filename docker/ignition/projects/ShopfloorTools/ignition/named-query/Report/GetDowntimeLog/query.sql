DECLARE @period_start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
DECLARE @period_end   DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_end);

EXEC dbo.sp_get_downtime_log
     @period_start = @period_start,
     @period_end   = @period_end,
     @line_ids     = :line_ids,
     @reason_ids   = :reason_ids,
     @person_ids   = :person_ids
