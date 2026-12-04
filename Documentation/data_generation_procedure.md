# Data Generation Procedure

How to rebuild the Downtime Tracker's simulated data from scratch, and how to check that the result is correct.

Written for anyone evaluating the project: follow the steps in order and compare what you see with the "Expected" column. Each step also says why it is done that way.

Last tested: 2026-11-05 (manual install) and 2026-12-04 (Docker shortcut, see "If you run the system with Docker").

---

## 1. What this procedure produces

The Downtime Tracker records when production lines stop, why, and who fixed them. Because there is no real plant behind this project, a **simulator** creates the data instead:

| Table | Written by | Content |
|---|---|---|
| `sensor_messages` | Simulator (Ignition Gateway timer script) | Messages from line sensors: running or stopped, plus a heartbeat every 2 hours |
| `downtime_events` | `sp_compute_downtime_events` (SQL Agent job, every 5 minutes) | Running and down periods per line, built from the sensor messages |
| `downtime_issues` | Simulator, acting as technicians | 1 to 3 issues per stop: who responded, when, the reason, when it was fixed |

The procedure empties these three tables and rebuilds them: about 2 years and 10 months of history (from 2024-01-01 up to the current time), then live data from that point on.

The data is **reproducible**: every random choice is seeded with fixed values, so the same rules always produce the same sensor messages and the same periods. Rebuilding twice gives identical messages and periods. The issues follow the same rules every time, but are only identical between regenerations made up to the same moment (see "Issues depend on when the data was generated" at the end of this document).

## 2. When to run it

- After a change to the simulator's rules, so the whole history follows the new rules.
- To prepare a clean data set (for example, a database snapshot).
- To evaluate the project: watching the history being built and checked is the quickest way to see the whole pipeline work.

## 3. Before you start

The system can run in two ways, described in the README: **Docker** or a **manual install**. With Docker, read "If you run the system with Docker" at the end of this section first: it replaces most of this procedure.

For a manual install, you need:

- **SQL Server** with the `ShopfloorDB` database, all tables and the procedure installed, and the **SQL Server Agent** running with the job `ShopfloorDB - compute downtime events`.
- **SQL Server Management Studio (SSMS)**, logged in with an administrator login (the reset deletes rows and reads the job list in `msdb`).
- The **Ignition Gateway** running, with the project `ShopfloorTools` (it contains the simulator and the Gateway timer script `simulator_tick`).
- The **Ignition Designer**, connected to that Gateway, to enable and disable the timer.
- Access to the **Gateway web page** (usually `http://localhost:8088`) to read the logs.

The scripts used are in the repository:

| Script | Purpose |
|---|---|
| `SQL\maintenance\reset_simulator_data.sql` | Empties the three simulated tables (preview or commit) |
| `SQL\tests\check_reset_simulator_data.sql` | Read-only: confirms the reset worked |
| `SQL\tests\check_simulator_data.sql` | Read-only: 10 checks that the rebuilt data follows the design rules |

**Time needed:** about 15 to 20 minutes, most of it waiting for the job and the simulator to catch up.

**Time zones:** the database stores every date in UTC. The Gateway log, the SSMS job history and the Designer show local time. Both appear below; this is expected.

### If you run the system with Docker

With the Docker setup, you don't need the seven steps below. Removing the containers' data and starting again rebuilds everything from zero, the database included. Run these in the repository folder:

```bash
docker compose down -v
docker compose up -d
```

- `docker compose down -v` deletes the containers and both data volumes: `ShopfloorDB` with all its data, and the Gateway's data. Nothing outside Docker is touched.
- `docker compose up -d` builds `ShopfloorDB` again, starts the Gateway with both projects, and the simulator builds the history. The SQL Agent job is enabled from the start, so there is no manual step: steps 1 to 4 and step 6 are not needed.

Then use **step 5** (watch the history being built) and **step 7** (run the checks), with these differences:

| | Manual install | Docker |
|---|---|---|
| Gateway web page | `http://localhost:8088` | `http://localhost:9088` (login `admin`, password from `.env`) |
| SSMS server | your local SQL Server | `localhost,1434`, login `sa`, password `MSSQL_SA_PASSWORD` from `.env` |
| Time shown | Gateway log and job history in local time | Gateway log in your browser's local time; job history in UTC (the containers' clock) |

**Results of the Docker test on 2026-12-04**, from a fresh clone of the repository:
- The 11 history windows had the same counts as listed in step 5, so the generation repeats exactly in Docker too. They took about 12 seconds from the first line to the last.
- All 10 checks of step 7 passed: 129,753 messages / 33,152 periods / 15,982 issues; check 8 was 95.16 / 4.38 / 0.47 %.

The seven manual steps have not been tested on Docker. Step 1 would need a Designer connected to the container's Gateway.

---

## 4. The procedure

The procedure has two phases:

- **Phase 1, history:** the simulator writes all past sensor messages in one go.
- **Phase 2, real time:** the job turns the messages into periods, and from then on everything runs live, every minute and every 5 minutes.

The job is enabled only **after** the history is complete. This keeps the two phases apart: the job's first run processes the finished history in one pass, instead of running while the history is still being written.

### Step 1 — Stop both writers

| Where | Action |
|---|---|
| Designer | Project `ShopfloorTools` → Gateway Events → Timer: disable `simulator_tick`, then **File → Save** |
| SSMS | Object Explorer → SQL Server Agent → Jobs → right-click `ShopfloorDB - compute downtime events` → **Disable** |

**Expected:** the timer shows as disabled after saving; the job's icon shows it as disabled.

**Why:** nothing may write to the tables while they are emptied. The reset script checks the job itself and refuses to run while it is enabled. It cannot check the timer, which runs in Ignition, so the timer is your responsibility.

### Step 2 — Preview the reset

In SSMS, open `reset_simulator_data.sql` and run it as it is (`@commit = 0`).

**Expected:**
- A **Before** row with the current row counts.
- An **After (inside the transaction)** row with `0 / 0 / 0`.
- In the Messages tab: `Preview only: rolled back, nothing was changed.`

**Why:** the deletion cannot be undone. The preview runs it inside a transaction and rolls it back, so you can see what would happen first.

If you see `The SQL Agent job is still enabled - disable it first. Nothing was changed.`, go back to step 1.

### Step 3 — Commit the reset

Change `DECLARE @commit BIT = 0;` (near the top of the script) to `DECLARE @commit BIT = 1;` and run the script again. Then set it back to `0` and save, so the next run is a safe preview by default.

**Expected:** in the Messages tab, `Committed: the simulated tables are empty. Enable the timer, wait for 'History complete', then enable the job.`

**What it does:** deletes all rows from `downtime_issues`, `downtime_events` and `sensor_messages` (children first, because issues point to events), and resets their ID counters, so new rows start again at ID 1, as in a new database.

**What it does not touch:** lines, roles, people, downtime reasons, sensor-to-line mappings, filters and the error log.

### Step 4 — Check the reset

Run `check_reset_simulator_data.sql`. It only reads.

**Expected** (one row):

| Columns | Expected |
|---|---|
| `sensor_messages_rows`, `downtime_events_rows`, `downtime_issues_rows` | 0, 0, 0 |
| `sensor_messages_ident`, `downtime_events_ident`, `downtime_issues_ident` | 0, 0, 0 (the next ID is 1) |
| `job_enabled` | 0 (`NULL` means the job name was not found) |
| `lines_rows` | 10 |
| `mapping_rows`, `people_rows`, `reasons_rows` | still have rows (11, 15 and 13 when last tested) |

**Why:** confirms the three tables are empty, the kept tables are untouched, and the job is still off, before anything starts writing again.

### Step 5 — Phase 1: build the history

In the Designer, enable **only** the timer `simulator_tick`, then **File → Save**. Note the time.

Watch the Gateway log: Gateway web page → **Diagnostics → Logs**, filter `simulator`.

**Expected,** within about a minute:
- About 11 lines `History: <number> messages up to <date>`, each about 10,800 to 11,000 messages and about 3 months of history, from 2024 to today.
- Then `History complete up to <current UTC time>`.
- About 70 seconds from the first line to the last; no ERROR or WARN lines from `simulator`.

When last tested, the 11 windows had exactly these counts, in order: 11,016 / 10,897 / 10,870 / 10,768 / 10,817 / 10,861 / 10,936 / 10,866 / 10,853 / 10,977 / 11,030. The same counts on your run show the generation is reproducible. The last window is shorter or longer depending on the current date.

**Why:** the simulator writes the history in windows of about 3 months, each in its own transaction, so a failure loses only one window, and the next tick redoes it with the same results.

> **Do not save the Ignition project or restart the Gateway during this step.** It does not corrupt the data: a cut window is rolled back and rebuilt with the same results. But after a Gateway restart, the history can slow down a lot (in a test on 2026-11-05, windows hung for several minutes each and the history did not finish). If it happens, restart the computer and start again from step 1.

### Step 6 — Phase 2: enable the job

Only after `History complete` has appeared: in SSMS, right-click the job → **Enable**. Note the time.

The job runs at fixed 5-minute marks (for example 17:50, 17:55, 18:00).

**Expected,** in the job's **View History** (click a run and read **Duration** under "Selected row details"):

| Run | Expected duration | What it does |
|---|---|---|
| First run | a few seconds (4 s when last tested) | Builds all periods from the whole history (about 32,000 when last tested) |
| Following runs | 0 to 1 s | Processes only the new messages |

Every run should show a green check (succeeded) and start on its 5-minute mark. A run that starts late means the one before it ran too long.

**Why:** the procedure is the only writer to `downtime_events`, by design. In a real plant it would run the same way, on real sensor messages.

While the job runs, the simulator's technicians log the issues for every stop. This happens on the timer, with no extra action.

### Step 7 — Check the rebuilt data

Wait until the job's **View History** shows its first successful run, then about 5 more minutes (one more job run). Run `check_simulator_data.sql`. It only reads and returns 10 result grids.

If check 6 ("stops without an issue") shows rows, the simulator is still logging the issues for the history: wait 5 minutes and run it again. The script only reads, so running it early does no harm.

**Why wait at all:** the issues can only be logged after the job's first run has built the periods, and the job runs on fixed 5-minute marks, so the first run can be up to 5 minutes after you enable it.

**Expected** (values from the last test, on 2026-11-05; counts grow with the current date):

| # | Check | Expected | Last test |
|---|---|---|---|
| 1 | Totals | First message 2024-01-01 00:00; last message within 2 hours of `now_utc` | 126,204 messages / 32,271 periods / 15,622 issues |
| 2 | Sunday messages | 0 (the plant is closed on Sundays) | 0 |
| 3 | Periods that do not join up | No rows (no gaps or overlaps between periods) | No rows |
| 4 | Same state twice in a row | No rows | No rows |
| 5 | Lines | 10 rows; `open_periods` = 1 on each; first period 2024-01-01 (Line 10: 2024-01-02) | As expected |
| 6 | Stops without an issue | No rows | No rows |
| 7 | Responsible people | Only active Technicians, with similar issue counts | 2 Technicians: 7,760 and 7,862 |
| 8 | Issues per stop | 1 issue about 95 %, 2 about 4.5 %, 3 about 0.5 %; never more than 3 | 94.77 / 4.70 / 0.52 % |
| 9 | Closed issues | 0 and 0 | 0 and 0 |
| 10 | Unmapped sensors | `messages` = `days_without_sunday`; the other counts 0 | 436 = 436 and 110 = 110 |

Each grid also has an "Expected" comment above its query in the script.

**Check 8 is a statistical check:** small differences from 95 / 4.5 / 0.5 are normal chance. With about 15,000 stops, the 1-issue and 2-issue shares can differ by up to about 0.4 points, and the 3-issue share by up to about 0.1 points; a larger difference points to a problem in the random generation.

Check 6 can show a few rows on a Sunday: stops that started late on Saturday are logged on Monday, as in the plant.

If every check matches, the data set is complete and correct. From here on it keeps growing in real time.

---

## 5. If something goes wrong

| Symptom | Cause | What to do |
|---|---|---|
| Reset prints "The SQL Agent job is still enabled" | Step 1 not done for the job | Disable the job, run the reset again |
| No "History" lines in the Gateway log after a minute | Timer not enabled, or the project not saved | Check the timer in the Designer and save |
| `simulator` ERROR in the Gateway log | A window or batch failed and was rolled back | Read the message and stack trace. The next tick (1 minute later) retries with the same results, so no data is lost or duplicated |
| History windows hang for minutes after a Gateway restart or project save during step 5, with `simulator` ERRORs every few minutes | SQL Server's automatic statistics refresh gets stuck (known environment issue, not fixed) | Disable the timer, restart the computer, and start again from step 1 |
| Job runs take tens of seconds instead of 0 to 1 s | Slow procedure or blocking | Check the procedure was installed from the current `SQL\build\012_sp_compute_downtime_events.sql` (it builds a fresh query plan on every run) |
| A check in step 7 fails | — | Run the script again after a few minutes. Data written moments ago may not have been processed yet. If it still fails, note the check number and its result |

## 6. Design choices and known limitations

- **Two writers, two phases.** The simulator writes messages and issues; the procedure writes periods. Keeping the job off until the history is complete avoids running both on half-written data. This step stays manual on purpose: it is part of producing a data set, not of running the system.
- **Safe to interrupt.** Every history window and issue batch is one transaction. A failure rolls it back, and the next tick redoes it with the same seeded results, so a restart never changes or duplicates data.
- **Reproducible.** Every random choice uses a generator seeded from fixed values (line, sensor, time, or event), scrambled with MD5 so nearby seeds give unrelated results. The same rules always produce the same messages and periods; issues have one exception, described below.
- **Checked, not trusted.** The two check scripts are read-only and can be run at any time. They test the design rules directly: no Sunday data, periods that join up, every stop has an issue, and the expected issue distribution.

### Gateway restart during the history

**What happens:** if the Ignition Gateway is restarted (or the project saved) while step 5 is building the history, the remaining history windows can hang for several minutes each. The Gateway then closes the transaction after 2 minutes, the simulator logs an ERROR and rolls back, and the next tick retries.

**Impact:** speed only. In the test, every window rebuilt after the restart had exactly the same message count as an uninterrupted run, and no duplicates were found. But the history did not finish until the computer was restarted.

**What was found:** the hanging query (`LINE_STATES_QUERY` in `simulator.sensors`) was waiting for SQL Server's automatic statistics update (`WAIT_ON_SYNC_STATISTICS_REFRESH`, over 4 minutes), with no lock blocking it. SQL Server also showed tasks waiting for a free worker thread (`THREADPOOL`), and had run out of memory once earlier that day (Error 701). This points to the database server being short of resources on the test computer, not to an error in the simulator's logic.

**Workaround:** do not restart the Gateway or save the project during step 5. If it happens, restart the computer and start again from step 1.

**Next steps:**
- Check the server's limits and usage: SQL Server edition, "max server memory" setting, worker threads, open connections.
- Consider turning on asynchronous statistics updates for the database (`AUTO_UPDATE_STATISTICS_ASYNC`), so queries no longer wait for the statistics refresh.

### Issues depend on when the data was generated

**What happens:** two regenerations made at different times give identical messages and periods, but different issues for most stops.

**Why:** each stop's issues are drawn from a random generator seeded with the stop's `event_id`. The job's first run numbers all periods line by line, up to the current time. A regeneration made later includes a few more periods on Line 1, so every period on Lines 2 to 10 gets a different `event_id`, and therefore different issues.

**Impact:** the issues always follow the design rules (counts, times, reasons, people), and all checks pass. They are only identical between regenerations made up to the same moment.

**Next step:** seed each stop's issues with its line and start time instead of its `event_id` (in `simulator.operators`: add `line_id` to `STOPS_QUERY` and use `make_rng("issues", line_id, start)` in `build_plan`). Line and start identify a stop uniquely and never change, so issues would become fully reproducible. This needs one more regeneration.
