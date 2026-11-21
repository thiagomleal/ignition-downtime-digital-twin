# populate.py
# Fills the fixed lists: roles, people, downtime_reasons, lines and sensor_line_mapping.
# Reference copy. The running copy is a Project Library script named "populate" in ShopfloorTools,
# called from the Gateway startup event with: populate.run()
# Safe to run more than once: only rows that are not there yet are inserted.
# All inserts are in one transaction: if one fails, none are kept.
# NOTE: DEMO_PASSWORD is fake, so recruiters can log in (documented exception to "no passwords in scripts").

from java.lang import Throwable
import traceback  # format_exc() adds the stack trace (module and line) to logged errors

DATABASE = "ShopfloorDB"
DEMO_PASSWORD = "Demo1234"

ROLES = ["Operator", "Technician", "Supervisor"]

# first name, last name, role, active_flag (1 = active, 0 = Non Active)
PEOPLE = [
    ("Ana", "Moreira", "Operator", 1),
    ("Ben", "Carter", "Operator", 1),
    ("Clara", "Nunes", "Operator", 1),
    ("David", "Lang", "Operator", 1),
    ("Elena", "Rossi", "Operator", 1),
    ("Felix", "Grant", "Operator", 1),
    ("Grace", "Okafor", "Operator", 1),
    ("Hugo", "Silva", "Operator", 1),
    ("Irene", "Walsh", "Operator", 1),
    ("Jonas", "Berg", "Operator", 1),
    ("Karen", "Doyle", "Technician", 1),
    ("Leo", "Martins", "Technician", 1),
    ("Mona", "Fischer", "Technician", 0),
    ("Nate", "Reyes", "Technician", 0),
    ("Olivia", "Hayes", "Supervisor", 1),
]

# "Waiting for technician" removed 2026-11-19: it is a state (nobody there yet), not a cause.
# A database built before then still has it, retired with active_flag = 0.
REASONS = [
    "Mechanical failure",
    "Electrical failure",
    "Material shortage",
    "Mixer contamination",
    "Temperature out of range",
    "Mold or die change",
    "Other",
    "Hydraulic failure",
    "Cooling system failure",
    "Hopper or feeder blockage",
    "Preventive maintenance",
    "Quality hold",
]

# line_id, line_num
LINES = [(1, 1), (2, 2), (3, 3), (4, 4), (5, 5), (6, 6), (7, 7), (8, 8), (9, 9), (10, 10)]

# sensor_id (YYMMDDS: install date + sequence of that day), line_id, effective_start, effective_end (None = current)
# Dates are text, so the Gateway's local time cannot shift them; they are UTC
MAPPINGS = [
    (2401011, 1, "2024-01-01 00:00:00", None),
    (2401012, 2, "2024-01-01 00:00:00", None),
    (2401013, 3, "2024-01-01 00:00:00", "2025-06-16 00:00:00"),  # past row: replaced by 2506161
    (2506161, 3, "2025-06-16 00:00:00", None),
    (2401014, 4, "2024-01-01 00:00:00", None),
    (2401015, 5, "2024-01-01 00:00:00", None),
    (2401016, 6, "2024-01-01 00:00:00", None),
    (2401017, 7, "2024-01-01 00:00:00", None),
    (2401018, 8, "2024-01-01 00:00:00", None),
    (2401019, 9, "2024-01-01 00:00:00", None),
    (2401021, 10, "2024-01-02 00:00:00", None),  # installed the next day: the sequence is one digit (9 per day)
]

# Each INSERT adds the row only if it does not exist yet; the last ? values are the existence check
INSERT_ROLE = """
    INSERT INTO dbo.roles (role_name)
    SELECT ?
    WHERE NOT EXISTS (SELECT 1 FROM dbo.roles WHERE role_name = ?)"""

# role_id is looked up by name, because IDENTITY assigns it
INSERT_PERSON = """
    INSERT INTO dbo.people (login, password, first_name, last_name, role_id, active_flag)
    SELECT ?, ?, ?, ?, r.role_id, ?
    FROM dbo.roles r
    WHERE r.role_name = ?
      AND NOT EXISTS (SELECT 1 FROM dbo.people WHERE login = ?)"""

INSERT_REASON = """
    INSERT INTO dbo.downtime_reasons (reason_name)
    SELECT ?
    WHERE NOT EXISTS (SELECT 1 FROM dbo.downtime_reasons WHERE reason_name = ?)"""

INSERT_LINE = """
    INSERT INTO dbo.lines (line_id, line_num)
    SELECT ?, ?
    WHERE NOT EXISTS (SELECT 1 FROM dbo.lines WHERE line_id = ?)"""

INSERT_MAPPING = """
    INSERT INTO dbo.sensor_line_mapping (sensor_id, line_id, effective_start, effective_end)
    SELECT ?, ?, CAST(? AS DATETIME2(3)), CAST(? AS DATETIME2(3))
    WHERE NOT EXISTS (SELECT 1 FROM dbo.sensor_line_mapping
                      WHERE sensor_id = ? AND effective_start = CAST(? AS DATETIME2(3)))"""


def _insert_rows(query, rows, trans):
    # Runs the query once per row; returns how many rows were really inserted
    count = 0
    for row in rows:
        count += system.db.runPrepUpdate(query, row, DATABASE, trans)
    return count


def run():
    # Inserts the fixed lists, parents first (people needs roles, sensor_line_mapping needs lines)
    logger = system.util.getLogger("ShopfloorTools.populate")
    trans = system.db.beginTransaction(DATABASE, system.db.READ_COMMITTED, 60000)
    try:
        roles = _insert_rows(INSERT_ROLE, [[name, name] for name in ROLES], trans)

        person_rows = []
        for first, last, role, active in PEOPLE:
            login = (first + "." + last).lower()
            person_rows.append([login, DEMO_PASSWORD, first, last, active, role, login])
        people = _insert_rows(INSERT_PERSON, person_rows, trans)

        reasons = _insert_rows(INSERT_REASON, [[name, name] for name in REASONS], trans)

        line_rows = [[line_id, line_num, line_id] for line_id, line_num in LINES]
        lines = _insert_rows(INSERT_LINE, line_rows, trans)

        mapping_rows = []
        for sensor_id, line_id, start, end in MAPPINGS:
            mapping_rows.append([sensor_id, line_id, start, end, sensor_id, start])
        mappings = _insert_rows(INSERT_MAPPING, mapping_rows, trans)

        system.db.commitTransaction(trans)
        logger.info("Inserted: %d roles, %d people, %d reasons, %d lines, %d mappings"
                    % (roles, people, reasons, lines, mappings))
    # Python 2 syntax. Exception catches Jython errors, Throwable catches Java errors such as SQL ones
    except (Exception, Throwable), error:
        system.db.rollbackTransaction(trans)
        logger.error("Populate failed, nothing was inserted: %s\n%s" % (error, traceback.format_exc()))
    finally:
        system.db.closeTransaction(trans)
