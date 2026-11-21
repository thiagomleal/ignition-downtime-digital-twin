# auth
# Who is logged in, and may they do this? Shared by every project that inherits from ParentModel.
# Created 2026-11-17. Reads the database only through the Named Query People/GetPersonByLogin
# (ParentModel, connection ShopfloorDB).
# The session's login comes from the Identity Provider ShopfloorLogin (User Source ShopfloorUsers).
# This is the real permission check: it runs on the Gateway when an action saves something.
# Disabling a button by role is only a convenience for the user, never a security check.
#
# Reference copy (added 2026-11-17): the running code is the ParentModel Project Library script
# "auth", inherited by ShopfloorTools. Keep this file and the Designer in step.
# Used by: report.export_filter (ShopfloorTools, require_role "Supervisor").

from java.lang import Throwable
import traceback  # format_exc() adds the stack trace (module and line) to logged errors

logger = system.util.getLogger("ParentModel.auth")

PERSON_QUERY = "People/GetPersonByLogin"


class AuthError(Exception):
    """Raised when nobody is logged in or the person's role does not allow the action.
    Its message is written for the user and can be shown on screen as it is."""
    pass


def current_person(session):
    """
    Returns the logged-in person as stored in ShopfloorDB, checked now (not at login time).

    Args:
        session: the Perspective session (self.session in a component script).

    Returns:
        dict or None: {"person_id": int, "role_name": str, "login": str}, or None when nobody is
        logged in, or when the login no longer matches an active person with an active role
        (for example someone who left after logging in).

    Raises:
        Exception / Throwable: any query error, re-raised after logging with its stack trace.
    """
    authenticated = session.props.auth.authenticated
    if not authenticated:
        return None
    login = session.props.auth.user.userName
    if not login:
        return None

    try:
        rows = system.dataset.toPyDataSet(system.db.execQuery(PERSON_QUERY, {"login": login}))
    # Python 2 syntax. Exception catches Jython errors, Throwable catches Java errors such as SQL ones
    except (Exception, Throwable), error:
        logger.error("current_person: %s failed for login %s: %s\n%s"
                     % (PERSON_QUERY, login, error, traceback.format_exc()))
        raise

    if len(rows) == 0:
        return None
    return {
        "person_id": rows[0]["person_id"],
        "role_name": rows[0]["role_name"],
        "login": login,
    }


def require_role(session, role_name, action):
    """
    Returns the logged-in person if their role is role_name; otherwise refuses.

    Args:
        session: the Perspective session (self.session in a component script).
        role_name (str): the role needed, e.g. "Supervisor".
        action (str): what is being attempted, for the log, e.g. "export filter".

    Returns:
        dict: the person from current_person (person_id, role_name, login).

    Raises:
        AuthError: nobody logged in, or the role does not match. Logged as a warning.
        Exception / Throwable: a query error from current_person.
    """
    person = current_person(session)
    if person is None:
        logger.warn("require_role: %s refused, nobody logged in (or inactive)" % action)
        raise AuthError("Log in first.")
    if person["role_name"] != role_name:
        logger.warn("require_role: %s refused for %s (role %s, needs %s)"
                    % (action, person["login"], person["role_name"], role_name))
        raise AuthError("Only a %s can do this." % role_name)
    return person
