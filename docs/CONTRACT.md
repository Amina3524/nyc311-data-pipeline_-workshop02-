# The contract (Workshop #02)

Everything two or more members share. Written in SQL in `sql/00_contract.sql`; explained here.
**Change it only if the 4 members agree; push the change the same day and say what to do.**
Anything not written here is free: each owner decides how their part works inside.

## 1. Environment

| Item | Value | Why |
|---|---|---|
| Platform | `docker compose up -d` from the shared `docker-compose.yml` | identical environment on the 4 PCs |
| Secrets | in `.env` (from `.env.example`), never in Git | professional practice: no password in committed files |
| PostgreSQL | 16, database `nyc311`, `localhost:5433` from Windows | 5432 stays for Workshop 1 |
| Inside Docker | the database is `postgres:5432` | Airflow reaches it by service name |
| Ports | bound to `127.0.0.1` | reachable only from your own PC, not from the network |
| Airflow | 2.10.5, http://localhost:8080, user `admin` | |
| Airflow connection | `nyc311_db`, login `airflow_loader` | the pipeline never uses the admin (least privilege) |

## 2. Batch files

| Item | Value | Why |
|---|---|---|
| Columns, in this order | unique_key, created_date, closed_date, due_date, agency, agency_name, complaint_type, descriptor, status, resolution_description, incident_zip, borough, latitude, longitude, open_data_channel_type | loading matches columns by position; Airflow refuses a different header |
| Format | header line, comma, UTF-8 | |
| Dates | ISO `2024-03-01T10:15:00` | unambiguous (03/02 = March 2 or February 3?) |
| File name | `<batch_id>.csv` | the name is all Airflow knows about a new file |
| Drop folder | `data/incoming/` | KNIME writes, Airflow reads; neither starts the other |
| batch_id | `FULL_2024_01_10`, `INC_2024_11`, `INC_2024_12`, `TEST_100`, `FAULTY_01`, `INC_BAD_COLUMNS` | |
| Load mode | prefix `FULL_` / `TEST_` → full load; `INC_` → incremental | the decision is visible in the name |
| Modified records | a request still open at the end of a period reappears, with its new status, in the next INC file | lets us demonstrate UPDATEs and history |

## 3. Schemas

| Schema | Role | Tables | Trusted? |
|---|---|---|---|
| `staging` | the file as received, then checked | stg_311, stg_311_clean | no |
| `quality` | rules, settings, rejected rows | rule, config, rejected | — |
| `core` | clean data, Workshop 1 model | agency, complaint_type, location, service_request | yes |
| `audit` | logbook | pipeline_run, request_history | — |
| `analytics` | what Power BI reads | views (later) | summarised |

Data moves one way: staging → core → analytics. Rights are given per schema.

## 4. Domains (governance layer 1)

| Domain | Accepts |
|---|---|
| `core.borough_name` | MANHATTAN, BROOKLYN, QUEENS, BRONX, STATEN ISLAND, Unspecified |
| `core.zip_code` | 5 digits, or Unknown (text: keeps leading zeros) |
| `core.nyc_latitude` | 40.4 to 41.0, or empty |
| `core.nyc_longitude` | −74.3 to −73.6, or empty |

## 5. Tables

**core** — the Workshop 1 ERD, unchanged (same names and types), plus 4 columns on `service_request`:
`batch_id` (lineage), `loaded_at`, `updated_at`, `dq_warnings`.
Constraints (governance layer 2): PK, FK, UNIQUE pairs, NOT NULL, and
- closed_date ≥ created_date, **unless** the row carries warning K01;
- status Closed needs a closed_date, **unless** K02;
- status is never a blank string.

Indexes (Course 02): created_date, the 3 foreign keys, batch_id.

**staging.stg_311** — the 15 CSV columns as TEXT, `row_num` (order in the file), `batch_id`.
**staging.stg_311_clean** — typed values + `dq_errors`, `dq_warnings`, `is_duplicate`, `is_loadable` (computed).
Written by run_checks (Member 3), read by the loads (Member 2): **only `is_loadable` rows are loaded.**

**quality.rule** — rule_code (`^[ACKVUT]\d{2}$`), dimension (one of 6), severity (FIX / ERROR / WARNING), description, action, enforced_in. Empty: filled by Member 3.
**quality.config** — `max_error_pct = 10`, `min_created_date = 2010-01-01`.
**quality.rejected** — batch_id, row_num, raw_request_id, rule_code, reason, raw_row (JSONB), rejected_at.

**audit.pipeline_run** — one row per step: batch_id, step, mode, status (RUNNING / SUCCESS / FAILED / SKIPPED), rows read / rejected / warning / inserted / updated / unchanged, started_at, ended_at, error_message, run_by.
**audit.request_history** — old/new status and closed date, batch_id, changed_by, changed_at.

Every table and important column is documented inside the database (`COMMENT ON`):
in pgAdmin, select a table → *Properties* → *Comment*.

## 6. Rule codes and decisions

Code = dimension letter + 2 digits: **A** Accuracy, **C** Completeness, **K** Consistency,
**V** Validity, **U** Uniqueness, **T** Timeliness (e.g. C01, V04).

| Decision | Meaning | Where it shows |
|---|---|---|
| FIX | badly written but clear: correct it, load | corrected value in core |
| ERROR | unusable: refuse the row | quality.rejected |
| WARNING | real but imperfect: load and flag | dq_warnings |
| batch refused | more than `max_error_pct` % of rows in ERROR | FAILED in audit, Airflow red |

## 7. Procedures (empty in step 0)

| Airflow step | Call | Owner |
|---|---|---|
| run_quality_checks | `CALL quality.run_checks(p_batch_id TEXT)` | Member 3 |
| load (FULL) | `CALL core.load_full(p_batch_id TEXT)` | Member 2 |
| load (INC) | `CALL core.load_incremental(p_batch_id TEXT)` | Member 2 |
| refresh_analytics | `SELECT analytics.fn_refresh(p_batch_id TEXT)` | Member 2 |

`fn_refresh` is `SECURITY DEFINER` with a fixed `search_path` (only a view's owner may refresh it).

**Every implementation must:**
1. write its own row in `audit.pipeline_run` (RUNNING at the start, then SUCCESS or FAILED with counts);
2. be all-or-nothing (Course 05, atomicity);
3. raise an error when it fails, after logging it (so Airflow turns red);
4. give the same result when run twice on the same batch (idempotent: no duplicates).

## 8. Roles and logins (governance layer 4)

| Group role (00_contract.sql) | Login (01_create_logins.sh) | Used by | Base rights now |
|---|---|---|---|
| pipeline_role | airflow_loader | Airflow | read/write staging, quality, core, audit; TRUNCATE staging, core; run the 4 routines |
| analyst_role | powerbi_reader | Power BI | read analytics only |
| auditor_role | auditor | auditor | read audit and quality |
| agency_viewer_role | nypd_viewer | RLS demo | none yet (Member 3: RLS) |
| — | postgres | database admin | everything |

- Nothing is granted to PUBLIC: no default access to schemas, routines, or the database.
- Default privileges: a table or view created later automatically gets the same rights.
- Passwords: only in each member's `.env`.

## 9. Test files

In `data/test_batches/`, expected results in `docs/test_expected_results.md`:
`TEST_100` (every rule), `FAULTY_01` (too many errors → batch refused),
`INC_BAD_COLUMNS` (wrong structure → refused by Airflow).
