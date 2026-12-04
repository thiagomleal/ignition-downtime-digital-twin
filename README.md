# Ignition Downtime Digital Twin

A small digital twin prototype for production downtime tracking at Acme Polymers, a fictional
plastics plant. A simulator plays the plant (virtual line sensors and operators logging issues),
and a monitoring system built with Ignition 8.3 Perspective, Jython and Microsoft SQL Server
turns the sensor messages into downtime events, an uptime report and a downtime log.

![Report overview](Documentation/images/01-report-overview.png)

## What it does

- **Simulates a plant.** 10 production lines, one running/down sensor each, with weekly profiles,
  a weekend shutdown and technicians who log, respond to and fix every stop. Almost three years of
  history are generated in about 70 seconds, then data keeps coming in real time.
- **Turns sensor messages into downtime.** A SQL Agent job runs every 5 minutes and converts state
  changes into running and down periods.
- **Reports uptime** for any period, for the plant and per line, with an exclusion tool to remove
  planned stops.
- **Saves and loads filters** (period plus exclusions). Saving is for Supervisors only.
- **Logs every stop** with its issues, reasons and responsible people, filtered by line, reason and
  person.
- **Role-based login** (Operator, Technician, Supervisor) read straight from the project database.

## Screenshots

| | |
|---|---|
| ![Line cards](Documentation/images/02-line-cards.png) <br/> Uptime, running and down time per line | ![Exclusion tool](Documentation/images/03-exclusion-tool.png) <br/> Exclusion tool: remove planned stops from the report |
| ![Export filter](Documentation/images/04-export-filter.png) <br/> Saving a filter (Supervisor) | ![Import filter](Documentation/images/05-import-filter.png) <br/> Loading a saved filter |
| ![Downtime log](Documentation/images/06-downtime-log.png) <br/> Downtime log: one row per stop | ![Log filters](Documentation/images/07-log-filters.png) <br/> Log filters with issue counts for the period |

## How it works

```mermaid
flowchart LR
    SIM["Simulator<br/>Ignition timer, every 60 s"] -->|state change<br/>or 2-hour heartbeat| MSG[("sensor_messages")]
    MSG --> JOB["SQL Agent job, every 5 min<br/>sp_compute_downtime_events"]
    JOB --> EVT[("downtime_events")]
    EVT --> OPS["Simulated technicians"]
    OPS --> ISS[("downtime_issues")]
    EVT --> PROC["Report procedures"]
    ISS --> PROC
    PROC --> UI["Perspective<br/>Report view"]
```

The full diagrams, the simulator rules and the design decisions are in
[architecture.md](Documentation/architecture.md).

## Tech stack

| Part | Technology |
|---|---|
| SCADA platform | Ignition 8.3 (Perspective module), developed on 8.3.10 Maker Edition |
| Scripting | Jython 2.7 (Ignition Project Library) |
| Database | Microsoft SQL Server, developed on SQL Server 2025 Developer Edition |
| Scheduling | SQL Server Agent |
| Diagrams | Mermaid |

## Repository structure

| Folder | Contents |
|---|---|
| `SQL/build/` | Numbered scripts that build the database (001 to 022) |
| `SQL/tests/` | One test per procedure, trigger, view and function, plus data checks |
| `SQL/maintenance/` | Reset, measurement and fingerprint scripts for the simulated data |
| `Ignition - Project/` | Project exports: `ParentModel` and `ShopfloorTools` |
| `Ignition - Config/` | Reference copies: Named Queries, User Source queries, stylesheet |
| `Jython - Script/` | Reference copies: simulator modules, `report`, `auth`, `populate` |
| `Documentation/` | Architecture, database, data generation and Report view reference |

## Documentation

- [architecture.md](Documentation/architecture.md): overview, data flow, simulator, pipeline,
  design decisions, known limitations.
- [database.md](Documentation/database.md): tables, ER diagram, procedures, security, error numbers.
- [data_generation_procedure.md](Documentation/data_generation_procedure.md): how to rebuild and
  check the simulated data.
- [report_view_reference.md](Documentation/report_view_reference.md): the Designer side of the
  Report view (bindings, event scripts, layout).

## How to run

A Docker Compose setup is coming soon. Until then, the system can be installed by hand on one
Windows machine in about 30 minutes.

### Prerequisites

- **Microsoft SQL Server** (the free Developer Edition works) with **SQL Server Agent**, Mixed Mode
  authentication and TCP/IP enabled (SQL Server Configuration Manager). Developed on SQL Server 2025.
- **SQL Server Management Studio (SSMS)**.
- **Ignition 8.3** (the free trial or Maker Edition works) with the Perspective module.

### 1. Database

In SSMS, with an administrator login:

1. Create the database `ShopfloorDB`.
2. Create a SQL Server login `ignition_user` with a password of your choice, mapped to
   `ShopfloorDB` with the roles `db_datareader` and `db_datawriter`.
3. Run the scripts in `SQL/build/` in number order, from `001_lines.sql` to
   `022_sp_get_downtime_log_options.sql`, then run `019_grants_ignition_user.sql` **again** at
   the end. Every script is safe to run again.
   `013` creates the SQL Agent job `ShopfloorDB - compute downtime events`; `019` grants
   `ignition_user` the right to run the report procedures. It can only grant on objects that
   already exist, so the first run skips those created by `020` to `022`.
4. **Disable the job** (Object Explorer → SQL Server Agent → Jobs → right-click → Disable). It is
   enabled again in step 4, once the history exists.

### 2. Ignition Gateway

On the Gateway web page (usually `http://localhost:8088`):

1. **Database connection** named `ShopfloorDB`: Microsoft SQL Server driver, `localhost:1433`,
   database `ShopfloorDB`, user `ignition_user`, extra connection properties
   `encrypt=true;trustServerCertificate=true`.
2. **User Source** named `ShopfloorUsers`: type Database, Manual mode, connection `ShopfloorDB`.
   Paste each query from [user_source_queries.sql](Ignition%20-%20Config/user_source_queries.sql)
   into its field.
3. **Identity Provider** named `ShopfloorLogin`, using the User Source `ShopfloorUsers`.

### 3. Projects

1. Import `Ignition - Project/ParentModel.zip` first, then `ShopfloorTools.zip`
   (`ShopfloorTools` inherits from `ParentModel`).
2. On start-up, `ShopfloorTools` fills the fixed lists (lines, roles, people, reasons, sensor
   mappings) and its timer `simulator_tick` starts building the history from 2024-01-01.
3. Watch the Gateway log (Diagnostics → Logs, filter `simulator`) until it shows
   `History complete up to ...`.

### 4. Start the pipeline

1. Enable the SQL Agent job again. Its first run builds all periods in a few seconds.
2. Open the report at `http://localhost:8088/data/perspective/client/ShopfloorTools/report`.

To check the data, or to rebuild it later, follow
[data_generation_procedure.md](Documentation/data_generation_procedure.md).

### Demo logins

The report can be viewed without logging in. Logging in identifies the person and their role.
All demo accounts use the password `Demo1234` (fake, for demonstration only).

| Role | Login | Can do |
|---|---|---|
| Operator | `ana.moreira` | View the report |
| Technician | `karen.doyle` | View the report |
| Supervisor | `olivia.hayes` | Everything, including saving filters |

## License

[MIT](LICENSE)

## Author

**Thiago Machado Leal** · [LinkedIn](https://www.linkedin.com/in/thiagomleal/)
