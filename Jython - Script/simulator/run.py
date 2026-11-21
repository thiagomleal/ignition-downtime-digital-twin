# simulator/run.py
# The simulator's entry point. The Gateway timer event (Dedicated threading, Fixed Delay, 60 seconds)
# has one line: simulator.run.tick()
# Reference copy. The running copy is the Project Library script "simulator.run" in ShopfloorTools.
# Each tick:
#   1. Messages: from where the simulation stands up to "now", in windows of up to 90 days,
#      one transaction per window, with no pause until it catches up.
#   2. Issues: operators.process_batch, one transaction per batch of 500 stops, until a batch comes back short.
# Issues appear a few minutes after their stop: the SQL Agent job builds downtime_events every 5 minutes.
# On a failure the error goes to the Gateway log with its stack trace, the current transaction is rolled back
# (safely, even if the Gateway already closed it), and the tick ends;
# the next tick starts again from what was committed. (system_error_log is only for procedures and triggers.)
# Python 2 syntax (Jython 2.7).

from java.lang import Throwable
import datetime
import traceback  # format_exc() adds the stack trace (module and line) to logged errors

TRANSACTION_TIMEOUT_MS = 120000  # an open transaction is closed by the Gateway after 2 minutes
INSERT_ROWS = 500                # rows per INSERT: 4 values each, under SQL Server's 2,100-parameter limit

NOW_QUERY = "SELECT CONVERT(VARCHAR(23), SYSUTCDATETIME(), 121)"

# A missing insert_date (live rows) takes "now", like the column default
INSERT_PREFIX = "INSERT INTO dbo.sensor_messages (sensor_id, message_date, insert_date, is_running) VALUES "
INSERT_ROW = "(?, CAST(? AS DATETIME2(3)), ISNULL(CAST(? AS DATETIME2(3)), SYSUTCDATETIME()), ?)"


def _safe_rollback(logger, trans):
    # The Gateway may already have closed the transaction (inactivity timeout, incident 2026-11-04).
    # A failure here is only a warning, so it cannot hide the error that caused the rollback
    try:
        system.db.rollbackTransaction(trans)
    except (Exception, Throwable), error:
        logger.warn("Rollback failed (transaction probably closed by the Gateway): %s" % error)


def _safe_close(logger, trans):
    # Same as _safe_rollback, for the close in each finally block
    try:
        system.db.closeTransaction(trans)
    except (Exception, Throwable), error:
        logger.warn("Close failed (transaction probably closed by the Gateway): %s" % error)


def _insert_messages(rows, trans):
    # Inserts the rows from sensors.generate, INSERT_ROWS at a time
    database = simulator.settings.DATABASE
    for first in range(0, len(rows), INSERT_ROWS):
        chunk = rows[first:first + INSERT_ROWS]
        query = INSERT_PREFIX + ", ".join([INSERT_ROW] * len(chunk))
        values = []
        for row in chunk:
            values.extend(row)  # sensor_id, message_date, insert_date, is_running
        system.db.runPrepUpdate(query, values, database, trans)


def _position(states, start_date):
    # Where the simulation stands: the latest last message across mapped lines, or the start date
    dates = [line["last_date"] for line in states["lines"] if line["last_date"] is not None]
    if not dates:
        return start_date
    return max(dates)


def _run_messages(logger, start_date, now, live_from):
    # Message windows until "now". Returns True if it ended caught up, False after a failure
    settings = simulator.settings
    calendar = simulator.calendar
    window = datetime.timedelta(days=settings.HISTORY_BATCH_DAYS)
    started_behind = None

    while True:
        trans = system.db.beginTransaction(settings.DATABASE, system.db.READ_COMMITTED, TRANSACTION_TIMEOUT_MS)
        try:
            states = simulator.sensors.read_states(trans)
            until = min(_position(states, start_date) + window, now)
            if started_behind is None:
                started_behind = until < now  # more than one window behind at the start of the tick
            rows = simulator.sensors.generate(states, start_date, until, live_from)
            _insert_messages(rows, trans)
            system.db.commitTransaction(trans)
        # Exception catches Jython errors, Throwable catches Java errors such as SQL ones
        # The error is logged first, while its stack trace is still the current one
        except (Exception, Throwable), error:
            logger.error("Messages failed, rolling back: %s\n%s" % (error, traceback.format_exc()))
            _safe_rollback(logger, trans)
            return False
        finally:
            _safe_close(logger, trans)

        if until < now:
            logger.info("History: %d messages up to %s" % (len(rows), calendar.to_sql_text(until)))
            if not rows:
                # Nothing moved the position, so the next window would be the same one
                logger.warn("No messages generated before %s - stopped to avoid a loop" % calendar.to_sql_text(until))
                return False
        else:
            logger.debug("Live: %d messages" % len(rows))
            if started_behind:
                logger.info("History complete up to %s" % calendar.to_sql_text(now))
            return True


def _run_issues(logger, now_text):
    # Issue batches until one comes back short
    settings = simulator.settings
    try:
        lists = simulator.operators.read_lists(None)
    except (Exception, Throwable), error:
        logger.error("Issue lists failed: %s\n%s" % (error, traceback.format_exc()))
        return

    after_event_id = 0
    written = 0
    while True:
        trans = system.db.beginTransaction(settings.DATABASE, system.db.READ_COMMITTED, TRANSACTION_TIMEOUT_MS)
        try:
            after_event_id, stops, rows = simulator.operators.process_batch(trans, now_text, after_event_id, lists)
            system.db.commitTransaction(trans)
        except (Exception, Throwable), error:
            logger.error("Issues after event_id %s failed, rolling back: %s\n%s"
                         % (after_event_id, error, traceback.format_exc()))
            _safe_rollback(logger, trans)
            return
        finally:
            _safe_close(logger, trans)

        written += rows
        if stops < settings.OPERATOR_BATCH_ROWS:
            break

    if written:
        logger.debug("Issues: %d rows written" % written)


def tick():
    # Called by the Gateway timer every 60 seconds (Fixed Delay: never two ticks at once)
    settings = simulator.settings
    logger = system.util.getLogger(settings.LOGGER_NAME)

    try:
        start_date = settings.get_start_date()
    except ValueError, error:
        logger.error("Simulator stopped: %s\n%s" % (error, traceback.format_exc()))
        return

    # "Now" from SQL Server, read once per tick, as text (UTC)
    now_text = system.db.runScalarQuery(NOW_QUERY, settings.DATABASE)
    now = simulator.calendar.from_sql_text(now_text)
    live_from = now - datetime.timedelta(minutes=settings.LIVE_MARGIN_MINUTES)

    if _run_messages(logger, start_date, now, live_from):
        _run_issues(logger, now_text)
