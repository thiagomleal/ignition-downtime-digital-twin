# report_v2.py
# Helpers for the Report view in ShopfloorTools: the period buttons, the plant and line summary,
# the exclusion tool, saved filters (EXPORT / IMPORT) and the downtime log.
# Reference copy. The running copy is the Project Library script "report" in ShopfloorTools.
# Reorganized 2026-11-20 from report.py (kept as the backup): same code, grouped into sections,
# shorter comments. The Designer side (event scripts, bindings, custom properties, layouts) is
# described in Documentation\report_view_reference.md, organized by the same sections.
# Reads the database only through Named Queries (names in the setup block below).
# Uses the ParentModel library auth (inherited) for the role check.
# Dates are epoch milliseconds (ms since 1970-01-01 00:00 UTC), the format the Date Time Inputs
# and the Named Queries use. Only two functions turn a date into text, each with an explicit zone
# (never the Gateway's): exclusion_text (viewer's zone) and _utc_text (UTC, for the exclusion JSON).
# Python 2 syntax (Jython 2.7).
#
# Sections:
#   1. Date and number helpers
#   2. Report period and summary
#   3. Exclusion tool
#   4. Saved filters (EXPORT / IMPORT)
#   5. Downtime log

from java.lang import Throwable
import traceback  # format_exc() adds the stack trace (module and line) to logged errors
from java.text import SimpleDateFormat
from java.util import Date, Locale, TimeZone

logger = system.util.getLogger("ShopfloorTools.report")

MS_PER_HOUR = 3600000  # 60 min x 60 s x 1000 ms

UTC = TimeZone.getTimeZone("UTC")
UTC_TEXT = "yyyy-MM-dd HH:mm:ss.SSS"   # the text format 016 reads from the JSON

# Named Queries
SUMMARY_QUERY = "Report/GetDowntimeSummary"
SAVE_QUERY = "Filters/SaveFilter"
LOAD_QUERY = "Filters/GetFilter"
LOG_QUERY = "Report/GetDowntimeLog"
LOG_OPTIONS_QUERY = "Report/GetDowntimeLogOptions"

# Saved filters
NAME_MAX = 100                          # downtime_filters.filter_name is NVARCHAR(100)
SAVE_REJECTIONS = range(50040, 50047)   # 021's rule rejections, 50040 to 50046

# Downtime log
LOG_STATUS = {"open": "Open", "fixed": "Fixed", "no issue": "No issue"}     # 017's issue_status
LOG_CLASS = {"open": "LogOpen", "no issue": "LogNoIssue"}                  # row style classes


# =============================================================================================
# Section 1: Date and number helpers
# ---------------------------------------------------------------------------------------------
# Small converters used by the other sections; no screen calls them directly.
# - Dates reach the library as epoch ms (long) or as a java Date, depending on the caller.
#   _to_ms turns both into epoch ms. _to_minute drops seconds and milliseconds, because the date
#   inputs show only hours and minutes, so a period must never hide seconds (2026-11-17).
# - _hours, _pct and _hm turn the DECIMAL minutes and percentages from SQL into what the cards
#   show (hours with 1 decimal, a float, "22h 36m").
# - _fmt formats a date in a given time zone, never the Gateway's. _utc_text uses it to write
#   the UTC text that sp_get_downtime_summary (016) reads from the exclusion JSON.
# - Every helper returns None for None, so a missing value reaches the screen as a placeholder.
# =============================================================================================

def _to_ms(value):
    """Returns an epoch-ms long from a long/int or a java Date (None stays None)."""
    if value is None:
        return None
    if hasattr(value, "getTime"):           # a java.util.Date
        return value.getTime()
    return long(value)


def _to_minute(ms):
    """Drops the seconds and milliseconds from an epoch-ms value (None stays None).
    Date inputs show only hours and minutes, so the value must not hide seconds."""
    if ms is None:
        return None
    return ms - ms % 60000          # 60,000 ms = 1 minute


def _hours(minutes):
    """Minutes (DECIMAL from SQL, may be None) -> hours with 1 decimal."""
    if minutes is None:
        return None
    return round(float(minutes) / 60.0, 1)


def _pct(value):
    """uptime_pct (DECIMAL, None when there is nothing to count) -> float or None."""
    if value is None:
        return None
    return float(value)


def _hm(minutes):
    """Minutes (DECIMAL from SQL, may be None) -> text "22h 36m", whole minutes; None stays None."""
    if minutes is None:
        return None
    total = int(round(float(minutes)))
    return "%dh %02dm" % (total // 60, total % 60)


def _fmt(ms, pattern, zone):
    """Formats epoch ms with a Java pattern in the given TimeZone (not the Gateway's zone)."""
    formatter = SimpleDateFormat(pattern, Locale.ENGLISH)
    formatter.setTimeZone(zone)
    return formatter.format(Date(long(ms)))


def _utc_text(ms):
    """Epoch ms -> UTC text for the exclusion JSON, e.g. "2026-11-10 00:00:00.000"
    (decision B, 2026-11-13)."""
    return _fmt(ms, UTC_TEXT, UTC)


# =============================================================================================
# Section 2: Report period and summary
# ---------------------------------------------------------------------------------------------
# The top half of the Report screen: choosing the period and showing the plant and line results.
# - last_hours: the Last 24 Hours / 7 Days / 30 Days buttons and the view's onStartup use it to
#   fill the period inputs (period ending now, in whole minutes).
# - empty_summary: the "nothing run yet" state, set by onStartup and after IMPORT. Every plant key
#   is present (value None), so the PlantCard bindings always find their paths and show their
#   placeholders instead of a Bad quality error.
# - run_summary: called only by RUN. It sends the period and the exclusion list (as JSON) to
#   Report/GetDowntimeSummary (016), whose single result set holds one row per line plus one
#   plant row, and splits it into the plant dict (PlantCard) and the lines list (LineCards
#   repeater, one LineCard per line).
# - line_options: turns Lines/ListLines into the "L-01" choices of the line dropdowns
#   (exclusion tool and downtime log).
# A bad period raises ValueError; a query error is logged with its stack trace and re-raised.
# =============================================================================================

def last_hours(hours):
    """(start, end) in epoch ms: the period that ends now (whole minutes) and starts `hours` earlier.
    Raises ValueError if hours is not a positive number."""
    if hours is None or hours <= 0:
        logger.warn("last_hours called with an invalid value: %s" % hours)
        raise ValueError("hours must be a positive number")

    # Whole minutes (2026-11-17): the inputs show only hours and minutes, and exclusions are
    # whole minutes, so hidden seconds left a sliver uncovered (L-03 showed 0h 01m from 44 s).
    end = _to_minute(system.date.now().getTime())   # now, as epoch ms, seconds dropped
    start = end - long(hours) * MS_PER_HOUR
    return start, end


def empty_summary():
    """Report state before any RUN: (plant, []), with every plant key present and set to None,
    so the bindings find their paths and show their placeholders (--.-%, the 50% bar)."""
    plant = {
        "uptime_pct": None,
        "run_h": None,
        "down_h": None,
        "counting_end": None,
    }
    return plant, []


def run_summary(start, end, exclusions=None):
    """Runs Report/GetDowntimeSummary for the period and exclusions; returns (plant, lines) for
    PlantCard and the line cards. Raises ValueError for a bad period; query errors are logged
    and re-raised."""
    # Whole minutes (2026-11-17): count exactly what the inputs show, also for periods that did
    # not come from last_hours (filters saved before this fix, typed dates); see last_hours.
    start_ms = _to_minute(_to_ms(start))
    end_ms = _to_minute(_to_ms(end))
    if start_ms is None or end_ms is None or start_ms >= end_ms:
        logger.warn("run_summary: bad period start=%s end=%s" % (start_ms, end_ms))
        raise ValueError("The period needs a start before its end")

    params = {
        "period_start": start_ms,
        "period_end": end_ms,
        "exclusions_json": exclusions_json(exclusions),   # "" when the list is empty
    }
    try:
        rows = system.dataset.toPyDataSet(system.db.execQuery(SUMMARY_QUERY, params))
    # Python 2 syntax. Exception catches Jython errors, Throwable catches Java errors such as SQL ones
    except (Exception, Throwable), error:
        logger.error("run_summary: %s failed with %s: %s\n%s"
                     % (SUMMARY_QUERY, params, error, traceback.format_exc()))
        raise

    plant, lines = empty_summary()   # every key present, even if no plant row comes back
    for row in rows:
        if row["row_type"] == "plant":
            plant = {
                "uptime_pct": _pct(row["uptime_pct"]),
                "run_h": _hours(row["run_min"]),
                "down_h": _hours(row["down_min"]),
                "counting_end": row["counting_end"],
            }
        else:
            lines.append({
                "line_id": row["line_id"],
                "line_num": row["line_num"],
                "status": row["status"],
                "uptime_pct": _pct(row["uptime_pct"]),
                "run_h": _hours(row["run_min"]),
                "down_h": _hours(row["down_min"]),
                "run_hm": _hm(row["run_min"]),
                "down_hm": _hm(row["down_min"]),
            })
    return plant, lines


def line_options(rows):
    """Lines/ListLines dataset -> Dropdown options [{"value": line_id, "label": "L-01"}, ...],
    in the query's order; [] when there are no rows."""
    options = []
    if rows is None:
        return options
    for row in system.dataset.toPyDataSet(rows):
        options.append({
            "value": row["line_id"],
            "label": "L-%02d" % row["line_num"],    # same "L-01" format as the line cards
        })
    return options


# =============================================================================================
# Section 3: Exclusion tool
# ---------------------------------------------------------------------------------------------
# The ExclusionCard: time ranges per line that the report leaves out (e.g. planned maintenance).
# - The working list lives in view.custom.exclusions. Each item is {line_id, line_label, start,
#   end}, with start and end in epoch ms. These functions never change the list passed in; they
#   return a new one, and the caller writes it back. _plain_exclusion copies Perspective property
#   objects into plain dicts.
# - add_exclusion (ADD button) checks the new range: a line chosen, both dates, end after start,
#   and no overlap with another range of the same line. Touching ranges are allowed, because 016
#   merges them. It returns the new list, sorted by line then start, plus a message for
#   LblExclMsg ("" when added).
# - remove_exclusion: the X button of an ExclRow sends the "removeExclusion" message, and the
#   ExclusionCard handler calls this function.
# - exclusion_text: the readable range on each ExclRow, in the viewer's time zone.
# - exclusions_json: builds the JSON text that 016 (RUN) and 021 (EXPORT) read, with the dates
#   as UTC text.
# =============================================================================================

def _plain_exclusion(ex):
    """Copies one exclusion (a Perspective property object or a dict) into a plain dict."""
    return {
        "line_id": ex["line_id"],
        "line_label": ex["line_label"],
        "start": long(ex["start"]),
        "end": long(ex["end"]),
    }


def add_exclusion(exclusions, options, line_id, start, end):
    """Checks a new exclusion; returns (new list, "") when added, or (unchanged list, reason).
    Sorted by line, then start; the list passed in is never modified."""
    current = [_plain_exclusion(ex) for ex in (exclusions or [])]
    start_ms = _to_minute(_to_ms(start))    # whole minutes: exactly what the inputs show
    end_ms = _to_minute(_to_ms(end))

    if line_id is None or line_id == "":
        return current, "Choose a line first."
    if start_ms is None or end_ms is None:
        return current, "Fill in both dates."
    if end_ms <= start_ms:
        return current, "The end must be after the start."

    # Overlap: starts before the other ends AND ends after the other starts.
    # Touching ranges (end == next start) are allowed: the report merges them.
    for ex in current:
        if ex["line_id"] == line_id and start_ms < ex["end"] and end_ms > ex["start"]:
            return current, "Overlaps an exclusion already listed for %s." % ex["line_label"]

    label = "Line %s" % line_id                 # fallback if the line is not in the options
    for opt in (options or []):
        if opt["value"] == line_id:
            label = opt["label"]
            break

    current.append({"line_id": line_id, "line_label": label, "start": start_ms, "end": end_ms})
    current.sort(key=lambda ex: (ex["line_label"], ex["start"]))    # "L-01" < "L-02" thanks to the zero
    return current, ""


def remove_exclusion(exclusions, line_id, start):
    """Returns a new list without the exclusion of that line starting at `start`
    (line + start is unique, because ADD rejects overlaps)."""
    start_ms = _to_ms(start)
    return [_plain_exclusion(ex) for ex in (exclusions or [])
            if not (ex["line_id"] == line_id and long(ex["start"]) == start_ms)]


def exclusion_text(start, end, zone_id):
    """Readable range in the viewer's zone: "Nov 13 22:45 -> 23:45" on one day, "Nov 12 22:00 ->
    Nov 13 02:00" across days (shown with an arrow character); "--" if a date is missing."""
    start_ms = _to_ms(start)
    end_ms = _to_ms(end)
    if start_ms is None or end_ms is None:
        return "--"
    zone = TimeZone.getTimeZone(zone_id or "UTC")
    same_day = _fmt(start_ms, "yyyyMMdd", zone) == _fmt(end_ms, "yyyyMMdd", zone)
    left = _fmt(start_ms, "MMM d HH:mm", zone)
    right = _fmt(end_ms, "HH:mm" if same_day else "MMM d HH:mm", zone)
    return u"%s → %s" % (left, right)      # → is the arrow; written as a code, not pasted


def exclusions_json(exclusions):
    """On-screen exclusions -> the JSON text 016 and 021 expect (dates as UTC text); "" when
    there are none. Raises ValueError if an item has no line or a missing date."""
    if exclusions is None:
        return ""
    rows = []
    for item in exclusions:
        if item["line_id"] is None or item["start"] is None or item["end"] is None:
            logger.warn("exclusions_json: incomplete exclusion %s" % item)
            raise ValueError("An exclusion is missing its line or a date")
        rows.append({
            "line_id": int(item["line_id"]),
            "exclusion_start": _utc_text(item["start"]),
            "exclusion_end": _utc_text(item["end"]),
        })
    if not rows:
        return ""
    return system.util.jsonEncode(rows)


# =============================================================================================
# Section 4: Saved filters (EXPORT / IMPORT)
# ---------------------------------------------------------------------------------------------
# Saving the report period and its exclusion list under a name, and loading it back later.
# - EXPORT (logged-in Supervisor only): the SAVE button of the ExportFilter popup calls
#   export_filter. It checks the role (auth.require_role), trims the name (at most 100
#   characters, the column size), builds the exclusion JSON and runs Filters/SaveFilter (021).
# - Errors the user can fix become FilterError, whose text the popup shows: not logged in, a
#   name too long, or a rule rejected by 021 (SQL errors 50040 to 50046, found in the error's
#   cause chain by _sql_rejection). Any other error is logged with its stack trace and
#   re-raised, and the popup shows a general message.
# - IMPORT (everyone, even when not logged in, because it only reads): the ImportFilter
#   dropdown lists the saved filters through filter_options (saved time in the viewer's zone).
#   The LOAD button calls load_filter (Filters/GetFilter), which returns the period and the
#   exclusions in the same format ADD creates; the popup then sends them to the Report view
#   in the "loadFilter" message.
# =============================================================================================

class FilterError(Exception):
    """A problem the user can fix (not logged in, bad name, rule rejected by 021).
    Its text is shown in the EXPORT popup."""
    pass


def _sql_rejection(error, codes):
    """Returns the message of the first SQL Server error in the error's cause chain whose
    number is in `codes` (the procedure's THROW text), or None if there is none."""
    cause = error
    for _ in range(10):                         # a chain is short; 10 stops any loop
        if cause is None:
            return None
        if hasattr(cause, "getErrorCode") and cause.getErrorCode() in codes:
            return cause.getMessage()           # java.sql.SQLException: number + message from THROW
        cause = cause.getCause() if hasattr(cause, "getCause") else None
    return None


def export_filter(session, name, period_start, period_end, exclusions):
    """Saves the period and exclusions as a named filter (Filters/SaveFilter, 021); returns the
    new filter_id. Raises FilterError for problems the user can fix; other errors are logged
    and re-raised."""
    try:
        person = auth.require_role(session, "Supervisor", "export a filter")
    except auth.AuthError, error:               # already logged by auth
        raise FilterError(unicode(error))

    clean_name = (name or u"").strip()
    if len(clean_name) > NAME_MAX:              # 021's parameter would cut it silently
        logger.warn("export_filter: name too long (%d characters)" % len(clean_name))
        raise FilterError("The name can have at most %d characters." % NAME_MAX)

    try:
        json_text = exclusions_json(exclusions)
    except ValueError, error:                   # already logged by exclusions_json
        raise FilterError(unicode(error))

    params = {
        "filter_name": clean_name,              # "" is rejected by 021 (50040)
        "created_by": person["person_id"],
        "period_start": _to_ms(period_start),   # None reaches 021 as NULL and is rejected (50041)
        "period_end": _to_ms(period_end),
        "exclusions_json": json_text,
    }
    try:
        rows = system.dataset.toPyDataSet(system.db.execQuery(SAVE_QUERY, params))
    except (Exception, Throwable), error:
        message = _sql_rejection(error, SAVE_REJECTIONS)
        if message is not None:
            logger.warn(u"export_filter: rejected for %s: %s" % (person["login"], message))
            raise FilterError(message)
        logger.error(u"export_filter: %s failed with %s: %s\n%s"
                     % (SAVE_QUERY, params, error, traceback.format_exc()))
        raise

    filter_id = rows[0]["filter_id"]
    logger.info(u"export_filter: filter %s '%s' saved by %s" % (filter_id, clean_name, person["login"]))
    return filter_id


def filter_options(rows, zone_id):
    """Filters/ListFilters dataset -> IMPORT dropdown options, newest first, labelled
    "Week 45 . Nov 17 18:01 . Olivia Hayes" (middle dots on screen, time in the viewer's zone)."""
    options = []
    if rows is None:
        return options
    zone = TimeZone.getTimeZone(zone_id or "UTC")
    for row in system.dataset.toPyDataSet(rows):
        saved = _fmt(row["created_at_ms"], "MMM d HH:mm", zone)     # in the viewer's zone
        options.append({
            "value": row["filter_id"],
            # · is the middle dot; written as a code, not pasted (as the arrow in exclusion_text)
            "label": u"%s · %s · %s %s" % (row["filter_name"], saved,
                                                    row["first_name"], row["last_name"]),
        })
    return options


def load_filter(filter_id):
    """Reads a saved filter (Filters/GetFilter); returns (start, end, exclusions) in the format
    ADD creates. Raises FilterError when nothing is chosen or the filter is gone; query errors
    are logged and re-raised."""
    if filter_id is None or filter_id == "":
        raise FilterError("Choose a filter first.")

    params = {"filter_id": int(filter_id)}
    try:
        rows = system.dataset.toPyDataSet(system.db.execQuery(LOAD_QUERY, params))
    except (Exception, Throwable), error:
        logger.error("load_filter: %s failed with %s: %s\n%s"
                     % (LOAD_QUERY, params, error, traceback.format_exc()))
        raise

    if len(rows) == 0:
        logger.warn("load_filter: filter %s not found or deleted" % filter_id)
        raise FilterError("That filter no longer exists.")

    start = long(rows[0]["period_start"])       # the period is repeated on every row
    end = long(rows[0]["period_end"])
    exclusions = []
    for row in rows:
        if row["line_id"] is None:              # the single row of a filter with no exclusions
            continue
        exclusions.append({
            "line_id": int(row["line_id"]),
            "line_label": "L-%02d" % row["line_num"],     # same "L-01" format as line_options
            "start": long(row["exclusion_start"]),
            "end": long(row["exclusion_end"]),
        })
    exclusions.sort(key=lambda ex: (ex["line_label"], ex["start"]))    # same order as add_exclusion
    logger.info("load_filter: filter %s loaded (%d exclusions)" % (filter_id, len(exclusions)))
    return start, end, exclusions


# =============================================================================================
# Section 5: Downtime log
# ---------------------------------------------------------------------------------------------
# The DowntimeLog view, embedded at the bottom of the Report as EmbLog: one row per stop.
# - The log always shows the period of the last RUN (view.custom.runStart / runEnd). Before the
#   first RUN that period is None, and both log functions return empty results.
# - _log_period rounds to whole minutes like run_summary, so the log covers exactly the RUN
#   period. The chosen lines, reasons and people go to SQL as JSON lists (_ids_json); an empty
#   list means "all".
# - log_options runs Report/GetDowntimeLogOptions (022) to fill the Reason and Responsible
#   dropdowns with what the period and lines contain, each with its issue count. When those
#   options change, the view's change script calls keep_offered to untick items no longer
#   offered. It returns None (not []) when nothing is left, so the dropdown shows its placeholder.
# - log_rows runs Report/GetDowntimeLog (017) for the table. Dates are sent as java Dates and the
#   duration in seconds, so the Table sorts them by value, not alphabetically. Each row gets
#   the style class LogOpen (an issue is open) or LogNoIssue (no issue logged).
# Query errors are logged with their stack trace and re-raised.
# =============================================================================================

def _ids_json(ids):
    """List of ids -> the JSON text 017 and 022 expect, e.g. "[1, 3]"; "" when empty (= no filter)."""
    clean = [int(i) for i in (ids or []) if i is not None]
    if not clean:
        return ""
    return system.util.jsonEncode(clean)


def _log_period(start, end):
    """Returns (start_ms, end_ms) in whole minutes, or None when there is no usable period
    (nothing run yet). Same rounding as run_summary, so the log covers exactly the RUN period."""
    start_ms = _to_minute(_to_ms(start))
    end_ms = _to_minute(_to_ms(end))
    if start_ms is None or end_ms is None or start_ms >= end_ms:
        return None
    return start_ms, end_ms


def log_options(start, end, line_ids):
    """Reason and Responsible dropdown items for the period and lines: {"reasons": [...],
    "people": [...]}, each item {"value": id, "label": "Name (14)"} (14 = issues using it).
    Both lists are empty before the first RUN."""
    result = {"reasons": [], "people": []}
    period = _log_period(start, end)
    if period is None:                          # no RUN yet: no report, nothing to offer
        return result

    params = {
        "period_start": period[0],
        "period_end": period[1],
        "line_ids": _ids_json(line_ids),
    }
    try:
        rows = system.dataset.toPyDataSet(system.db.execQuery(LOG_OPTIONS_QUERY, params))
    except (Exception, Throwable), error:
        logger.error("log_options: %s failed with %s: %s\n%s"
                     % (LOG_OPTIONS_QUERY, params, error, traceback.format_exc()))
        raise

    for row in rows:                            # 022 sorts by list_name, then label
        key = "reasons" if row["list_name"] == "reason" else "people"
        result[key].append({
            "value": row["id"],
            "label": u"%s (%d)" % (row["label"], row["issue_count"]),
        })
    return result


def log_rows(start, end, line_ids, reason_ids, person_ids, zone_id):
    """Downtime log table rows, one per stop: {"value": {...}, "style": {"classes": ...}}.
    zone_id is unused since 2026-11-19 (the Table formats the dates); kept so the binding is
    unchanged. Empty list before the first RUN."""
    period = _log_period(start, end)
    if period is None:                          # no RUN yet: no report, nothing to show
        return []

    params = {
        "period_start": period[0],
        "period_end": period[1],
        "line_ids": _ids_json(line_ids),
        "reason_ids": _ids_json(reason_ids),
        "person_ids": _ids_json(person_ids),
    }
    try:
        rows = system.dataset.toPyDataSet(system.db.execQuery(LOG_QUERY, params))
    except (Exception, Throwable), error:
        logger.error("log_rows: %s failed with %s: %s\n%s"
                     % (LOG_QUERY, params, error, traceback.format_exc()))
        raise

    def as_date(ms):
        """Epoch ms (or None) -> java Date (or None), so the Table sorts by date, not text."""
        return None if ms is None else system.date.fromMillis(long(ms))

    def as_seconds(minutes):
        """Minutes (DECIMAL, or None) -> whole seconds (int), for numberFormat = duration."""
        return None if minutes is None else int(round(float(minutes) * 60))

    result = []
    for row in rows:
        result.append({
            "value": {
                "event_id": row["event_id"],                # kept for the issue form (step 7)
                "line": "L-%02d" % row["line_num"],         # same format as the line cards
                "status": LOG_STATUS.get(row["issue_status"], row["issue_status"]),
                "downtime_started": as_date(row["downtime_start"]),
                "response_started": as_date(row["response_started"]),
                "reason": row["reasons"] or "--",
                "responsible": row["responsible"] or "--",
                "fixed_at": as_date(row["fixed_at"]),
                "line_restarted": as_date(row["downtime_end"]),
                "duration": as_seconds(row["duration_min"]),  # so far while ongoing (017)
            },
            "style": {"classes": LOG_CLASS.get(row["issue_status"], "")},
        })
    return result


def keep_offered(ids, options):
    """Keeps the ticked ids the dropdown still offers, in their original order (a new list).
    Returns None, not [], when none are left: the Dropdown shows its placeholder only for null."""
    offered = [opt["value"] for opt in (options or [])]
    kept = [i for i in (ids or []) if i in offered]
    if not kept:
        return None
    return kept