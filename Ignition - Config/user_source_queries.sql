/*
    user_source_queries.sql
    Reference copy of the queries of the Ignition User Source "ShopfloorUsers"
    (Database type, Manual mode, database connection ShopfloorDB).
    These queries are NOT run from this file: each one is pasted into its own field in the Gateway
    web page (Platform > Security > User Sources > ShopfloorUsers). Keep this file and the Gateway
    in step: change one, change the other. Needed again to rebuild the Gateway (e.g. Docker).
    The sections below are in the same order as the fields on the 8.3 form.
    Why the users come from ShopfloorDB, not Ignition's internal user list: one list of people for
    both the login and the data, and users and roles travel with the database
    (Documentation\architecture.md, section 7).
    Rules:
    - Ignition fills each ? as a prepared-statement parameter, in order.
    - Column names username, firstname, lastname are the names Ignition expects (8.3 form).
    - The List Roles Query must return a column named rolename (8.3 form), so role_name is given
      that alias. The User's Role Query only needs the role in the first column; it uses the same
      alias to stay consistent.
    - useruuid is optional on the 8.3 form and is left out on purpose: if one query returns it,
      every query that supports it must return it too, and nothing in ShopfloorDB uses Ignition's
      user id (issues and filters store person_id). roleuuid is left out for the same reason.
    - Only active people (active_flag = 1) can log in or be found; people who left are never deleted.
    - Only active roles are given out.
    - login is case-insensitive (database collation); password is case-sensitive (column collation
      Latin1_General_CS_AS, script 003). Passwords are plain text: known risk, accepted for this
      portfolio project.
    Fields left empty: Badge Authentication Query, Contact Info Query, Schedule Adjustment Query,
    Extra Properties Query.
*/


-- ===== Authentication Query =====
-- Two ? in this order: login, password. Must return a row only when both are valid.
SELECT p.login      AS username,
       p.first_name AS firstname,
       p.last_name  AS lastname
FROM dbo.people AS p
WHERE p.login = ?
  AND p.password = ?
  AND p.active_flag = 1


-- ===== List Roles Query =====
-- No ?. Every active role. The column must be named rolename.
SELECT r.role_name AS rolename
FROM dbo.roles AS r
WHERE r.active_flag = 1
ORDER BY r.role_name


-- ===== User's Role Query =====
-- One ?: the login. Role names in the first column.
SELECT r.role_name AS rolename
FROM dbo.people AS p
INNER JOIN dbo.roles AS r
    ON r.role_id = p.role_id
WHERE p.login = ?
  AND p.active_flag = 1
  AND r.active_flag = 1


-- ===== Find User Query =====
-- One ?: the login. Returns a row if that active person exists.
SELECT p.login      AS username,
       p.first_name AS firstname,
       p.last_name  AS lastname
FROM dbo.people AS p
WHERE p.login = ?
  AND p.active_flag = 1


-- ===== List Users Query =====
-- No ?. Every active person.
SELECT p.login      AS username,
       p.first_name AS firstname,
       p.last_name  AS lastname
FROM dbo.people AS p
WHERE p.active_flag = 1
ORDER BY p.login
