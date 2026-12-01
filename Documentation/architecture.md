# Architecture

## 1. Overview

This project tracks production downtime for **Acme Polymers**, a simulated polymer plant with
10 production lines and one running/down sensor per line. It is built on **Ignition 8.3**
(Perspective) and **Microsoft SQL Server**.

The system answers three questions for any period:

- How long did each line, and the plant as a whole, run and stop?
- What stopped each line, and who fixed it?
- Which stops are still open, or have no issue logged?

There is no physical plant: an Ignition Gateway script simulates the sensors and the operators.
Everything downstream of the simulator (database pipeline, report, login) is built the same way it
would be built for a real plant.

## 2. Why "digital twin prototype"

Digital twins are usually described in three levels, by how data flows between the physical
object and its digital copy:

| Level | Data flow |
|---|---|
| Digital model | None: the copy is built by hand and never updated automatically |
| Digital shadow | One way: the physical object updates the copy automatically |
| Digital twin | Both ways: the copy also sends decisions or commands back to the object |

This project is a **digital shadow of a simulated plant**: sensor data flows automatically from the
"plant" into the database and up to the screens, and nothing is sent back. Because the physical side
is itself simulated, the project is a **digital twin prototype**: the data pipeline, the storage
and the reporting can be developed and tested before connecting to real equipment.

## 3. Data flow

### Main flow

```mermaid
flowchart LR
    subgraph IGN["Ignition Gateway"]
        SIM["Simulator<br/>timer, every 60 s"]
        OPS["Simulated operators<br/>(part of the simulator)"]
        NQ["Named Queries"]
        UI["Perspective<br/>Report view"]
    end

    subgraph DB["SQL Server: ShopfloorDB"]
        MSG[("sensor_messages")]
        JOB["SQL Agent job, every 5 min<br/>sp_compute_downtime_events"]
        EVT[("downtime_events")]
        ISS[("downtime_issues")]
        MAP[("sensor_line_mapping<br/>+ lines")]
        PPL[("people")]
        RSN[("downtime_reasons")]
        FLT[("downtime_filters<br/>+ downtime_filter_exclusions")]
        PROC["Report procedures<br/>sp_get_downtime_summary<br/>sp_get_downtime_log<br/>sp_get_downtime_log_options<br/>sp_save_downtime_filter"]
        ERR[("system_error_log")]
    end

    SIM -->|INSERT on state change<br/>or 2-hour heartbeat| MSG
    MSG --> JOB
    MAP --> JOB
    JOB -->|running and down periods| EVT
    JOB -.->|on failure| ERR
    EVT --> OPS
    PPL --> OPS
    RSN --> OPS
    OPS -->|log, respond, fix| ISS
    EVT --> PROC
    ISS --> PROC
    PROC -->|save filter| FLT
    FLT -->|list, load filter| NQ
    MAP -->|line list| NQ
    PPL -->|person by login| NQ
    PROC --> NQ
    NQ --> UI
```

### Login

```mermaid
flowchart LR
    PR[("people + roles<br/>ShopfloorDB")] --> US["Database User Source<br/>ShopfloorUsers"]
    US --> IDP["Identity Provider<br/>ShopfloorLogin"]
    IDP --> SES["Perspective session<br/>ShopfloorTools"]
```

## 4. The simulator

The simulator is a set of five Project Library modules (`Jython - Script\simulator\`), started by one
Gateway timer script (`simulator.run.tick()`, every 60 seconds, Fixed Delay, Dedicated thread).

| Module | Role |
|---|---|
| `settings` | Every number in one place: start date, profiles, chances, heartbeat, batch sizes, reasons |
| `calendar` | Date rules: week start, Saturday shutdown, Monday restart, moving times off Sundays |
| `sensors` | Reads each line's last state and generates the next sensor messages |
| `operators` | Logs, responds to and fixes issues on each stop |
| `run` | The tick: one transaction per step, error handling and logging |

How it behaves:

- **History, then live.** On an empty database it generates the history from 2024-01-01 to now in
  90-day transactions (about 70 seconds on the development laptop), then continues in real time.
  The same code handles both: a simulated clock moves forward from the last message.
- **Repeatable.** Random numbers are seeded from stable values (sensor, line, time), so a restart
  produces the same messages instead of new ones. Issues are seeded with the stop's id: a restart
  repeats them too, but a regeneration made at a different time gives different ones (see section 8).
- **Realistic lines.** Each line draws a weekly profile (Stable, Typical or Troubled) that sets how
  long it runs and how long its stops last. Stops last from 15 minutes to 12 hours, never days; the weekly shutdown below is the only longer stop.
- **Weekly shutdown.** Lines stop at Saturday 23:59:59 and restart on Monday 00:00. Nothing is sent
  on Sundays.
- **Heartbeat.** A sensor sends a message when its state changes, or every 2 hours if it does not.
- **Operators.** Every real stop gets one to three issues, logged by a Technician with realistic
  logged, response and fix times, and a reason that fits the stop's length.

The step-by-step procedure to generate the data is in
[data_generation_procedure.md](data_generation_procedure.md).

## 5. The database pipeline

All objects are built by the numbered scripts in `SQL\build\` (001 to 022), run in order.

- **Messages to periods.** The SQL Agent job runs `sp_compute_downtime_events` every 5 minutes. It
  reads only the messages newer than each line's open period, ignores heartbeats that repeat the
  same state, and turns each real state change into a period in `downtime_events` (running or
  down, with start, end and duration). The open period of each line marks where processing stopped,
  so no bookmark table is needed.
- **Sensors mapped by date.** `sensor_line_mapping` says which sensor belonged to which line and
  when, so a replaced sensor keeps its history. A trigger rejects overlapping assignments.
- **Issues.** `downtime_issues` holds who worked on each stop, when the response started, the
  reason, and when it was fixed. One stop can have several issues.
- **Report procedures.** The report, the downtime log and saving a filter each go through one
  tested stored procedure (`sp_get_downtime_summary`, `sp_get_downtime_log`,
  `sp_get_downtime_log_options`, `sp_save_downtime_filter`). Simple lookups (the line list, the
  saved filters and the logged-in person) are plain SELECT statements in their Named Queries.
- **Error log.** If a procedure fails unexpectedly, it rolls back, writes a row to `system_error_log`
  and raises the error again, so the SQL Agent job is still marked as failed. Expected rejections
  (bad input, error numbers 50000 and up) go back to the caller without a log row. A trigger cannot
  log its own errors, because its log row would be rolled back with the statement, so the procedure
  that called it logs them.
- **Tests.** Every procedure, trigger, view and function has a test script in `SQL\tests\`. Each runs
  inside one transaction that ends with ROLLBACK, so it leaves no rows behind.

## 6. The Perspective application

- **Two projects.** `ParentModel` holds what other projects can reuse (the `auth` login helpers and
  the `People/GetPersonByLogin` Named Query). `ShopfloorTools` inherits from it and holds the screens.
- **Report view** (`/report`), built mobile-first:
  - Period: Last 24 Hours / 7 Days / 30 Days buttons, or any start and end.
  - Exclusion tool: remove planned stops from the report, per line and time range.
  - Saved filters: EXPORT saves the period and exclusions (Supervisors only), IMPORT loads them.
  - Plant summary and one card per line: uptime percentage, running and down hours.
  - Downtime log: one row per stop with its issues, filtered by line, reason and responsible person.
- **Project Library script `report`** (`Jython - Script\report.py`) holds the logic behind the view.
  The Designer side (bindings, event scripts, layout) is described in
  [report_view_reference.md](report_view_reference.md).
- **Named Queries** (`Ignition - Config\named_queries.sql`): `Report/GetDowntimeSummary`,
  `Report/GetDowntimeLog`, `Report/GetDowntimeLogOptions`, `Lines/ListLines`, `Filters/SaveFilter`,
  `Filters/ListFilters`, `Filters/GetFilter`, `People/GetPersonByLogin`.
- **Login and roles.** Users and roles are read straight from `people` and `roles`, so there is one
  list of people for both the data and the login. Roles: Operator, Technician, Supervisor.

## 7. Key design decisions

| Decision | Reason |
|---|---|
| All times stored in UTC (`DATETIME2(3)`) | One reference time, no daylight-saving gaps or repeats in the data |
| Screens and SQL exchange dates as epoch milliseconds | A number has no time zone, so nothing can shift it on the way; each device shows its own local time. One exception: dates inside the exclusion JSON are UTC text (`YYYY-MM-DD HH:MM:SS.fff`), so saved filters stay readable; a single helper (`report._utc_text`) builds that text, always in UTC |
| `downtime_events` is a stored table, not a view | Keeps the report fast and gives each stop a fixed id for its issues |
| Lists sent to procedures as JSON text | Ignition cannot pass a table-valued parameter |
| One sensor per line | Keeps the line state simple; several sensors per line would need rules to combine them |
| The weekly shutdown counts as downtime | The database stores nothing about planned stops; they are removed only with the exclusion tool. Measured uptime is about 91% without the shutdowns and about 79% with them |
| Users read from the project database | One source of truth for people; users and roles travel with the database |
| Reference copies of Gateway settings and scripts in the repository | Those settings live inside the Gateway; the copies make them reviewable and rebuildable |

## 8. Known limitations

- **Development environment.** The project was built and tested on a single laptop (see
  section 10). Timings in the documentation were measured there and are not production figures.
- **Passwords in plain text.** `people.password` is stored as plain text so the demo logins work out
  of the box. A production system would store salted hashes.
- **Simulated sensors never fail.** A sensor that stopped sending would leave its line in its last
  state; silent sensors are not detected.
- **No data retention policy.** All sensor messages are kept. Volume is small (measured in
  November 2026, covering 2024-01-01 onward: about 126,000 sensor messages taking 8 MB, and about
  12 MB for messages, periods and issues together), and archiving remains possible later.
- **Regenerated issues can differ.** Issue data is seeded with the stop's id, so two regenerations
  made at different times produce valid but different issues.
- **History build and Gateway restarts.** Restarting the Gateway while the history is being built
  can make the build stall; the remedy is described in
  [data_generation_procedure.md](data_generation_procedure.md).
- **Sensor reassignment lag and audit.** `sp_reassign_sensor_line` checks for open stops in
  `downtime_events`, which the job updates every 5 minutes, so a line that stopped in the last few
  minutes may not show as down yet. Nothing records who made a reassignment.
- **Late messages ignored.** A message dated before its line's open period is ignored. This is not
  expected here, because the simulator inserts messages in time order.
- **Designer settings kept in step by hand.** Bindings and event scripts live in the Designer;
  [report_view_reference.md](report_view_reference.md) must be updated whenever they change.

## 9. Planned enhancements

- **Issue entry form** for operators and technicians to log, update and close issues from the screen.
- **Sensor reassignment screen** for Supervisors, using the existing `sp_reassign_sensor_line`
  procedure.
- **Alarms** for stops with no logged issue and for issues open longer than an agreed limit.
- **Responsive layouts** for tablets and desktop monitors, beyond the current phone-first layout.
- **Docker Compose package** (Ignition and SQL Server) for a one-command evaluation environment.
- **Automated build check** that creates the whole system on an empty database.
- **Secure password storage** (salted hashes).

## 10. Development environment

| Item | Value |
|---|---|
| Machine | Laptop, single machine running Ignition and SQL Server together |
| Processor | Intel Core i7-12700H (12th Gen, 2.30 GHz) |
| Memory | 16 GB RAM |
| Storage | 1 TB NVMe SSD (SK hynix PC801) |
| Operating system | Windows 11 Home, 64-bit (build 26200) |
| Ignition | 8.3.10 (build b2026100610), Maker Edition; Perspective module 3.3.10 |
| Java | Azul Systems 17.0.20.1 (bundled with Ignition) |
| SQL Server | SQL Server 2025 (RTM) 17.0.1000.7, Enterprise Developer Edition, 64-bit (default instance) |
| Management tool | SQL Server Management Studio 22 |

## 11. Where to find each part

| Folder | Contents |
|---|---|
| `SQL\build\` | Numbered scripts that build the database: tables, procedures, job, trigger, view, function, grants |
| `SQL\tests\` | One test per procedure, trigger, view and function, plus data checks |
| `SQL\maintenance\` | Reset, measurement and fingerprint scripts for the simulated data |
| `Jython - Script\simulator\` | The five simulator modules |
| `Jython - Script\` | `report.py`, `auth.py`, `populate.py` (fixed lists and demo users) |
| `Ignition - Config\` | Named Queries, User Source queries and the Perspective stylesheet |
| `Ignition - Project\` | Project exports to import in the Gateway: `ParentModel.zip` (first), then `ShopfloorTools.zip` |
| `Documentation\` | This file, the database reference, the data generation procedure, the Report view reference and the README pictures (`images\`) |
