# Database

## 1. Overview

**ShopfloorDB** is the single Microsoft SQL Server database behind the project. It holds the raw
sensor readings, the running and down periods computed from them, the issues logged against each
stop, the saved report filters, and the people and roles used for the Ignition login.

**How it is built.** The numbered scripts in `SQL\build\` are run in order (001 to 022) in SQL Server
Management Studio, with an admin login. The Ignition login (`ignition_user`) cannot create objects.

| Scripts | Creates |
|---|---|
| 001 to 011 | The 11 tables |
| 012 | Procedure `sp_compute_downtime_events` (sensor messages to periods) |
| 013 | SQL Agent job that runs 012 every 5 minutes |
| 014 | Trigger that blocks overlapping sensor assignments |
| 015 to 017 | Procedures: sensor reassignment, report summary, downtime log |
| 018 | View of messages from unmapped sensors |
| 019 | EXECUTE grants for `ignition_user` |
| 020 | Function that converts epoch milliseconds to UTC |
| 021, 022 | Procedures: save a filter, downtime log checklists |

**Conventions**

- **Names:** snake_case everywhere. Every constraint and index is named with a prefix (`PK_`, `FK_`,
  `UQ_`, `CK_`, `DF_`, `IX_`), never left to SQL Server's generated names.
- **Times:** stored in UTC as `DATETIME2(3)` (milliseconds). Columns that record "when the row was
  written" default to `SYSUTCDATETIME()`. Columns whose value must come from the user or the sensor
  have no default on purpose.
- **States:** `BIT`, 1 = running, 0 = down.
- **Soft delete:** people, roles, reasons and filters are never deleted; `active_flag = 0` retires them.
- **Safe to run twice:** each table script checks `OBJECT_ID` first and prints "already exists -
  skipped" instead of failing; it never drops or changes a table. Procedures, the trigger, the view and
  the function use `CREATE OR ALTER`.

## 2. Entity-relationship diagram

Solid lines are foreign keys. Dashed lines are links kept by the code with no foreign key, on
purpose (explained in section 3). `system_error_log` has no links: it must accept a row whatever state
the rest of the database is in.

```mermaid
erDiagram
    roles ||--o{ people : "role_id"
    lines ||--o{ sensor_line_mapping : "line_id"
    lines ||--o{ downtime_events : "line_id"
    lines ||--o{ downtime_filter_exclusions : "line_id"
    downtime_events ||--o{ downtime_issues : "event_id"
    people ||--o{ downtime_issues : "person_id"
    downtime_reasons |o--o{ downtime_issues : "reason_id"
    people ||--o{ downtime_filters : "created_by"
    people |o--o{ downtime_filters : "deleted_by"
    downtime_filters ||--o{ downtime_filter_exclusions : "filter_id"
    sensor_line_mapping }o..o{ sensor_messages : "sensor_id (no FK)"
    sensor_messages ||..o{ downtime_events : "start_message_id (no FK)"

    lines {
        SMALLINT line_id PK
        SMALLINT line_num UK
    }
    roles {
        SMALLINT role_id PK
        NVARCHAR role_name UK
    }
    people {
        INT person_id PK
        NVARCHAR login UK
        SMALLINT role_id FK
    }
    downtime_reasons {
        SMALLINT reason_id PK
        NVARCHAR reason_name UK
    }
    sensor_line_mapping {
        INT id PK
        INT sensor_id
        SMALLINT line_id FK
    }
    sensor_messages {
        BIGINT message_id PK
        INT sensor_id
    }
    downtime_events {
        BIGINT event_id PK
        SMALLINT line_id FK
        BIGINT start_message_id
    }
    downtime_issues {
        INT issue_id PK
        BIGINT event_id FK
        INT person_id FK
        SMALLINT reason_id FK
    }
    downtime_filters {
        INT filter_id PK
        INT created_by FK
        INT deleted_by FK
    }
    downtime_filter_exclusions {
        INT exclusion_id PK
        INT filter_id FK
        SMALLINT line_id FK
    }
    system_error_log {
        INT error_id PK
    }
```

## 3. Tables

Each table lists its columns, then its keys and indexes, then the rules the table cannot enforce by
itself (kept by a procedure, the simulator or the screen instead).

### 3.1 Reference lists

#### `lines` (001)

Maps each system line (the id used everywhere in the database) to its physical line number on the
shop floor. The screens build the "L-03" label from `line_num`.

| Column | Type | Null | Notes |
|---|---|---|---|
| line_id | SMALLINT | No | Primary key. Entered by hand, no IDENTITY |
| line_num | SMALLINT | No | Physical line number. Unique, must be greater than 0 |

Keys: `PK_lines` (line_id), `UQ_lines_line_num`, `CK_lines_line_num_positive`.

#### `roles` (002)

The roles a person can have. Each person has exactly one. The demo data has three: Operator,
Technician and Supervisor.

| Column | Type | Null | Notes |
|---|---|---|---|
| role_id | SMALLINT IDENTITY | No | Primary key |
| role_name | NVARCHAR(50) | No | Unique |
| active_flag | BIT | No | Default 1; 0 = no longer used |

Keys: `PK_roles`, `UQ_roles_role_name`.

#### `people` (003)

Everyone who can log in to Ignition and be responsible for an issue. Ignition reads this table
directly for the login (Database User Source), so there is one list of people for both.

| Column | Type | Null | Notes |
|---|---|---|---|
| person_id | INT IDENTITY | No | Primary key |
| login | NVARCHAR(50) | No | Unique, case-insensitive ('Admin' = 'admin') |
| password | VARCHAR(50) | No | Case-sensitive collation (`Latin1_General_CS_AS`). Plain text: see the note below |
| first_name | NVARCHAR(50) | No | Duplicate names allowed |
| last_name | NVARCHAR(50) | No | |
| role_id | SMALLINT | No | FK to `roles` |
| active_flag | BIT | No | Default 1; 0 = left the company (never deleted) |

Keys: `PK_people`, `UQ_people_login`, `FK_people_roles`. Index: `IX_people_role_id` (foreign keys
are not indexed automatically).

Passwords are stored as plain text so the demo logins work out of the box. This is a known security
risk; a production system would store salted hashes.

#### `downtime_reasons` (004)

The fixed list of downtime causes. No categories.

| Column | Type | Null | Notes |
|---|---|---|---|
| reason_id | SMALLINT IDENTITY | No | Primary key |
| reason_name | NVARCHAR(50) | No | Unique |
| active_flag | BIT | No | Default 1; 0 = retired (kept for the history of old issues) |

Keys: `PK_downtime_reasons`, `UQ_downtime_reasons_reason_name`.

### 3.2 Sensors

#### `sensor_line_mapping` (005)

Which sensor belongs to which line, and from when to when. A replaced or moved sensor keeps its
past row, so its history stays with the right line.

| Column | Type | Null | Notes |
|---|---|---|---|
| id | INT IDENTITY | No | Primary key |
| sensor_id | INT | No | 1 to 9999999 (up to 7 digits) |
| line_id | SMALLINT | No | FK to `lines` |
| effective_start | DATETIME2(3) | No | Default now (UTC), for live assignments only; historical rows must give the real date |
| effective_end | DATETIME2(3) | Yes | NULL = current assignment; must be after the start |

Keys: `PK_sensor_line_mapping`, `FK_sensor_line_mapping_lines`, `CK_sensor_line_mapping_sensor_id`,
`CK_sensor_line_mapping_dates`.

Indexes:

| Index | Columns | Purpose |
|---|---|---|
| IX_sensor_line_mapping_sensor | (sensor_id, effective_start) INCLUDE (effective_end, line_id) | "This sensor at this time belongs to which line?", used by 012 and 018 |
| IX_sensor_line_mapping_line_id | (line_id) | Covers the foreign key |
| UQ_sensor_line_mapping_current_sensor | (sensor_id) WHERE effective_end IS NULL | One current line per sensor |
| UQ_sensor_line_mapping_current_line | (line_id) WHERE effective_end IS NULL | One current sensor per line |

Time ranges include their start and exclude their end: at a sensor swap, that moment belongs to the
new sensor. The two filtered unique indexes only cover current rows; overlapping past ranges are
blocked by the trigger in 014 (section 4). Gaps (a line with no sensor for a while) are allowed.

#### `sensor_messages` (006)

Raw sensor readings, inserted by the Ignition simulator: one message when a sensor's state changes,
and a heartbeat every 2 hours otherwise. Rows are never edited or deleted. This is the largest table.

| Column | Type | Null | Notes |
|---|---|---|---|
| message_id | BIGINT IDENTITY | No | Primary key |
| sensor_id | INT | No | 1 to 9999999 |
| message_date | DATETIME2(3) | No | When the sensor took the reading. No default: it must come from the sensor |
| insert_date | DATETIME2(3) | No | Default now (UTC): when the row reached the database. Comparing it with message_date shows late data |
| is_running | BIT | No | 1 = running, 0 = down |

Keys: `PK_sensor_messages`, `CK_sensor_messages_sensor_id`. Index:
`IX_sensor_messages_sensor_date` (sensor_id, message_date) INCLUDE (is_running), used by 012.

No foreign key to `sensor_line_mapping` on purpose: readings from sensors with no line assigned are
kept, and the view in 018 makes them visible. If two messages of a sensor share the same time, the
highest message_id wins.

### 3.3 Downtime

#### `downtime_events` (007)

One row per period of a line, running or down, computed from `sensor_messages` by
`sp_compute_downtime_events` (012). It is a stored table, not a view, so the report stays fast and
each stop has a fixed id for its issues.

| Column | Type | Null | Notes |
|---|---|---|---|
| event_id | BIGINT IDENTITY | No | Primary key |
| line_id | SMALLINT | No | FK to `lines` |
| is_running | BIT | No | 1 = running period, 0 = down period (a stop) |
| downtime_start | DATETIME2(3) | No | When the period started; not before 2024-01-01 |
| downtime_end | DATETIME2(3) | Yes | NULL = open period; must be after the start (so zero-length periods are rejected) |
| duration_min | DECIMAL(10,2) | Yes | Persisted computed column: seconds between start and end / 60. NULL while the period is open |
| start_message_id | BIGINT | No | The `sensor_messages` row that started the period, to trace a stop back to its reading |
| updated_at | DATETIME2(3) | No | Default now (UTC); also set by 012 when it closes a period |

Keys: `PK_downtime_events`, `FK_downtime_events_lines`, `CK_downtime_events_end_after_start`,
`CK_downtime_events_start_message_id` (> 0), `CK_downtime_events_start_min`.

Indexes:

| Index | Columns | Purpose |
|---|---|---|
| UQ_downtime_events_line_start | (line_id, downtime_start), unique | A line cannot have two periods starting at the same moment; also the lookup used by every procedure, and it covers the foreign key |
| UQ_downtime_events_open_per_line | (line_id) WHERE downtime_end IS NULL, unique | At most one open period per line |

No foreign key to `sensor_messages` on purpose, so old messages could be archived later.

Rules kept by 012, not by the table: periods of a line never overlap (each starts where the previous
one ends), and two periods in a row never have the same state (a period closes only on a real state
change). Each line's open period marks where processing stopped, so no bookmark table is needed.

`duration_min` is NULL while a period is open, so the report procedures calculate "time so far" for
open periods themselves.

#### `downtime_issues` (008)

One row per cause logged against a stop. One stop can have several causes, so one event can have
several issues. A row is created only when a person logs the issue, never assumed from the stop
itself (some stops are planned maintenance).

| Column | Type | Null | Notes |
|---|---|---|---|
| issue_id | INT IDENTITY | No | Primary key |
| event_id | BIGINT | No | FK to `downtime_events`: the stop this cause belongs to |
| person_id | INT | No | FK to `people`: the person responsible for the fix |
| logged_at | DATETIME2(3) | No | Default now (UTC): when the issue was logged |
| response_started | DATETIME2(3) | Yes | NULL until the response starts; not before 2024-01-01 |
| reason_id | SMALLINT | Yes | FK to `downtime_reasons`. NULL while troubleshooting (the screens show "Troubleshooting") |
| fixed_at | DATETIME2(3) | Yes | NULL = open issue; not before response_started |
| updated_at | DATETIME2(3) | No | Default now (UTC); any update must also set it |

Keys: `PK_downtime_issues`, `FK_downtime_issues_events`, `FK_downtime_issues_reasons`,
`FK_downtime_issues_people`, and three CHECKs:

| CHECK | Rule |
|---|---|
| CK_downtime_issues_fixed_after_response | fixed_at is not before response_started |
| CK_downtime_issues_fixed_requires_details | Closing an issue (fixed_at filled) needs response_started and reason_id |
| CK_downtime_issues_response_min | response_started is not before 2024-01-01 |

Indexes: `IX_downtime_issues_event_id` (event_id, not unique: covers the foreign key and the log
join), and `IX_downtime_issues_open` (logged_at) INCLUDE (event_id) WHERE fixed_at IS NULL, a small
filtered index of open issues for finding issues open too long.

Rule kept outside the table: an issue may only point at a down period (`is_running = 0`). A CHECK
cannot look into another table, so the simulator and the screens keep it.

### 3.4 Saved filters

#### `downtime_filters` (009)

A named filter saved from the report's exclusion tool: the report period plus its exclusions (the
exclusion rows are in the next table). Saving always creates a new row, never overwrites one.

| Column | Type | Null | Notes |
|---|---|---|---|
| filter_id | INT IDENTITY | No | Primary key |
| filter_name | NVARCHAR(100) | No | The name the user typed; unique among active filters |
| created_by | INT | No | FK to `people` |
| created_at | DATETIME2(3) | No | Default now (UTC) |
| period_start | DATETIME2(3) | No | Report period start; not before 2024-01-01 |
| period_end | DATETIME2(3) | No | Report period end; must be after the start |
| active_flag | BIT | No | Default 1; 0 = deleted (soft delete) |
| deleted_by | INT | Yes | FK to `people`; NULL while active |
| deleted_at | DATETIME2(3) | Yes | NULL while active |

Keys: `PK_downtime_filters`, `FK_downtime_filters_created_by`, `FK_downtime_filters_deleted_by`,
`CK_downtime_filters_end_after_start`, `CK_downtime_filters_period_start_min`, and
`CK_downtime_filters_soft_delete` (active: deleted_by and deleted_at both NULL; deleted: both filled).

Index: `UQ_downtime_filters_active_name` (filter_name) WHERE active_flag = 1, unique, so a deleted
filter's name can be used again.

The report buttons (Last 24 Hours / 7 Days / 30 Days) only fill in the start and end, so a saved
filter always stores the actual dates.

#### `downtime_filter_exclusions` (010)

One row per exclusion in a saved filter: a line left out of the report for a time range. A filter
may have no exclusions. Rows are never changed, and a soft-deleted filter keeps its rows.

| Column | Type | Null | Notes |
|---|---|---|---|
| exclusion_id | INT IDENTITY | No | Primary key |
| filter_id | INT | No | FK to `downtime_filters` |
| line_id | SMALLINT | No | FK to `lines` |
| exclusion_start | DATETIME2(3) | No | Not before 2024-01-01 |
| exclusion_end | DATETIME2(3) | No | Must be after the start |

Keys: `PK_downtime_filter_exclusions`, `FK_downtime_filter_exclusions_filters`,
`FK_downtime_filter_exclusions_lines`, `CK_downtime_filter_exclusions_end_after_start`,
`CK_downtime_filter_exclusions_start_min`. Index: `IX_downtime_filter_exclusions_filter_id`
(foreign key, and "all exclusions of filter X" when a filter is loaded).

Rules kept outside the table:

- Exclusions of the same line in one filter must not overlap. A CHECK cannot compare rows, so
  `sp_save_downtime_filter` (021) rejects an overlap before saving.
- An exclusion may reach outside the filter's period. The report counts only the part inside the
  period and warns the user that it was cut.

### 3.5 Support

#### `system_error_log` (011)

One row per unexpected failure of a stored procedure. It protects the system from itself; it is
never used for production events (plant alarms belong in Ignition).

| Column | Type | Null | Notes |
|---|---|---|---|
| error_id | INT IDENTITY | No | Primary key; `ORDER BY error_id DESC` = latest first |
| source_object | NVARCHAR(128) | No | The procedure whose CATCH block logged the error |
| run_started | DATETIME2(3) | No | When that execution began (groups the errors of one run) |
| error_number | INT | No | `ERROR_NUMBER()` |
| error_severity | INT | No | `ERROR_SEVERITY()` |
| error_state | INT | No | `ERROR_STATE()` |
| error_procedure | NVARCHAR(128) | Yes | `ERROR_PROCEDURE()`: where the error happened (can be a nested procedure or a trigger) |
| error_line | INT | Yes | `ERROR_LINE()` |
| error_message | NVARCHAR(4000) | No | `ERROR_MESSAGE()` |
| logged_at | DATETIME2(3) | No | Default now (UTC) |

Key: `PK_system_error_log`. No foreign keys, so the log accepts a row whatever state the rest of the
database is in.

How rows are written:

- A procedure's CATCH block rolls back first, then inserts the log row, then re-raises the error
  with THROW. A row inserted before the rollback would be rolled back too, and THROW keeps the SQL
  Agent job marked as failed.
- Expected rejections (error numbers 50001 and up, section 8) go back to the caller without a log row.
- A trigger runs inside the caller's transaction, so it cannot log its own errors; the calling
  procedure logs them.
- The read-only procedures (016, 017, 022) log only when they are not called inside another
  transaction, because a log row written there could be rolled back with it.

## 4. Trigger, view and function

### `trg_sensor_line_mapping_no_overlap` (014)

`AFTER INSERT, UPDATE` on `sensor_line_mapping`. Rejects any change that would leave two rows with
overlapping time ranges and:

- the same line: two sensors on one line at the same time, or
- the same sensor: one sensor on two lines (or the same assignment twice) at the same time.

It covers past ranges too, which the filtered unique indexes of 005 cannot. Ranges that only touch
(one ends exactly when the next starts) do not overlap. On an overlap it raises error 50001 naming
both rows, and the whole statement is undone.

### `v_unmapped_sensor_messages` (018)

Every `sensor_messages` row that no mapping covers at that moment, using the same rule as 012 (start
included, end excluded). Columns: message_id, sensor_id, message_date, insert_date, is_running.

012 ignores these messages, so they never become periods; the view makes them visible instead of
silently dropped. No log table: the raw rows stay in `sensor_messages`, so nothing is stored twice.
It reads every message, so it gets slower as the table grows (accepted). It has no ORDER BY; the
caller sorts.

### `fn_epoch_ms_to_utc` (020)

`fn_epoch_ms_to_utc(@ms BIGINT) RETURNS DATETIME2(3)`. Turns epoch milliseconds (milliseconds since
1970-01-01 00:00 UTC, the number a Perspective date input gives) into a UTC date. NULL gives NULL.

Screens and SQL exchange dates as epoch milliseconds because a number has no time zone, so nothing
can shift it on the way. The Named Queries convert their date parameters first, because EXEC cannot
take a function call as a parameter value:

```sql
DECLARE @start DATETIME2(3) = dbo.fn_epoch_ms_to_utc(:period_start);
EXEC dbo.sp_get_downtime_summary @period_start = @start, ...
```

The way back needs no function: `DATEDIFF_BIG(MILLISECOND, '1970-01-01', column)`, as in 016 and 017.
`DATEADD` takes an INT, which is too small for epoch milliseconds, so the function adds whole days
first, then the remaining milliseconds. `WITH SCHEMABINDING` marks it as deterministic.

## 5. Stored procedures

All procedures use `CREATE OR ALTER` and are saved with `ANSI_NULLS` and `QUOTED_IDENTIFIER` ON
(needed for the filtered indexes and the persisted column). Dates in parameters are UTC.

### `sp_compute_downtime_events` (012)

Turns new sensor messages into periods in `downtime_events`. Called only by the SQL Agent job
(section 6). No parameters.

1. For each line, reads only the messages newer than its open period, matched to the line through
   `sensor_line_mapping` by date. Unmapped sensors drop out here.
2. When several messages of a line share the same time, keeps the highest message_id.
3. Compares each message with the state before it (`LAG`). Heartbeats that repeat the same state
   drop out; only real state changes remain.
4. Closes each line's open period at its first state change (and sets updated_at).
5. Inserts one new period per state change, each ending where the next one starts (`LEAD`). The
   last one stays open.

Everything runs in one transaction, so a failed run leaves no partial periods. `WITH RECOMPILE`
builds a fresh plan on every run: a plan cached while the tables were empty once made each run take
35 to 47 seconds instead of 1 to 2.

Known limitation: a message dated before its line's open period is ignored. Not expected here,
because the simulator inserts messages in time order.

### `sp_reassign_sensor_line` (015)

Makes a sensor the current sensor of a line, from now (never back-dated, which would contradict
periods already built). Covers replacing a line's sensor and moving a sensor to another line, which
leaves its old line without a sensor.

- Parameters: `@sensor_id INT`, `@new_line_id SMALLINT`.
- Closes the sensor's current mapping and the new line's current mapping at the same moment, then
  opens the new one. The ranges touch, so the 014 trigger accepts them.
- Blocked when either line has open downtime or an open issue.
- The current mappings are read `WITH (UPDLOCK, HOLDLOCK)`, so two moves made at the same moment
  cannot both pass the checks.
- Returns the rows it changed, labeled 'opened' or 'closed'.
- Errors: 50010 to 50014.

Not used by a screen yet (the sensor reassignment screen is planned). Known limitations: the
open-downtime check reads `downtime_events`, which the job updates every 5 minutes, so a line that
stopped in the last few minutes may not show as down yet; and nothing records who made a
reassignment.

### `sp_get_downtime_summary` (016)

The report behind the main screen: plant summary and per-line breakdown for a period, minus the
exclusions on screen. Called by `Report/GetDowntimeSummary`. Read-only.

- Parameters: `@period_start`, `@period_end`, `@exclusions_json NVARCHAR(MAX) = NULL`, a JSON array
  of exclusions with UTC text dates, e.g.
  `[{"line_id":3,"exclusion_start":"2026-11-01 06:00:00","exclusion_end":"2026-11-01 08:00:00"}]`.
- Counting ends at now: open periods count up to now, never into the future.
- Exclusions are cut to the period (`exclusions_cut` tells the screen to warn), then overlapping or
  touching exclusions of a line are merged ("gaps and islands"), so no time is subtracted twice.
- Lists every line that had a sensor mapping at any time during the period.
- Time with no period (before a line's first message, or while it had no sensor) is "no data" and
  treated as excluded.
- The weekly Saturday-to-Monday shutdown counts as downtime; planned stops are removed only with
  exclusions.
- Returns one result set: one row per line (`row_type` 'line') and one plant row ('plant'), so it can
  be captured with `INSERT ... EXEC`.

| Column | Meaning |
|---|---|
| row_type | 'line' or 'plant' |
| line_id, line_num | The line (NULL in the plant row) |
| run_min, down_min | Running and down minutes, excluded time removed |
| excluded_min, no_data_min | Excluded minutes; minutes with no period |
| uptime_pct | run / (run + down); NULL when there is nothing to count |
| status | 'normal', 'partial' (some exclusion applied), 'excluded' (nothing left to count), 'no data' |
| lines_counted | Plant row: number of 'normal' and 'partial' lines in its totals |
| exclusions_cut | Plant row: exclusions that reached outside the period |
| counting_end | Plant row: where counting stopped, in epoch milliseconds |

Errors: 50020 to 50022.

### `sp_get_downtime_log` (017)

The downtime log: the stops of the chosen lines that overlap a period, **one row per stop**, with all
the stop's issues summarized in that row. Called by `Report/GetDowntimeLog`. Read-only.

- Parameters: `@period_start`, `@period_end`, and three optional JSON arrays of ids: `@line_ids`,
  `@reason_ids`, `@person_ids`. NULL, an empty text or `[]` means no filter (all lines).
- Only down periods. Weekend shutdowns (down periods starting at exactly Saturday 23:59:59) are left
  out: they are planned, not failures.
- A stop is shown whole, even when it starts before or ends after the period.
- Filters: a stop is kept when at least one of its issues matches every list that is set (both
  lists set = the same issue must match both). The row still lists all its issues. Stops with no
  issue drop out when a filter is set.
- Dates are returned as epoch milliseconds. Sorted by downtime_start, then line_num.
- Needs SQL Server 2017 or later (`STRING_AGG ... WITHIN GROUP`).

| Column | Meaning |
|---|---|
| event_id, line_id, line_num | The stop and its line |
| downtime_start, downtime_end | Start and end ("Line Restarted"); end NULL while ongoing |
| duration_min | Stored duration, or minutes so far while ongoing |
| stop_status | 'ongoing' or 'ended' |
| issue_count, open_issue_count | How many issues, how many still open |
| issue_status | 'no issue', 'open' (any issue open) or 'fixed' (all fixed) |
| response_started | The first response |
| fixed_at | When the last issue was fixed; NULL while any issue is open |
| reasons, responsible | Every issue's reason and person, separated by '; ', in logged order (position 1 of one matches position 1 of the other). No reason yet = 'Troubleshooting' |
| issue_open_min | Minutes the oldest open issue has been open |

An ended stop with an open issue is the "line restarted before the fix was logged" case, which the
screen highlights. Errors: 50030 to 50034.

### `sp_save_downtime_filter` (021)

Saves a named filter from the report's EXPORT popup: one row in `downtime_filters` and one per
exclusion in `downtime_filter_exclusions`, in one transaction. Called by `Filters/SaveFilter`.

- Parameters: `@filter_name NVARCHAR(100)` (trimmed), `@created_by INT`, `@period_start`,
  `@period_end`, `@exclusions_json` (the same JSON as 016; NULL or '' = period only).
- All inputs are checked before the transaction starts. Exclusions of the same line must not overlap;
  touching ranges are allowed.
- The name is checked inside the transaction `WITH (UPDLOCK, HOLDLOCK)`, so two saves of the same
  name at the same moment cannot both pass; the unique index stays as the last guard.
- Only Supervisors may save. Ignition checks the role; the procedure checks that `@created_by` is an
  active person.
- Returns one row: `filter_id`.
- Errors: 50040 to 50046.

### `sp_get_downtime_log_options` (022)

The items for the downtime log's Reason and Responsible checklists: the reasons and people found on
the stops of a period and lines. Called by `Report/GetDowntimeLogOptions`. Read-only.

- Parameters: `@period_start`, `@period_end`, `@line_ids` (optional JSON array; empty = all lines).
- Finds the stops with the same rules as 017. The rules are copied, not shared, so a change must be
  made in both procedures.
- Every issue of those stops counts, open or fixed. An issue with no reason yet adds nothing to the
  reason list (017's reason filter never matches it), but its person is still listed.
- Retired reasons and inactive people are listed when they have issues in the period.
- Returns one result set sorted by list_name, label, id:

| Column | Meaning |
|---|---|
| list_name | 'person' or 'reason' |
| id | person_id or reason_id: the value the checklist sends back to 017 |
| label | 'First Last' for a person, reason_name for a reason |
| issue_count | How many issues of those stops use it |

Errors: 50050 to 50052.

## 6. SQL Agent job (013)

| Setting | Value |
|---|---|
| Job | ShopfloorDB - compute downtime events |
| Step | One T-SQL step in ShopfloorDB: `EXEC dbo.sp_compute_downtime_events;` |
| Schedule | ShopfloorDB - every 5 minutes: daily, 00:00:00 to 23:59:59 |
| Retries | None: if a run fails, the next run starts again from the same open periods |
| Runs as | Its owner (the admin login that created it), so `ignition_user` needs no grant for 012 |

Jobs are stored in SQL Server's `msdb` database, so 013 is the only build script that writes outside
ShopfloorDB. A failure stays in `system_error_log` and in the job history.

## 7. Security

- **Login:** `ignition_user` (SQL Server authentication), used by the Ignition database connection.
- **Roles:** `db_datareader` and `db_datawriter` only (least privilege). It can read and write tables
  and read the view, but cannot create or change objects; tables are created by the build scripts
  run with an admin login.
- **Grants (019):** EXECUTE on exactly the objects the screens call:

| Object | Used by |
|---|---|
| sp_reassign_sensor_line (015) | Sensor reassignment screen (planned, Supervisors) |
| sp_get_downtime_summary (016) | Report |
| sp_get_downtime_log (017) | Downtime log |
| fn_epoch_ms_to_utc (020) | Named Queries, on their date parameters |
| sp_save_downtime_filter (021) | EXPORT popup (Supervisors) |
| sp_get_downtime_log_options (022) | Downtime log checklists |

`sp_compute_downtime_events` (012) is not granted: only the job runs it.

**Why EXECUTE is enough (ownership chaining):** the procedures and the tables they use are all
owned by `dbo`. When a procedure touches a table with the same owner, SQL Server checks only the
caller's right to run the procedure, not its rights on the table. So `ignition_user` can save a filter
through 021 without any extra table permission.

Role checks for actions (e.g. only Supervisors may save a filter) are done in Ignition, from the
`people` and `roles` tables.

## 8. Error numbers

Every rejection raises its own error number, so the screens can tell the cases apart. These are
expected answers, not failures, and are not logged in `system_error_log`.

| Number | Raised by | Meaning |
|---|---|---|
| 50001 | Trigger 014 | Overlapping sensor assignment (two sensors on one line, one sensor on two lines, or the same assignment twice) |
| 50010 | 015 | Sensor number outside 1 to 9999999 |
| 50011 | 015 | The line does not exist |
| 50012 | 015 | The sensor is already the current sensor of that line |
| 50013 | 015 | Open downtime on one of the lines |
| 50014 | 015 | Open issue on one of the lines |
| 50020 | 016 | The period start is not before its end, or is missing |
| 50021 | 016 | The exclusion list is not valid JSON |
| 50022 | 016 | An exclusion has a missing or bad value, ends before it starts, or names a line that does not exist |
| 50030 | 017 | The period start is not before its end, or is missing |
| 50031 | 017 | A line in the line list does not exist |
| 50032 | 017 | A reason in the reason list does not exist |
| 50033 | 017 | A person in the person list does not exist |
| 50034 | 017 | A list is not a JSON array of whole numbers |
| 50040 | 021 | The filter name is empty |
| 50041 | 021 | The period is missing, not in order, or starts before 2024-01-01 |
| 50042 | 021 | `@created_by` is not an active person |
| 50043 | 021 | The exclusion list is not valid JSON |
| 50044 | 021 | An exclusion has a missing or bad value, ends before it starts, starts before 2024-01-01, or names a line that does not exist |
| 50045 | 021 | Two exclusions of the same line overlap |
| 50046 | 021 | An active filter already has this name |
| 50050 | 022 | The period start is not before its end, or is missing |
| 50051 | 022 | A line in the line list does not exist |
| 50052 | 022 | The line list is not a JSON array of whole numbers |

One exception: 50001 should never reach `sp_reassign_sensor_line` (015), because its checks prevent
an overlap; if it ever does, 015 treats it as a failure and logs it.

The job script (013) also uses 50001 to 50005, but only while it creates the job, to report which
setup step failed. They never occur while the system runs.

## 9. Tests and maintenance

**Tests (`SQL\tests\`).** One test script per procedure, trigger, view and function, named
`test_<script>.sql`. Each runs inside a transaction that ends with ROLLBACK (or one transaction per
case, where a rejection would end the caller's transaction), so it leaves no rows behind. Test data
uses line and sensor numbers that real data never uses (e.g. line 32000, sensors 9999xxx). Each case
prints PASS or FAIL, except in the first test (012), where each result grid is compared with the
"Expected" comment above it.

| Test | Object |
|---|---|
| test_012_sp_compute_downtime_events.sql | Messages to periods |
| test_014_trg_sensor_line_mapping_no_overlap.sql | No-overlap trigger |
| test_015_sp_reassign_sensor_line.sql | Sensor reassignment |
| test_016_sp_get_downtime_summary.sql | Report summary |
| test_017_sp_get_downtime_log.sql | Downtime log |
| test_018_v_unmapped_sensor_messages.sql | Unmapped sensors view |
| test_020_fn_epoch_ms_to_utc.sql | Epoch ms function |
| test_021_sp_save_downtime_filter.sql | Save filter |
| test_022_sp_get_downtime_log_options.sql | Log checklists |

Disable the SQL Agent job before running tests 012 and 014 to 018, and enable it again afterwards:
these tests write to `sensor_line_mapping` or `downtime_events` inside their open transaction, so a
job run during the test can deadlock with it.

Two read-only data checks are also in `SQL\tests\`: `check_simulator_data.sql` (10 checks on the
simulated data, each with its expected result) and `check_reset_simulator_data.sql` (confirms a reset
emptied the simulated tables).

**Maintenance (`SQL\maintenance\`).**

| Script | Purpose |
|---|---|
| reset_simulator_data.sql | Empties `downtime_issues`, `downtime_events` and `sensor_messages` and resets their IDENTITY counters, in one transaction. `@commit = 0` previews and rolls back; `@commit = 1` commits. Stops without changes while the SQL Agent job is enabled |
| measure_simulator_data.sql | Read-only: table sizes, actual values against the design estimates, job run times, and the speed of the simulator's main queries |
| fingerprint_simulator_data.sql | Read-only: row counts and checksums of the data before a fixed cutoff, used to prove two regenerations produced identical data |

The full regeneration procedure is in [data_generation_procedure.md](data_generation_procedure.md).
