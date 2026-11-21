Check# simulator/calendar.py
# Date rules shared by the simulator modules: weeks, Sundays, the Saturday shutdown and Monday restart,
# moving issue times off Sunday, and writing dates as text for SQL Server.
# Reference copy. The running copy is the Project Library script "simulator.calendar" in ShopfloorTools.
# Other modules call it by its full path (simulator.calendar.week_start(...)); never "import calendar",
# which would load Python's own calendar module instead.
# All dates are Python datetimes in UTC, with no time zone attached. No database access.
# The "move" functions take rng, the stop's random generator seeded with event_id, so a stop always
# gets the same times; they draw a number only when the time really lands on Sunday.

import datetime

SUNDAY = 6  # datetime.weekday(): Monday = 0 ... Sunday = 6


def week_start(moment):
    # Monday 00:00:00 of the moment's week; seeds each line's weekly profile
    midnight = datetime.datetime(moment.year, moment.month, moment.day)
    return midnight - datetime.timedelta(days=moment.weekday())


def is_sunday(moment):
    # True from Sunday 00:00:00 up to (not including) Monday 00:00:00
    return moment.weekday() == SUNDAY


def saturday_shutdown(moment):
    # Saturday 23:59:59 of the moment's week: running lines send "down"
    return week_start(moment) + datetime.timedelta(days=5, hours=23, minutes=59, seconds=59)


def monday_restart(moment):
    # Monday 00:00:00 after the week's Sunday: every line sends "running".
    # For a moment on Sunday, that is the next day
    return week_start(moment) + datetime.timedelta(days=7)


def add_random_minutes(moment, bounds, rng):
    # moment + a whole number of minutes from bounds (lowest, highest), both included
    return moment + datetime.timedelta(minutes=rng.randint(bounds[0], bounds[1]))


def move_logged_off_sunday(logged, rng):
    # A logged_at landing on Sunday moves to Monday 00:00 + 5 to 15 min; any other time is unchanged
    if not is_sunday(logged):
        return logged
    return add_random_minutes(monday_restart(logged), simulator.settings.SUNDAY_LOGGED_AFTER_MONDAY, rng)


def move_response_off_sunday(response, logged, rng):
    # A response_started landing on Sunday moves to 0 to 15 min after the later of logged and Monday 00:00.
    # logged is the value already moved by move_logged_off_sunday, so it can be Saturday or Monday.
    # Any other time is unchanged
    if not is_sunday(response):
        return response
    base = max(logged, monday_restart(response))
    return add_random_minutes(base, simulator.settings.SUNDAY_RESPONSE_AFTER_LOGGED, rng)


def to_sql_text(moment):
    # 'YYYY-MM-DD HH:MM:SS.fff', the DATETIME2(3) format. Sent as text so the Gateway's local time
    # cannot shift it. Milliseconds are cut, not rounded (DATETIME2(3) keeps no more)
    return "%s.%03d" % (moment.strftime("%Y-%m-%d %H:%M:%S"), moment.microsecond // 1000)


def from_sql_text(text):
    # The reverse of to_sql_text: 'YYYY-MM-DD HH:MM:SS.fff', as SQL Server sends it with
    # CONVERT(VARCHAR(23), <column>, 121), becomes a datetime with no time zone. None (a NULL) stays None
    if text is None:
        return None
    moment = datetime.datetime.strptime(text[:19], "%Y-%m-%d %H:%M:%S")
    if len(text) > 20:  # the '.fff' part
        moment += datetime.timedelta(milliseconds=int(text[20:23]))
    return moment
