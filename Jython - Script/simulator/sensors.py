# simulator/sensors.py
# Creates the sensor messages: state changes, 2-hour heartbeats, the Saturday 23:59:59 shutdown,
# the Monday 00:00:00 restart, and one daily message from each unmapped sensor.
# Reference copy. The running copy is the Project Library script "simulator.sensors" in ShopfloorTools.
# It reads where each line stopped (read_states) and works out the next messages (generate).
# It never writes: simulator.run inserts the returned rows in its own transaction.
# Every random choice uses a generator seeded with fixed values (line or sensor, and a time), scrambled
# by make_rng, so a restart continues exactly where it stopped and never writes a different history.
# Dates are read and returned as text (see "Dates exchanged as text" in the documentation).
# Python 2 syntax (Jython 2.7).

import datetime
import hashlib
import random

# Purpose numbers keep the seeds of different choices apart, even for the same sensor and time
_SEED_PROFILE = 1    # weekly profile: line_id + week start
_SEED_LENGTH = 2     # length of a state: sensor_id + state start
_SEED_INSERT = 3     # history insert_date delay: sensor_id + message_date

_UNMAPPED_TIME = datetime.timedelta(hours=12)  # unmapped sensors send at 12:00:00 UTC, always running

MAPPINGS_QUERY = """
    SELECT line_id, sensor_id,
           CONVERT(VARCHAR(23), effective_start, 121) AS effective_start,
           CONVERT(VARCHAR(23), effective_end, 121)   AS effective_end
    FROM dbo.sensor_line_mapping
    ORDER BY line_id, effective_start"""

# Per line: its last message, and when its current state started
# (the first message after the last message with a different state)
# OPTION (RECOMPILE) builds a fresh plan on every run: a plan cached on the first tick after a reset,
# with sensor_messages empty, took 1 min 54 s once the table held about 126,000 rows (incident 2026-11-05)
LINE_STATES_QUERY = """
    WITH line_messages AS
    (
        SELECT map.line_id, msg.message_id, msg.message_date, msg.is_running
        FROM dbo.sensor_line_mapping AS map
        INNER JOIN dbo.sensor_messages AS msg
            ON  msg.sensor_id = map.sensor_id
            AND msg.message_date >= map.effective_start
            AND (map.effective_end IS NULL OR msg.message_date < map.effective_end)
    )
    SELECT l.line_id,
           CONVERT(VARCHAR(23), last_msg.message_date, 121)    AS last_date,
           last_msg.is_running                                 AS last_state,
           CONVERT(VARCHAR(23), state_first.message_date, 121) AS state_start
    FROM dbo.lines AS l
    OUTER APPLY (SELECT TOP (1) lm.message_date, lm.is_running
                 FROM line_messages AS lm
                 WHERE lm.line_id = l.line_id
                 ORDER BY lm.message_date DESC, lm.message_id DESC) AS last_msg
    OUTER APPLY (SELECT TOP (1) lm.message_date
                 FROM line_messages AS lm
                 WHERE lm.line_id = l.line_id
                   AND lm.is_running <> last_msg.is_running
                 ORDER BY lm.message_date DESC) AS last_change
    OUTER APPLY (SELECT TOP (1) lm.message_date
                 FROM line_messages AS lm
                 WHERE lm.line_id = l.line_id
                   AND lm.message_date > ISNULL(last_change.message_date, '0001-01-01')
                 ORDER BY lm.message_date) AS state_first
    WHERE EXISTS (SELECT 1 FROM dbo.sensor_line_mapping AS map WHERE map.line_id = l.line_id)
    OPTION (RECOMPILE)"""

# Last daily message of an unmapped sensor, from the date it became unmapped
UNMAPPED_LAST_QUERY = """
    SELECT CONVERT(VARCHAR(23), MAX(message_date), 121)
    FROM dbo.sensor_messages
    WHERE sensor_id = ?
      AND message_date >= CAST(? AS DATETIME2(3))"""


def make_rng(*parts):
    # A random generator for these parts, e.g. make_rng("issues", 503). The same parts always give
    # the same numbers. The parts are joined into text and scrambled with MD5 before seeding: Jython's
    # random.Random gives almost the same first number for nearby seeds (1, 2, 3...), which biased
    # the issue counts (found by the data checks, 2026-11-05). Also used by simulator.operators
    text = "|".join([str(part) for part in parts])
    return random.Random(int(hashlib.md5(text).hexdigest()[:15], 16))  # first 15 hex digits = 60 bits


def _rng(purpose, number, moment):
    # A random generator for a purpose, a line or sensor number, and a time (to the millisecond)
    return make_rng(purpose, number, simulator.calendar.to_sql_text(moment))


def _pick(rng, options):
    # options: [(chance, value), ...] with chances out of 100; returns one value
    roll = rng.uniform(0, 100)
    total = 0.0
    for chance, value in options:
        total += chance
        if roll < total:
            return value
    return options[-1][1]  # only if the chances add up to slightly less than 100


def pick_profile(line_id, week_start):
    # The line's profile for that week: (name, values). The same week always gets the same profile
    rng = _rng(_SEED_PROFILE, line_id, week_start)
    profiles = [(chance, (name, values)) for name, chance, values in simulator.settings.PROFILES]
    return _pick(rng, profiles)


def next_change(line_id, sensor_id, state, state_start):
    # When the current state ends: (end, next state). 1 = running, 0 = down
    shutdown = simulator.calendar.saturday_shutdown(state_start)
    restart = simulator.calendar.monday_restart(state_start)

    # The Saturday shutdown period always lasts until the Monday restart
    if state == 0 and state_start >= shutdown:
        return restart, 1

    rng = _rng(_SEED_LENGTH, sensor_id, state_start)
    name, profile = pick_profile(line_id, simulator.calendar.week_start(state_start))

    if state == 1:
        low, high = profile["running_hours"]
        end = state_start + datetime.timedelta(seconds=rng.randint(low * 3600, high * 3600))
        if end >= shutdown:
            return shutdown, 0  # still running at the shutdown: goes down there
        return end, 0

    low, high = _pick(rng, profile["down"])  # short, medium or long stop
    end = state_start + datetime.timedelta(seconds=rng.randint(low * 60, high * 60))
    if end >= shutdown:
        return restart, 1  # still down at the shutdown: stays down until Monday
    return end, 1


def _sensor_at(mappings, moment):
    # The sensor mapped to the line at that moment; effective_end is exclusive. None if there is none
    for sensor_id, start, end in mappings:
        if start <= moment and (end is None or moment < end):
            return sensor_id
    return None


def _next_swap(mappings, after):
    # The first mapping start after that moment (a sensor replaced), or None
    starts = [start for sensor_id, start, end in mappings if start > after]
    if not starts:
        return None
    return min(starts)


def _message(sensor_id, moment, state, live_from):
    # (moment, row) for sorting; row = [sensor_id, message_date, insert_date, is_running] with dates as text.
    # Messages before live_from are history: insert_date = message_date + 0 to 3 seconds.
    # Live messages get None, so the database default fills insert_date
    insert_date = None
    if moment < live_from:
        low, high = simulator.settings.INSERT_DELAY_SECONDS
        delay = _rng(_SEED_INSERT, sensor_id, moment).randint(low * 1000, high * 1000)
        insert_date = simulator.calendar.to_sql_text(moment + datetime.timedelta(milliseconds=delay))
    row = [sensor_id, simulator.calendar.to_sql_text(moment), insert_date, state]
    return (moment, row)


def read_states(trans):
    # Where each line and each unmapped sensor stopped, read inside run's transaction
    database = simulator.settings.DATABASE
    from_text = simulator.calendar.from_sql_text

    lines = {}
    for row in system.db.runQuery(MAPPINGS_QUERY, database, trans):
        line = lines.setdefault(row["line_id"], {"line_id": row["line_id"], "mappings": []})
        line["mappings"].append((row["sensor_id"], from_text(row["effective_start"]),
                                 from_text(row["effective_end"])))

    for row in system.db.runQuery(LINE_STATES_QUERY, database, trans):
        line = lines[row["line_id"]]
        line["last_date"] = from_text(row["last_date"])
        line["state_start"] = from_text(row["state_start"])
        line["state"] = None
        if row["last_state"] is not None:
            line["state"] = 1 if row["last_state"] else 0  # BIT arrives as True / False

    unmapped = []
    for sensor_id, from_date in simulator.settings.UNMAPPED_SENSORS:
        last = system.db.runScalarPrepQuery(UNMAPPED_LAST_QUERY, [sensor_id, from_date + " 00:00:00"],
                                            database, trans)
        unmapped.append({"sensor_id": sensor_id,
                         "from": datetime.datetime.strptime(from_date, "%Y-%m-%d"),
                         "last_date": from_text(last)})

    return {"lines": lines.values(), "unmapped": unmapped}


def _walk_line(line, start_date, until, live_from, messages):
    # Adds the line's messages after its last message, up to and including until
    calendar = simulator.calendar
    mappings = line["mappings"]
    heartbeat = datetime.timedelta(minutes=simulator.settings.HEARTBEAT_MINUTES)

    def emit(moment, state):
        sensor_id = _sensor_at(mappings, moment)
        if sensor_id is not None:
            messages.append(_message(sensor_id, moment, state, live_from))

    if line["last_date"] is None:
        # First message: running, at the later of the simulation start and the line's first mapping
        first = max(start_date, mappings[0][1])
        if calendar.is_sunday(first):
            first = calendar.monday_restart(first)
        if first > until:
            return
        state = simulator.settings.FIRST_STATE
        state_start = last = first
        emit(first, state)
    else:
        state, state_start, last = line["state"], line["state_start"], line["last_date"]

    while True:
        end, next_state = next_change(line["line_id"], _sensor_at(mappings, state_start), state, state_start)
        while True:
            beat = last + heartbeat          # heartbeat: 2 hours after the last message
            swap = _next_swap(mappings, last)
            if end <= beat and (swap is None or end <= swap):
                # The state change comes first
                if end > until:
                    return
                emit(end, next_state)
                state, state_start, last = next_state, end, end
                break
            # A sensor swap or a heartbeat: the line's current state, sent by the sensor mapped then
            moment = swap if swap is not None and swap < beat else beat
            if moment > until:
                return
            if not calendar.is_sunday(moment):  # no messages on Sundays
                emit(moment, state)
            last = moment


def _walk_unmapped(sensor, start_date, until, live_from, messages):
    # One message a day at 12:00:00 UTC, always running, except Sundays
    calendar = simulator.calendar
    if sensor["last_date"] is None:
        day = max(sensor["from"], start_date)
    else:
        last = sensor["last_date"]
        day = datetime.datetime(last.year, last.month, last.day) + datetime.timedelta(days=1)
    while True:
        moment = day + _UNMAPPED_TIME
        if moment > until:
            return
        if not calendar.is_sunday(moment):
            messages.append(_message(sensor["sensor_id"], moment, 1, live_from))
        day += datetime.timedelta(days=1)


def generate(states, start_date, until, live_from):
    # All messages after where each line and unmapped sensor stopped, up to and including until.
    # states: from read_states. start_date: simulator.settings.get_start_date().
    # live_from: messages before it are history (insert_date filled); later ones are live (database default).
    # Returns rows [sensor_id, message_date, insert_date, is_running] sorted by time, dates as text
    messages = []
    for line in states["lines"]:
        _walk_line(line, start_date, until, live_from, messages)
    for sensor in states["unmapped"]:
        _walk_unmapped(sensor, start_date, until, live_from, messages)
    messages.sort(key=lambda item: (item[0], item[1][0]))  # by time, then sensor_id
    return [row for moment, row in messages]
