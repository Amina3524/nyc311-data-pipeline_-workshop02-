CivicPulse — Workshop 02: Building a Reliable Data Pipeline (NYC 311)

Team 7 · ESI, 2CS SID · SGBD course · Supervised by Prof. Soumia Benkrid
Bedjbedj Soundous · Elheddi Ilhem · Khiter Nour Elimene · Meliani Amina

In Workshop 01 we loaded a 2024 sample of NYC 311 service requests (45,750 requests) into
PostgreSQL once, by hand, and built a Power BI dashboard on it. This repository turns that
single load into a **pipeline**. Batch files are cleaned by KNIME, checked by quality rules,
loaded fully or incrementally by PostgreSQL procedures, and orchestrated by Airflow. The
dashboard reads only the trusted, refreshed data.

```
raw CSV ─► KNIME ─► data/incoming/ ─► Airflow DAG ─► staging ─► quality checks ─► core ─► analytics ─► Power BI
                                          │                         │ refused rows → quality.rejected
                                          └─ file → archive/ or failed/   every step → audit.pipeline_run
```

The architecture diagram is in `docs/architecture.png`, and the full report explains every choice.

---

## Contents

1. [What you need](#1-what-you-need)
2. [Start the platform (about 10 minutes)](#2-start-the-platform-about-10-minutes)
3. [Prepare the batches with KNIME (optional)](#3-prepare-the-batches-with-knime-optional)
4. [Run the pipeline with Airflow](#4-run-the-pipeline-with-airflow)
5. [Check the results in the database](#5-check-the-results-in-the-database)
6. [Open the dashboard](#6-open-the-dashboard)
7. [Other ways to run and test](#7-other-ways-to-run-and-test)
8. [What is in the repository](#8-what-is-in-the-repository)
9. [Database at a glance](#9-database-at-a-glance)
10. [Reset and common problems](#10-reset-and-common-problems)

---

## 1. What you need

| Tool | Needed for | Notes |
|---|---|---|
| **Docker Desktop** | PostgreSQL 16 and Airflow 2.10 | Give Docker **at least 4 GB of memory** (Settings › Resources). With less, the images can fail to unpack. |
| **Git** | Getting the code | |
| A SQL client: **pgAdmin**, or `psql` through Docker | Looking at the data | Every command below also works with `docker compose exec`, so no client is required. |
| **Power BI Desktop** (Windows) | The dashboard only | Optional |
| **KNIME Analytics Platform 5.12 or newer** | Regenerating the batch files (Section 3) | Optional: the three batches it produces are already in `data/batches/`. |

The commands below are for **Windows PowerShell**. On Linux or macOS, use `cp` instead of `copy`.

---

## 2. Start the platform (about 10 minutes)

```powershell
git clone https://github.com/Amina3524/nyc311-data-pipeline_-workshop02-.git
cd nyc311-data-pipeline_-workshop02-
```

**1. Create the secrets file.** Passwords are never stored in Git. The template lists them.

```powershell
copy .env.example .env
notepad .env
```

Replace every `change_me_...` value with a password of your choice, using **letters and digits
only**, because the passwords are put inside a connection URL. `AIRFLOW_SECRET_KEY` can be any
long random text. Keep the ports at 5433 and 8080 unless they are already used on your computer.

**2. Start PostgreSQL and Airflow.**

```powershell
docker compose up -d
docker compose ps
```

Wait until both containers are `running` and `nyc311_postgres` is `healthy`. The first start
downloads the images and can take a few minutes. Airflow needs about one more minute after that.

On the first start, PostgreSQL runs every file of `sql/` in name order. These files create the
schemas, the tables, the 19 quality rules, the loading procedures, the triggers, the analytics
views and the four logins. Nothing needs to be run by hand.

**3. Open the tools.**

| Tool | Address | Login |
|---|---|---|
| Airflow | http://localhost:8080 | user `admin`, password = `AIRFLOW_ADMIN_PASSWORD` |
| PostgreSQL (pgAdmin) | host `localhost`, port `5433`, database `nyc311` | user `postgres`, password = `POSTGRES_ADMIN_PASSWORD` |

---

## 3. Prepare the batches with KNIME (optional)

KNIME is the first stage of the pipeline. It reads the raw 2024 sample, cleans it, and writes the
three batch files that Airflow loads. **These three files are already in `data/batches/`**, so you
can skip this section and go to Section 4. Follow it to see or rerun the preparation stage itself.

**What the workflow does** (`knime/CivicPulse_Data_Preparation.knwf`):

| Step | Nodes | Result |
|---|---|---|
| Read | Local File System Connector, CSV Reader | `data/raw/raw_311_2024_sample.csv`: 45,750 requests, 15 columns, all read as text |
| Profile | Statistics View | missing and distinct values per column, before cleaning |
| Clean | String Manipulation (multi-column and single) | spaces trimmed in every field, agency code in capitals, a `YYYY-MM` creation month |
| Split | Rule-based Row Splitters, Rule Engine | January–October, November, December, and the 10 simulated updates |
| Simulate updates | Rule Engine, Concatenate | 10 requests are *Open* with no closing date in the full batch; their *Closed* version comes back in November (5) and December (5) |
| Write | Column Filters, 3 CSV Writers | the 15 agreed columns, comma-separated, UTF-8, with headers, into `data/incoming/` |

| File written | Rows | Content |
|---|---:|---|
| `FULL_2024_01_10.csv` | 37,649 | January–October, initial load |
| `INC_2024_11.csv` | 3,927 | November: new requests + 5 updates |
| `INC_2024_12.csv` | 4,184 | December: new requests + 5 updates |

The total is 45,760 rows, but only 45,750 distinct requests, because 10 requests appear twice.
The incremental load must update those 10 requests, not add them a second time.

**Run it on your computer.** The workflow stores folder paths, which differ from one computer to another:

1. In KNIME: **File › Import KNIME Workflow…**, then choose `knime/CivicPulse_Data_Preparation.knwf`.
2. Open the **Local File System Connector** node (configure). Set its **working directory** to
   the folder where you cloned this repository, for example `C:\...\nyc311-data-pipeline_-workshop02-`.
   The CSV Reader then finds `data\raw\raw_311_2024_sample.csv` by itself.
3. Open each of the three **CSV Writer** nodes. Set the output file to
   `<repository folder>\data\incoming\` followed by the same file name: `FULL_2024_01_10.csv`,
   `INC_2024_11.csv` or `INC_2024_12.csv`. Keep **Overwrite** and **Write column header** checked.
4. Click **Execute all** (the double green arrow). All nodes turn green, and the three files appear in `data\incoming\`.

**Check the output.** This script recombines the three batches, keeps the latest version of each
request, and compares every field with the raw file:

```powershell
powershell -ExecutionPolicy Bypass -File .\sql_demos\transformation_comparison\04_validate_knime.ps1
```

Expected output:
- Total batch rows: 45760
- Unique requests: 45750
- Repeated keys across batches: 10
- The 12 monthly counts
- Compared records: 45750
- Missing records: 0
- Field differences: 0

The same cleaning was also written in SQL and given to an LLM (Gemini). That comparison is in
`sql_demos/transformation_comparison/`.

Files produced by KNIME are already in `data/incoming/`, so in Section 4 you can skip the
`copy data\batches\...` commands for the three real batches.

---

## 4. Run the pipeline with Airflow

The DAG is called **`nyc311_pipeline`**. One run processes **one** batch file:

```
find_batch → check_file → load_staging → run_quality_checks → choose_load ─┬─ load_full ────────┬─► refresh_analytics → archive_file
                                                                           └─ load_incremental ─┘
any failure ─► move_to_failed (the file goes to data/failed/ and the run stays red)
```

- **The file name decides the load.** A `FULL_` file rebuilds core, and an `INC_` file adds new
  requests and updates the ones that changed.
- **Automatic runs.** The DAG runs every hour. When no batch is given, it takes the next `FULL_`
  or `INC_` file waiting in `data/incoming/`.
- **Manual runs.** A batch can also be given by hand: **▶ Trigger DAG › Trigger DAG w/ config** with `{"batch_id": "<name>"}`.

Run the batches **in this order**. Wait until each run is green before you start the next one.

| Step | Copy the file into `data/incoming/` | Start the run | Expected result |
|---|---|---|---|
| 1 | `copy data\batches\FULL_2024_01_10.csv data\incoming\` | Unpause `nyc311_pipeline` (the first scheduled run picks the file), or trigger with `{"batch_id": "FULL_2024_01_10"}` | green · 37,649 requests loaded |
| 2 | `copy data\batches\INC_2024_11.csv data\incoming\` | trigger with `{"batch_id": "INC_2024_11"}` | green · 3,922 inserted, 5 updated |
| 3 | `copy data\archive\INC_2024_11.csv data\incoming\` (the **same** file again) | trigger with `{"batch_id": "INC_2024_11"}` | green · **0 inserted, 0 updated** (no duplicates) |
| 4 | `copy data\batches\INC_2024_12.csv data\incoming\` | trigger with `{"batch_id": "INC_2024_12"}` | green · 4,179 inserted, 5 updated; core = **45,750** requests |
| 5 | `copy data\test_batches\FAULTY_01.csv data\incoming\` | trigger with `{"batch_id": "FAULTY_01"}` | **red at `run_quality_checks`**: 20 of 40 rows break an ERROR rule (limit 10 %), file moved to `data/failed/`, core unchanged |
| 6 | `copy data\test_batches\INC_BAD_COLUMNS.csv data\incoming\` | trigger with `{"batch_id": "INC_BAD_COLUMNS"}` | **red at `check_file`**: column `agency` is missing; the database is never reached |

To see why a run failed, click the red task in the Graph view and open **Logs**.

Files named `TEST_` and `FAULTY_` are never picked automatically. A `TEST_` file is a full load
and would replace the real data, so give these names by hand.

---

## 5. Check the results in the database

Open a SQL prompt inside the container:

```powershell
docker compose exec postgres psql -U postgres -d nyc311
```

```sql
-- Every step of every run: who, what, when, counts, status
SELECT run_id, batch_id, step, mode, status, rows_read, rows_rejected,
       rows_inserted, rows_updated, run_by
FROM audit.pipeline_run ORDER BY run_id;

-- After steps 1 to 4: 45750 requests and 10 recorded status changes
SELECT count(*) FROM core.service_request;
SELECT count(*) FROM audit.request_history;

-- Refused rows, each with its rule and reason
SELECT batch_id, rule_code, count(*) AS rows_refused, min(reason) AS example_reason
FROM quality.rejected GROUP BY 1, 2 ORDER BY 1, 2;
```

Type `\q` to leave. The checks and the loads are logged by `airflow_loader`. The refresh step is
logged as `postgres`, because `analytics.fn_refresh` runs with its owner's rights (`SECURITY DEFINER`).

---

## 6. Open the dashboard

1. Open `dashboard/Dashboard.pbip` in Power BI Desktop.
2. When asked for credentials (source `localhost:5433`, database `nyc311`), choose **Database**,
   user `powerbi_reader`, password = `BI_DB_PASSWORD`. This login can read the `analytics` schema only.
3. Click **Refresh**. There are five pages: Overview, Geography, Performance, and the two new
   pages **Agency Performance** and **Complaints & Backlog**.

After a new batch is loaded, click **Refresh** again to see the new data. The Geography map is
an Azure Maps visual, so it shows only when you are signed in to Power BI.

---

## 7. Other ways to run and test

| Goal | How |
|---|---|
| Run the pipeline **without Airflow** (pgAdmin, login `postgres`) | Copy the 3 batches into `data/incoming/` and run `scripts/load_real_batches.sql` to fill staging. Then run `sql_demos/run_real_batches.sql`, **one `CALL` line at a time**. |
| Check the installation | `scripts/check_setup.sql`: schemas, tables, routines, logins and settings, with the expected values in comments. |
| Test the quality rules | `scripts/load_test_file.sql`, then `scripts/quality_checks_tests.sql`. Expected results are in `docs/test_expected_results.md`. |
| Test the loading procedures | `sql_demos/tests_m2_loading.sql`: inserts, rerun, update, refused batch and crash, all on `TEST_100`. |
| Transaction demonstrations | `sql_demos/06_transaction_demos.sql`: durability, rollback after a crash, locking, and `READ COMMITTED` vs `REPEATABLE READ` with two sessions. |
| LLM experiments | `sql_demos/transformation_comparison/` (KNIME vs manual SQL vs Gemini) and `sql_demos/llm_loading/` (Gemini-generated loading procedures, kept unedited). |

---

## 8. What is in the repository

```
├── README.md                     this guide
├── docker-compose.yml            PostgreSQL 16 + Airflow 2.10; every secret comes from .env
├── .env.example                  template of the secrets (copy to .env; .env is never committed)
├── sql/                          run automatically at the first start, in name order
│   ├── 00_contract.sql           schemas, domains, tables, constraints, roles and grants
│   ├── 01_create_logins.sh       the 4 logins, with the passwords from .env
│   ├── 02_quality_checks.sql     the 19 rules, quality.run_checks, the 10 % batch gate
│   ├── 03_core_loading.sql       core.load_full, core.load_incremental (UPSERT), triggers
│   ├── 04_analytics.sql          analytics.fn_refresh: refreshes the materialized views after a load
│   ├── 20_analytics_views.sql    the 17 Workshop #01 views, now in the analytics schema
│   ├── 21_agency_monthly_performance.sql   advanced view (CTEs, LAG, DENSE_RANK, SUM OVER)
│   ├── 22_complaint_backlog_analytics.sql  materialized views: backlog by age, complaint rank change
│   └── 23_pipeline_*.sql         monitoring views: runs, quality, freshness, reliability per step
├── dags/nyc311_pipeline.py       the Airflow DAG
├── knime/                        the KNIME workflow (.knwf)
├── dashboard/Dashboard.pbip      the Power BI project
├── data/
│   ├── raw/                      the 2024 sample, input of KNIME
│   ├── batches/                  the 3 batches produced by KNIME (copy them to incoming/)
│   ├── test_batches/             TEST_100, FAULTY_01, FAULTY_02, INC_BAD_COLUMNS
│   ├── incoming/                 files waiting for Airflow
│   ├── archive/                  files loaded successfully
│   └── failed/                   files refused
├── scripts/                      helpers: setup check, loading files by hand, quality tests
├── sql_demos/                    tests, transaction demos and LLM experiments, run by hand
└── docs/
    ├── architecture.png          the architecture diagram
    ├── CONTRACT.md               names, columns and rules the four members agreed on
    ├── data_preparation_analytics.md   KNIME workflow and batch design
    └── test_expected_results.md  what each test file must give
```

---

## 9. Database at a glance

| Schema | Content | Read by |
|---|---|---|
| `staging` | raw rows as text (`stg_311`), then typed and checked rows (`stg_311_clean`) | pipeline |
| `quality` | the rules, the settings (10 % limit, 2010 lower date), refused rows with their reason | pipeline, auditor |
| `core` | the trusted model: `service_request`, `agency`, `complaint_type`, `location` | pipeline |
| `audit` | `pipeline_run` (one row per step) and `request_history` (every status change) | pipeline, auditor |
| `analytics` | the views and materialized views behind the dashboard | Power BI |

| Login | Used by | Rights |
|---|---|---|
| `airflow_loader` | Airflow | runs the procedures; reads and writes staging, quality, core and audit |
| `powerbi_reader` | Power BI | reads `analytics` only |
| `auditor` | review | reads `audit` and `quality` only |
| `nypd_viewer` | — | created for a planned row-level-security demo; not used by the pipeline |

---

## 10. Reset and common problems

**Start again from an empty database.** This deletes all loaded data and the Airflow history:

```powershell
docker compose down -v
docker compose up -d
```

Also empty `data/incoming/`, `data/archive/` and `data/failed/` (keep the `.gitkeep` files).

| Problem | Cause and fix |
|---|---|
| `docker compose up` says a variable is missing | `.env` was not created, or a value is empty. See step 2.1. |
| `nyc311_postgres` never becomes healthy, or the logs show `exec format error` | Docker ran out of memory while unpacking the image. Give Docker 4 GB or more, then `docker compose down -v`, `docker image rm postgres:16` and `docker compose up -d`. |
| Port 5433 or 8080 already in use | Change `POSTGRES_HOST_PORT` or `AIRFLOW_HOST_PORT` in `.env`, then `docker compose up -d`. |
| Airflow login refused | The password is the `AIRFLOW_ADMIN_PASSWORD` of `.env` at the **first** start. After you change it, run `docker compose down -v`. |
| The DAG does not appear | Wait one minute after the start, then refresh the page. Check `docker compose logs airflow`. |
| A run stays yellow (`up_for_retry`) | PostgreSQL is unreachable. The task retries twice, 30 seconds apart, and continues once the database is back. |
| A run is skipped (pink) | No `FULL_` or `INC_` file is waiting in `data/incoming/`. |
| An `sql/` file was changed after the first start | The `sql/` files run only once. Rerun the changed file in pgAdmin, or reset with `docker compose down -v`. |
| `invalid transaction termination` in pgAdmin | Several `CALL` lines were run together. Run each `CALL` on its own, with autocommit on. |
