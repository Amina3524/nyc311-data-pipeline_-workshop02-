# Workshop #02 — Building a Reliable Data Pipeline (NYC 311)

Workshop #01 loaded NYC 311 data into PostgreSQL once, by hand. Workshop #02 makes it a
**pipeline**: batch files are cleaned (KNIME), checked against quality rules and loaded
(PostgreSQL procedures) by an orchestrator (Airflow), then shown in the improved Power BI dashboard.

This folder is the **step 0 kit**: the shared, EMPTY structure everyone builds on.
It contains no implementation: the procedures exist with an empty body.

```
CSV ─► KNIME ─► data/incoming ─► Airflow ─► staging ─► quality checks ─► core ─► analytics ─► Power BI
                                               └──────────── audit (every step) ────────────┘
```

---

## 1. Start (everyone, once)

1. Install and open **Docker Desktop** (wait for *Engine running*).
2. `git pull`, then open PowerShell **in this folder** (`Workshop2`).
3. Create your secrets file from the template, then open it and replace every `change_me_...`:
   ```
   copy .env.example .env
   notepad .env
   ```
4. Start everything:
   ```
   docker compose up -d
   docker compose ps          # both containers "running", postgres "healthy"
   ```
5. **pgAdmin** → new server: host `localhost`, port `5433`, user `postgres`,
   password = your `POSTGRES_ADMIN_PASSWORD`, database `nyc311`.
6. Run `scripts/check_setup.sql` in pgAdmin and compare with the expected results in its comments.
7. **Airflow** → http://localhost:8080, user `admin`, password = your `AIRFLOW_ADMIN_PASSWORD`.

**Already ran an older version of this project?** First remove it, from the OLD folder:
`docker compose down -v` (deletes the old database), then follow the steps above.

Details, daily commands and common problems: `docs/DOCKER_GUIDE.md`.

---

## 2. Important to understand

- **Each member has their own database**, on their own PC. Same recipe, separate data.
  What you click in pgAdmin stays on your PC.
- **Git shares the code, not the data.** To share a table, a procedure or a view, write it in a
  `.sql` file and push it. Each PC rebuilds the database from the files.
- The `sql/` files run automatically **only at the first start**. After someone changes one,
  rerun that file in pgAdmin (our files are safe to run twice).
- **Secrets never go into Git.** Passwords live only in your `.env`.

---

## 3. Folders and owners

```
Workshop2/
├── README.md                  you are here
├── docker-compose.yml         the platform recipe (do not change alone)
├── .env.example               template of the secrets  → copy to .env (never committed)
├── .gitignore / .gitattributes
├── sql/                       runs automatically at the first start, in name order
│   ├── 00_contract.sql        THE CONTRACT: schemas, domains, tables, empty procedures, group roles
│   └── 01_create_logins.sh    creates the 4 logins with the passwords from .env
├── sql_demos/                 scripts run BY HAND for demos (transactions, governance, evidence)
├── dags/                      Airflow DAG                                    Member 4
├── knime/                     KNIME workflow                                 Member 1
├── dashboard/                 Power BI file (.pbix)                          Member 1
├── scripts/                   helpers (not the pipeline)
│   ├── check_setup.sql        "is my environment correct?"
│   ├── load_test_file.sql     put a test CSV into staging (test without KNIME/Airflow)
│   └── import_workshop1_data.sql  copy the Workshop 1 data into core (one time, for Power BI)
├── data/
│   ├── raw/                   original 311 CSV (not in Git)                  Member 1
│   ├── workshop1/             Workshop 1 tables exported as CSV (not in Git)
│   ├── test_batches/          TEST_100, FAULTY_01, INC_BAD_COLUMNS (in Git)
│   ├── incoming/              KNIME drops batch files here, Airflow picks them up
│   ├── archive/               processed successfully (Airflow)
│   └── failed/                refused (Airflow)
└── docs/
    ├── CONTRACT.md            everything agreed, and why
    ├── COURSE_MAP.md          where each course concept is applied, and by whom
    ├── DOCKER_GUIDE.md        Docker, secrets, daily commands, problems
    └── test_expected_results.md   what each test file must give
```

| Member | Part | Main deliverables |
|---|---|---|
| 1 | Preparation + dashboard | batches, KNIME workflow, enhanced dashboard (6) |
| 2 | Database + loading | database implementation (3), loads, transaction demos, report assembly (7) |
| 3 | Quality + governance | quality rules, run_checks, security, quality & governance docs (4) |
| 4 | Orchestration + architecture | Airflow DAG, architecture (1), execution evidence (5), demo |

---

## 4. Your first task after step 0

Work against the contract and the test files, never against someone's unfinished part.

| Member | First task | Done when |
|---|---|---|
| 1 | Export the Workshop 1 tables to `data/workshop1/`, run `scripts/import_workshop1_data.sql`, recreate the 17 views in `analytics`, reconnect Power BI with `powerbi_reader` | the old dashboard works on the new database |
| 2 | Write `core.load_full` (in `sql/03_core_loading.sql`) and test it on TEST_100 | the expected rows of `test_expected_results.md` are in core |
| 3 | Insert the 19 rules into `quality.rule` and write `quality.run_checks` (in `sql/02_quality_checks.sql`) | TEST_100 and FAULTY_01 give the expected results |
| 4 | Write the DAG (in `dags/`) calling the 4 empty procedures | the DAG is green on TEST_100 and turns red when a procedure raises an error |

Put a test file into staging with `scripts/load_test_file.sql`.

---

## 5. Git rules

1. One branch per member; never push directly to `main`; merge after one other member has looked.
2. `docker-compose.yml`, `sql/00_contract.sql` and `docs/CONTRACT.md` change only if the 4 agree;
   the change is pushed the same day **and announced with what to do** ("rerun this file" / "reset").
3. Small, frequent commits with a clear message: `run_checks: rule C01`.
4. Never commit `.env`, real data files, or a password in any file.

---

## 6. File naming in `sql/` (agreed now, files created later by their owners)

| File | Content | Owner |
|---|---|---|
| `00_contract.sql` | the contract | Member 2, agreed by all |
| `01_create_logins.sh` | logins from `.env` | Member 2 |
| `02_quality_checks.sql` | rules + `quality.run_checks` | Member 3 |
| `03_core_loading.sql` | `load_full`, `load_incremental`, triggers | Member 2 |
| `04_analytics.sql` | Workshop 1 views, new (materialized) views, `fn_refresh` | Member 2 collects, everyone writes one view |
| `05_security.sql` | detailed rights, Row-Level Security | Member 3 |
