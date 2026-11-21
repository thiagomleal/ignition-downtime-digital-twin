/*
    named_queries.sql
    Reference copy of the Named Queries in the Ignition project ShopfloorTools (and later ParentModel).
    NOT run from here: each query lives inside the Ignition project (Designer -> Project Browser ->
    Named Queries). This file and the project must be kept in step; the copy is for review and to
    rebuild the project (e.g. for Docker). See "Script rules" in document.md.

    Conventions (decided 2026-11-10, Perspective step 3):
    - Each Named Query is only an EXEC of a tested procedure, or a simple query.
    - Parameters are of Type "Value" (written :name in the text; never QueryString, which is open
      to SQL injection).
    - Dates travel as EPOCH MILLISECONDS (milliseconds since 1970-01-01 00:00 UTC; changed 2026-11-11,
      replacing UTC text): a number has no time zone, so the JDBC driver, the Gateway's zone and
      daylight saving cannot shift it, and each screen shows dates in its device's own zone.
      - IN: Long parameters (e.g. a Date Time Input's value), turned into UTC DATETIME2(3) by
        dbo.fn_epoch_ms_to_utc (020) in a DECLARE, because EXEC cannot take a function call.
        In the Designer's parameter table "Long" is the Data Type **Int8** (64-bit whole number;
        noted 2026-11-18: there is no "Long" choice, and epoch ms does not fit in Int4).
      - OUT: the procedures return BIGINT epoch ms themselves (016, 017).
    - Database Connection: <Default> (the project default, ShopfloorDB).

    Paste rule: copy only the statement below a section's header comment, never the comment lines.
*/


/* ---------------------------------------------------------------------------------------------
    Report/GetDowntimeSummary                      (ShopfloorTools; created 2026-11-10)
    Used by: report screen (Perspective step 4)
    Query Type: Query (returns a dataset)          Database Connection: <Default>
    Security: empty (the report is open to everyone; Perspective permissions are Public)
    Parameters (all Type Value; changed 2026-11-11):
      period_start     Long, epoch ms, e.g. 1793664000000 (2026-11-03 00:00 UTC)
      period_end       Long, epoch ms, e.g. 1794268800000 (2026-11-10 00:00 UTC)
      exclusions_json  String, '' (none) or a JSON array. Its dates stay UTC TEXT "YYYY-MM-DD
                       HH:MM:SS.fff", a documented exception to the epoch-ms rule (decision B,
                       2026-11-13); built only by report.exclusions_json (2026-11-16):
                       [{"line_id":3,"exclusion_start":"2026-11-04 06:00:00.000","exclusion_end":"2026-11-04 08:00:00.000"}]
    Returns: the single result set of dbo.sp_get_downtime_summary (016): one 'line' row per line
    and one 'plant' row; counting_end is epoch ms (BIGINT).
--------------------------------------------------------------------------------------------- */
DECLARE @period_start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
DECLARE @period_end   DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_end);

EXEC dbo.sp_get_downtime_summary
     @period_start    = @period_start,
     @period_end      = @period_end,
     @exclusions_json = :exclusions_json


/* ---------------------------------------------------------------------------------------------
    Lines/ListLines                                (ShopfloorTools; created 2026-11-13)
    Used by: exclusion tool, DdExclLine.props.options (Query binding, polling off, Return Format
             Dataset, Script transform report.line_options); runs once when the Report view opens
    Query Type: Query (returns a dataset)          Database Connection: <Default>
    Security: empty (same as Report/GetDowntimeSummary)
    Parameters: none. The template's leftover params myValueX / myValueY are to be removed in the
                Designer (open item, 2026-11-13).
    Returns: every line, even before its first message or the first Run: line_id, line_num,
             sorted by line_num (the dropdown shows them in this order as "L-01", "L-02", ...).
--------------------------------------------------------------------------------------------- */
SELECT line_id, line_num FROM dbo.lines ORDER BY line_num;


/* ---------------------------------------------------------------------------------------------
    People/GetPersonByLogin                        (ParentModel; created 2026-11-16)
    Used by: the ParentModel library auth (auth.current_person, auth.require_role), inherited by
             ShopfloorTools
    Query Type: Query (returns a dataset)          Database Connection: ShopfloorDB (set explicitly)
    Security: empty (Settings tab in 8.3); the library is what decides who may do what
    Parameters (Type Value):
      login            String, the session's user name, e.g. 'olivia' (case-insensitive: database collation)
    Returns: one row (person_id, role_name) for an active person with an active role; no rows otherwise.
--------------------------------------------------------------------------------------------- */
SELECT p.person_id,
       r.role_name
FROM dbo.people AS p
INNER JOIN dbo.roles AS r
    ON r.role_id = p.role_id
WHERE p.login = :login
  AND p.active_flag = 1
  AND r.active_flag = 1;


/* ---------------------------------------------------------------------------------------------
    Filters/SaveFilter                             (ShopfloorTools; created 2026-11-17)
    Used by: EXPORT popup (view ExportFilter), SAVE button, through report.export_filter
    Query Type: Query (returns a dataset)          Database Connection: <Default>
    Security: Supervisor (Settings tab in 8.3): Ignition refuses the query for any other role, on top
              of auth.require_role in the script
    Parameters (all Type Value):
      filter_name      String, the name typed in the popup (021 trims it)
      created_by       Int4, person_id from auth.require_role
      period_start     Long, epoch ms (the report's period start)
      period_end       Long, epoch ms (the report's period end)
      exclusions_json  String, '' (none) or the same JSON RUN sends, built by report.exclusions_json
                       (UTC text dates, decision B)
    Returns: the single row of dbo.sp_save_downtime_filter (021): filter_id of the new filter.
    A rule rejection (50040 to 50046) reaches the script as an error carrying 021's message.
--------------------------------------------------------------------------------------------- */
DECLARE @period_start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
DECLARE @period_end   DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_end);

EXEC dbo.sp_save_downtime_filter
     @filter_name     = :filter_name,
     @created_by      = :created_by,
     @period_start    = @period_start,
     @period_end      = @period_end,
     @exclusions_json = :exclusions_json


/* ---------------------------------------------------------------------------------------------
    Filters/ListFilters                            (ShopfloorTools; created 2026-11-17)
    Used by: IMPORT popup (view ImportFilter), DdFilter.props.options (Query binding, polling off,
             Return Format Dataset, Script transform report.filter_options); runs each time the
             popup opens, so a filter saved a moment ago is listed
    Query Type: Query (returns a dataset)          Database Connection: <Default>
    Security: empty (IMPORT is open to everyone, decided 2026-11-17: it only reads)
    Parameters: none
    Returns: every ACTIVE filter (deleted ones are hidden), newest first:
             filter_id, filter_name, created_at_ms (epoch ms), first_name, last_name (who saved it)
--------------------------------------------------------------------------------------------- */
SELECT f.filter_id,
       f.filter_name,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', f.created_at) AS created_at_ms,
       p.first_name,
       p.last_name
FROM dbo.downtime_filters AS f
INNER JOIN dbo.people AS p
    ON p.person_id = f.created_by
WHERE f.active_flag = 1
ORDER BY f.created_at DESC, f.filter_id DESC;


/* ---------------------------------------------------------------------------------------------
    Filters/GetFilter                              (ShopfloorTools; created 2026-11-17)
    Used by: IMPORT popup, BtnLoad, through report.load_filter
    Query Type: Query (returns a dataset)          Database Connection: <Default>
    Security: empty (same as Filters/ListFilters)
    Parameters (Type Value):
      filter_id        Int4, the filter chosen in DdFilter
    Returns: one row per exclusion, each also carrying the filter's period; all dates epoch ms:
             period_start, period_end, line_id, line_num, exclusion_start, exclusion_end,
             sorted by line_num, then exclusion_start (the order the screen shows).
             A filter with no exclusions gives ONE row with the four exclusion columns NULL.
             No rows: the filter does not exist or was deleted.
--------------------------------------------------------------------------------------------- */
SELECT DATEDIFF_BIG(MILLISECOND, '1970-01-01', f.period_start)    AS period_start,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', f.period_end)      AS period_end,
       x.line_id,
       l.line_num,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', x.exclusion_start) AS exclusion_start,
       DATEDIFF_BIG(MILLISECOND, '1970-01-01', x.exclusion_end)   AS exclusion_end
FROM dbo.downtime_filters AS f
LEFT JOIN dbo.downtime_filter_exclusions AS x
    ON x.filter_id = f.filter_id
LEFT JOIN dbo.lines AS l
    ON l.line_id = x.line_id
WHERE f.filter_id = :filter_id
  AND f.active_flag = 1
ORDER BY l.line_num, x.exclusion_start;


/* ---------------------------------------------------------------------------------------------
    Report/GetDowntimeLog                          (ShopfloorTools; created 2026-11-18)
    Used by: downtime log table (report screen sections 6 to 8; screen still to be built)
    Query Type: Query (returns a dataset)          Database Connection: <Default>
    Security: empty (the report is open to everyone; it only reads)
    Parameters (all Type Value):
      period_start     Int8, epoch ms
      period_end       Int8, epoch ms
      line_ids         String, JSON array of line_id, e.g. [1,3]; empty = all lines
      reason_ids       String, JSON array of reason_id (Reason checklist); empty = no filter
      person_ids       String, JSON array of person_id (Responsible checklist); empty = no filter
    Returns: the single result set of dbo.sp_get_downtime_log (017): one row per stop, with line_id,
    line_num and its issues summarized; downtime_start, downtime_end, response_started and fixed_at
    are epoch ms (BIGINT). Sorted by downtime_start, then line_num.
    Tested in the Designer 2026-11-18 (week 2026-11-11 to 11-18 UTC): all lines 110 rows; [3] 7 rows.
--------------------------------------------------------------------------------------------- */
DECLARE @period_start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
DECLARE @period_end   DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_end);

EXEC dbo.sp_get_downtime_log
     @period_start = @period_start,
     @period_end   = @period_end,
     @line_ids     = :line_ids,
     @reason_ids   = :reason_ids,
     @person_ids   = :person_ids


/* ---------------------------------------------------------------------------------------------
    Report/GetDowntimeLogOptions                   (ShopfloorTools; created 2026-11-18)
    Used by: the downtime log's Reason and Responsible checklists (screen still to be built)
    Query Type: Query (returns a dataset)          Database Connection: <Default>
    Security: empty (same as Report/GetDowntimeLog)
    Parameters (all Type Value):
      period_start     Int8, epoch ms
      period_end       Int8, epoch ms
      line_ids         String, JSON array of line_id; empty = all lines
    Returns: the single result set of dbo.sp_get_downtime_log_options (022): list_name ('person' or
    'reason'), id, label, issue_count; persons first, then reasons, each by label. Issues with no
    reason yet add no reason row (Troubleshooting is not a checklist item).
    Tested in the Designer 2026-11-18 (same week): all lines 15 rows (2 people, 13 reasons,
    113 issues); [3] 6 rows (Karen Doyle 6, Leo Martins 1; reasons 1 + 1 + 4 + 1).
--------------------------------------------------------------------------------------------- */
DECLARE @period_start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
DECLARE @period_end   DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_end);

EXEC dbo.sp_get_downtime_log_options
     @period_start = @period_start,
     @period_end   = @period_end,
     @line_ids     = :line_ids
