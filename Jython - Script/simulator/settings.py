# simulator/settings.py
# Every number the simulator uses, in one place. The other modules (calendar, sensors, operators, run)
# hold only logic. Changing a value here changes the generated data, but rows already written stay as they are.
# Reference copy. The running copy is the Project Library script "simulator.settings" in ShopfloorTools.
# Holds values and one check (get_start_date); it does not write to the database.
# Durations are in minutes unless the name says otherwise. Ranges are (lowest, highest), both included.
# Percentages are out of 100, always written as decimals (40.0, 4.5).

from java.lang import System
import datetime

DATABASE = "ShopfloorDB"
LOGGER_NAME = "ShopfloorTools.simulator"  # for system.util.getLogger(settings.LOGGER_NAME) in the simulator modules

# --- Start date ---
# Default first day of the history. The Gateway environment variable SIM_START_DATE (YYYY-MM-DD) replaces it.
# Changing it after data exists needs a database reset.
DEFAULT_START_DATE = "2024-01-01"
MIN_START_DATE = datetime.datetime(2024, 1, 1)  # downtime_events rejects earlier dates (CK_downtime_events_start_min)

# --- Sensors ---
FIRST_STATE = 1             # every line starts running (decided 2026-11-03, option A); 1 = running, 0 = down
HEARTBEAT_MINUTES = 120     # a message every 2 hours after the sensor's last message, if the state did not change
INSERT_DELAY_SECONDS = (0, 3)  # history only: insert_date = message_date + 0 to 3 seconds (live rows use the default)
LIVE_MARGIN_MINUTES = 2     # messages from the last 2 minutes before "now" are live; older ones are history

# Weekly profile of each line (Monday to Saturday), picked with the chance shown
# running_hours: how long a running period lasts
# down: (chance, (lowest, highest) minutes) for short, medium and long stops
PROFILES = [
    ("Stable", 40.0, {
        "running_hours": (4, 48),
        "down": [(70.0, (15, 45)), (25.0, (45, 120)), (5.0, (120, 480))],
    }),
    ("Typical", 35.0, {
        "running_hours": (2, 24),
        "down": [(70.0, (15, 45)), (25.0, (45, 120)), (5.0, (120, 480))],
    }),
    ("Troubled", 25.0, {
        "running_hours": (1, 12),
        "down": [(70.0, (15, 60)), (25.0, (60, 180)), (5.0, (180, 720))],
    }),
]

# Sensors with no current mapping: one message a day, except Sundays, from the date shown (UTC)
UNMAPPED_SENSORS = [
    (2401013, "2025-06-16"),  # old Line 3 sensor, replaced by 2506161
    (2607011, "2026-07-01"),  # installed but never assigned to a line
]

# --- Batches ---
HISTORY_BATCH_DAYS = 90     # messages: simulated days per transaction while behind
OPERATOR_BATCH_ROWS = 500   # issues: periods read per transaction
OPERATOR_LOOKBACK_HOURS = 24  # periods that ended within this time are still read (late fixes)

# --- Issues ---
# How many issues a stop gets: (count, chance)
ISSUE_COUNTS = [(1, 95.0), (2, 4.5), (3, 0.5)]

LOGGED_AFTER_START = (1, 7)     # logged_at = stop start + 1 to 7 min
RESPONSE_AFTER_LOGGED = (1, 7)  # response_started = logged_at + 1 to 7 min
FIX_BEFORE_END = (0, 10)        # fixed_at = stop end - 0 to 10 min, never before response_started
LATE_FIX_PERCENT = 5.0          # chance that a fix is logged after the line restarted
LATE_FIX_AFTER_END = (5, 60)    # late fixed_at = stop end + 5 to 60 min

# Stops that run through Sunday. Their fix always follows this rule; the late fix chance does not apply
SUNDAY_FIX_AFTER_MONDAY = (30, 120)   # fixed_at = Monday 00:00 + 30 to 120 min, after the restart
SUNDAY_LOGGED_AFTER_MONDAY = (5, 15)  # a logged_at landing on Sunday moves to Monday 00:00 + 5 to 15 min
# A response_started landing on Sunday moves to 0 to 15 min after the later of logged_at and Monday 00:00
# (logged_at can stay on Saturday, e.g. logged Sat 23:55 -> response Mon 00:00 to 00:15)
SUNDAY_RESPONSE_AFTER_LOGGED = (0, 15)

# --- Reasons ---
# Names must match dbo.downtime_reasons exactly: the operators module looks them up by name.
# Several issues on one stop get different reasons.
OTHER_REASON = "Other"
OTHER_PERCENT = 5.0         # chance of "Other", whatever the stop length

SHORT_STOP_LIMIT = 45       # under 45 min = short
LONG_STOP_LIMIT = 120       # over 120 min = long; from 45 to 120 min = medium

# "Waiting for technician" removed 2026-11-19: it is a state (nobody there yet), not a cause, and the
# reason is the cause confirmed when the fix is logged. Issues already fixed keep it.
REASONS_SHORT = [
    "Material shortage",
    "Hopper or feeder blockage",
    "Quality hold",
    "Temperature out of range",
]
REASONS_MEDIUM = [
    "Mold or die change",
    "Mixer contamination",
    "Electrical failure",
    "Hopper or feeder blockage",
    "Temperature out of range",
]
REASONS_LONG = [
    "Mechanical failure",
    "Hydraulic failure",
    "Cooling system failure",
    "Electrical failure",
    "Preventive maintenance",
]

RESPONSIBLE_ROLE = "Technician"  # only active people with this role are responsible for issues


def get_start_date():
    # Returns the first day of the history as a datetime (UTC, midnight).
    # Reads SIM_START_DATE from the Gateway's environment; if it is not set, uses DEFAULT_START_DATE.
    # A badly written date or one before 2024-01-01 raises an error, so the simulator stops
    # with a clear message in the Gateway log instead of quietly using the default.
    text = System.getenv("SIM_START_DATE")  # None when the variable is not set
    if text is None or text.strip() == "":
        text = DEFAULT_START_DATE
    text = text.strip()

    try:
        start = datetime.datetime.strptime(text, "%Y-%m-%d")
    except ValueError:
        raise ValueError("SIM_START_DATE must be written YYYY-MM-DD, got: %s" % text)

    if start < MIN_START_DATE:
        raise ValueError("SIM_START_DATE cannot be before 2024-01-01, got: %s" % text)
    return start
