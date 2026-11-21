# simulator/operators.py
# Emulates technicians logging issues: every real stop in downtime_events gets 1 to 3 issues in downtime_issues.
# Reference copy. The running copy is the Project Library script "simulator.operators" in ShopfloorTools.
# Each stop has a plan seeded with its event_id. Each run writes only what is missing and already due
# (at or before "now"), so repeat runs and restarts never change or duplicate a row.
# Fields already filled are never changed. reason_id is filled together with fixed_at (decided 2026-11-04):
# an open issue has no reason yet ("troubleshooting").
# simulator.run calls process_batch in a loop, one transaction per batch, until a batch comes back short.
# Dates are read and written as text (see "Dates exchanged as text" in the documentation).
# Python 2 syntax (Jython 2.7).

import datetime

# Active people with the responsible role, in a fixed order so the seeded pick is repeatable
TECHNICIANS_QUERY = """
    SELECT p.person_id
    FROM dbo.people AS p
    INNER JOIN dbo.roles AS r
        ON r.role_id = p.role_id
    WHERE r.role_name = ?
      AND p.active_flag = 1
    ORDER BY p.person_id"""

REASONS_QUERY = """
    SELECT reason_id, reason_name
    FROM dbo.downtime_reasons"""

# Unfinished stops after an event_id: down periods with no issue yet, an open issue,
# still open, or ended within the look-back. Saturday 23:59:59 shutdown periods are left out:
# 1900-01-01 was a Monday, so a day count % 7 = 5 is a Saturday (independent of SET DATEFIRST).
# OUTER APPLY counts each stop's issues and open issues in one seek on the event_id index.
# OPTION (RECOMPILE) builds a fresh plan on every run: a plan cached while downtime_issues was empty
# took over 2 minutes once the table held about 15,000 rows (incident 2026-11-04)
STOPS_QUERY = """
    SELECT TOP (?) ev.event_id,
           CONVERT(VARCHAR(23), ev.downtime_start, 121) AS downtime_start,
           CONVERT(VARCHAR(23), ev.downtime_end, 121)   AS downtime_end
    FROM dbo.downtime_events AS ev
    OUTER APPLY (SELECT COUNT(*)                                            AS issue_count,
                        SUM(CASE WHEN i.fixed_at IS NULL THEN 1 ELSE 0 END) AS open_count
                 FROM dbo.downtime_issues AS i
                 WHERE i.event_id = ev.event_id) AS iss
    WHERE ev.is_running = 0
      AND ev.event_id > ?
      AND NOT (CAST(ev.downtime_start AS TIME(3)) = '23:59:59'
               AND DATEDIFF(DAY, '1900-01-01', ev.downtime_start) % 7 = 5)
      AND (   iss.issue_count = 0      -- no issue yet
           OR iss.open_count > 0       -- an open issue (SUM is NULL with no issues; the line above covers that)
           OR ev.downtime_end IS NULL  -- stop still open
           OR ev.downtime_end >= DATEADD(HOUR, -?, CAST(? AS DATETIME2(3))))  -- ended within the look-back
    ORDER BY ev.event_id
    OPTION (RECOMPILE)"""

# Existing issues of the stops in a batch, oldest first within each stop
ISSUES_QUERY = """
    SELECT issue_id, event_id,
           CONVERT(VARCHAR(23), response_started, 121) AS response_started,
           reason_id,
           CONVERT(VARCHAR(23), fixed_at, 121)         AS fixed_at
    FROM dbo.downtime_issues
    WHERE event_id BETWEEN ? AND ?
    ORDER BY event_id, issue_id"""

# updated_at is left out: its default fills it on INSERT
INSERT_ISSUE = """
    INSERT INTO dbo.downtime_issues (event_id, person_id, logged_at, response_started, reason_id, fixed_at)
    VALUES (?, ?, CAST(? AS DATETIME2(3)), CAST(? AS DATETIME2(3)), ?, CAST(? AS DATETIME2(3)))"""

# ISNULL keeps any value already there; a NULL parameter leaves the column empty.
# updated_at must be set by hand on UPDATE (the default only works on INSERT)
UPDATE_ISSUE = """
    UPDATE dbo.downtime_issues
    SET response_started = ISNULL(response_started, CAST(? AS DATETIME2(3))),
        reason_id        = ISNULL(reason_id, ?),
        fixed_at         = ISNULL(fixed_at, CAST(? AS DATETIME2(3))),
        updated_at       = SYSUTCDATETIME()
    WHERE issue_id = ?"""


def _pick(rng, options):
    # options: [(chance, value), ...] with chances out of 100; returns one value
    roll = rng.uniform(0, 100)
    total = 0.0
    for chance, value in options:
        total += chance
        if roll < total:
            return value
    return options[-1][1]


def read_lists(trans):
    # Active technicians and reason ids by name, read once per run.
    # Stops the run if a reason name in settings is missing from downtime_reasons, or nobody can be responsible
    settings = simulator.settings
    technicians = [row["person_id"] for row in
                   system.db.runPrepQuery(TECHNICIANS_QUERY, [settings.RESPONSIBLE_ROLE], settings.DATABASE, trans)]
    if not technicians:
        raise ValueError("No active people with the role %s" % settings.RESPONSIBLE_ROLE)

    reason_ids = {}
    for row in system.db.runQuery(REASONS_QUERY, settings.DATABASE, trans):
        reason_ids[row["reason_name"]] = row["reason_id"]
    needed = [settings.OTHER_REASON] + settings.REASONS_SHORT + settings.REASONS_MEDIUM + settings.REASONS_LONG
    missing = [name for name in needed if name not in reason_ids]
    if missing:
        raise ValueError("Reasons missing from downtime_reasons: %s" % ", ".join(missing))

    return {"technicians": technicians, "reason_ids": reason_ids}


def _reason_list(minutes):
    # Reasons for the stop's real length: under 45 min short, 45 to 120 min medium, over 120 min long
    settings = simulator.settings
    if minutes < settings.SHORT_STOP_LIMIT:
        return settings.REASONS_SHORT
    if minutes <= settings.LONG_STOP_LIMIT:
        return settings.REASONS_MEDIUM
    return settings.REASONS_LONG


def build_plan(event_id, start, end, technicians):
    # The stop's issues: [{"person", "logged", "response", "fixed", "reason"}, ...] sorted by logged time.
    # fixed and reason are None while the stop is open (end None).
    # Every random number is drawn in the same order whether the stop is open or closed,
    # so the stop gets the same plan before and after it ends
    settings = simulator.settings
    calendar = simulator.calendar
    minutes = datetime.timedelta(minutes=1)
    rng = simulator.sensors.make_rng("issues", event_id)  # scrambled seed: nearby event_ids give unrelated plans

    count = _pick(rng, [(chance, number) for number, chance in settings.ISSUE_COUNTS])
    plan = []
    used_reasons = []
    for index in range(count):
        # Draws, always in this order
        logged_after = rng.randint(*settings.LOGGED_AFTER_START)
        response_after = rng.randint(*settings.RESPONSE_AFTER_LOGGED)
        late_roll = rng.uniform(0, 100)
        fix_before = rng.randint(*settings.FIX_BEFORE_END)
        late_after = rng.randint(*settings.LATE_FIX_AFTER_END)
        sunday_after = rng.randint(*settings.SUNDAY_FIX_AFTER_MONDAY)
        other_roll = rng.uniform(0, 100)
        reason_roll = rng.random()
        person = technicians[rng.randrange(len(technicians))]

        # Logged and response depend only on the start; the Sunday moves draw only when they apply
        logged = calendar.move_logged_off_sunday(start + logged_after * minutes, rng)
        response = calendar.move_response_off_sunday(logged + response_after * minutes, logged, rng)

        fixed = None
        reason = None
        if end is not None:
            restart = calendar.monday_restart(start)
            if end == restart:
                fixed = restart + sunday_after * minutes      # stop through Sunday: no late fix
            elif late_roll < settings.LATE_FIX_PERCENT:
                fixed = end + late_after * minutes            # fix logged after the line restarted
            else:
                fixed = end - fix_before * minutes
            fixed = max(fixed, response)                      # never before the response

            # Reason by the stop's real length; several issues on one stop get different reasons
            if other_roll < settings.OTHER_PERCENT and settings.OTHER_REASON not in used_reasons:
                reason = settings.OTHER_REASON
            else:
                length = (end - start).days * 1440 + (end - start).seconds / 60.0
                choices = [name for name in _reason_list(length) if name not in used_reasons]
                reason = choices[int(reason_roll * len(choices))]
            used_reasons.append(reason)

        plan.append({"person": person, "logged": logged, "response": response,
                     "fixed": fixed, "reason": reason})

    # Issues are inserted in logged order, so issue_id order matches plan order
    plan.sort(key=lambda issue: issue["logged"])
    return plan


def process_batch(trans, now_text, after_event_id, lists):
    # Reads up to OPERATOR_BATCH_ROWS unfinished stops after after_event_id and writes what is missing and due.
    # Returns (last event_id read, stops read, rows written). A batch with fewer stops than the limit is the last
    settings = simulator.settings
    calendar = simulator.calendar
    now = calendar.from_sql_text(now_text)

    def due(moment):
        return moment is not None and moment <= now

    stops = system.db.runPrepQuery(
        STOPS_QUERY,
        [settings.OPERATOR_BATCH_ROWS, after_event_id, settings.OPERATOR_LOOKBACK_HOURS, now_text],
        settings.DATABASE, trans)
    if stops.getRowCount() == 0:
        return after_event_id, 0, 0

    first_id = stops[0]["event_id"]
    last_id = stops[stops.getRowCount() - 1]["event_id"]
    existing = {}
    for row in system.db.runPrepQuery(ISSUES_QUERY, [first_id, last_id], settings.DATABASE, trans):
        existing.setdefault(row["event_id"], []).append(row)

    written = 0
    for stop in stops:
        event_id = stop["event_id"]
        start = calendar.from_sql_text(stop["downtime_start"])
        end = calendar.from_sql_text(stop["downtime_end"])
        rows = existing.get(event_id, [])

        for index, issue in enumerate(build_plan(event_id, start, end, lists["technicians"])):
            response = issue["response"] if due(issue["response"]) else None
            fixed = issue["fixed"] if due(issue["fixed"]) else None
            reason_id = lists["reason_ids"][issue["reason"]] if fixed is not None else None  # reason with the fix
            response_text = calendar.to_sql_text(response) if response is not None else None
            fixed_text = calendar.to_sql_text(fixed) if fixed is not None else None

            if index >= len(rows):
                # Missing issue: insert once it is logged; later issues wait for it (they keep plan order)
                if not due(issue["logged"]):
                    break
                system.db.runPrepUpdate(
                    INSERT_ISSUE,
                    [event_id, issue["person"], calendar.to_sql_text(issue["logged"]),
                     response_text, reason_id, fixed_text],
                    settings.DATABASE, trans)
                written += 1
            else:
                # Existing issue: fill only empty fields that are now due
                row = rows[index]
                new_response = response_text if row["response_started"] is None else None
                new_fixed = fixed_text if row["fixed_at"] is None else None
                new_reason = reason_id if row["reason_id"] is None else None
                if new_response is not None or new_fixed is not None or new_reason is not None:
                    system.db.runPrepUpdate(
                        UPDATE_ISSUE, [new_response, new_reason, new_fixed, row["issue_id"]],
                        settings.DATABASE, trans)
                    written += 1

    return last_id, stops.getRowCount(), written
