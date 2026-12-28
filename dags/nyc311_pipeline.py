"""
nyc311_pipeline - Workshop #02, orchestration of the pipeline.

One run = one batch file from data/incoming/:

  find_batch -> check_file -> load_staging -> run_quality_checks -> choose_load
      -> load_full OR load_incremental -> refresh_analytics -> archive_file

  any failure -> move_to_failed (and the run stays red)

Airflow only gives orders: the cleaning is in KNIME, the rules and the loading are
PostgreSQL procedures. See docs/CONTRACT.md.
"""
import csv
import os
import shutil
from datetime import timedelta
from pathlib import Path

import pendulum
import psycopg2
from airflow.decorators import dag, task
from airflow.exceptions import AirflowFailException, AirflowSkipException
from airflow.models.param import Param
from airflow.providers.postgres.hooks.postgres import PostgresHook

CONN_ID = "nyc311_db"      # defined in docker-compose.yml, login airflow_loader
DATA = Path(os.environ.get("PIPELINE_DATA_DIR", "/opt/airflow/data"))
INCOMING, ARCHIVE, FAILED = DATA / "incoming", DATA / "archive", DATA / "failed"

# The 15 columns of docs/CONTRACT.md section 2, in this order.
COLUMNS = [
    "unique_key", "created_date", "closed_date", "due_date", "agency", "agency_name",
    "complaint_type", "descriptor", "status", "resolution_description", "incident_zip",
    "borough", "latitude", "longitude", "open_data_channel_type",
]


# ---------------------------------------------------------------- helpers
def run_sql(sql, batch_id):
    """
    Run one procedure of the pipeline.
    autocommit=True: the load procedures COMMIT by themselves, which PostgreSQL
    refuses inside an open transaction.
    """
    try:
        PostgresHook(postgres_conn_id=CONN_ID).run(sql, parameters=(batch_id,), autocommit=True)
    except (psycopg2.OperationalError, psycopg2.InterfaceError):
        raise                                   # database unreachable: a retry can help
    except psycopg2.Error as e:
        raise AirflowFailException(str(e))      # bad data or bad SQL: a retry cannot help


def move_file(batch_id, folder):
    """Move the batch file out of incoming/ (an older copy is replaced)."""
    source = INCOMING / f"{batch_id}.csv"
    if not source.exists():
        print(f"{source.name} is not in incoming/, nothing to move")
        return
    folder.mkdir(parents=True, exist_ok=True)
    shutil.move(str(source), str(folder / source.name))
    print(f"{source.name} moved to {folder}")


# ---------------------------------------------------------------- the DAG
@dag(
    dag_id="nyc311_pipeline",
    description="NYC 311: one batch file from incoming/ to the dashboard views",
    start_date=pendulum.datetime(2026, 12, 1, tz="Africa/Algiers"),
    schedule="@hourly",       # looks for a new file every hour; can also be started by hand
    catchup=False,            # do not replay the hours before today
    max_active_runs=1,        # two batches never load at the same time
    default_args={"retries": 2, "retry_delay": timedelta(seconds=30)},
    params={"batch_id": Param(None, type=["null", "string"],
                              description="Empty = the next FULL_ or INC_ file in incoming/")},
    tags=["workshop2"],
)
def nyc311_pipeline():

    @task
    def find_batch(params=None):
        """
        The batch given by hand, or the next file waiting.
        TEST_ and FAULTY_ files are never picked automatically: a TEST_ file is a
        full load, so it would replace the real data in core.
        """
        if params["batch_id"]:
            return params["batch_id"]
        waiting = sorted(p.stem for p in INCOMING.glob("*.csv")
                         if p.stem.startswith(("FULL_", "INC_")))   # FULL_ first, then by month
        if not waiting:
            raise AirflowSkipException("no new file in incoming/")
        print(f"waiting: {waiting}")
        return waiting[0]

    @task
    def check_file(batch_id):
        """Refuse a missing file, an unknown name or a wrong header before the database."""
        path = INCOMING / f"{batch_id}.csv"
        if not batch_id.startswith(("FULL_", "TEST_", "INC_", "FAULTY_")):
            raise AirflowFailException(f"unknown batch prefix: {batch_id}")
        if not path.exists():
            raise AirflowFailException(f"file not found: {path}")
        with path.open(encoding="utf-8-sig", newline="") as f:
            header = next(csv.reader(f), [])
        if header != COLUMNS:
            missing = [c for c in COLUMNS if c not in header]
            raise AirflowFailException(f"wrong header in {path.name}; missing columns: {missing}")

    @task
    def load_staging(batch_id):
        """Copy the CSV into staging.stg_311 in ONE transaction, replacing an older copy."""
        path = INCOMING / f"{batch_id}.csv"
        cols = ", ".join(COLUMNS)
        conn = PostgresHook(postgres_conn_id=CONN_ID).get_conn()
        try:
            with conn, conn.cursor() as cur, path.open(encoding="utf-8-sig", newline="") as f:
                cur.execute("CREATE TEMP TABLE tmp_csv ("
                            + ", ".join(f"{c} TEXT" for c in COLUMNS) + ") ON COMMIT DROP")
                cur.copy_expert("COPY tmp_csv FROM STDIN WITH (FORMAT csv, HEADER true)", f)
                cur.execute("DELETE FROM staging.stg_311 WHERE batch_id = %s", (batch_id,))
                cur.execute(f"INSERT INTO staging.stg_311 (batch_id, {cols}) "
                            f"SELECT %s, {cols} FROM tmp_csv", (batch_id,))
                print(f"{cur.rowcount} rows in staging for {batch_id}")
        finally:
            conn.close()

    @task
    def run_quality_checks(batch_id):
        """Calls quality.run_checks (sql/02_quality_checks.sql): judges every row,
        raises an error if too many are bad."""
        run_sql("CALL quality.run_checks(%s)", batch_id)

    @task.branch
    def choose_load(batch_id):
        """The file name decides the load mode (docs/CONTRACT.md section 2)."""
        return "load_incremental" if batch_id.startswith("INC_") else "load_full"

    @task
    def load_full(batch_id):
        """Calls core.load_full (sql/03_core_loading.sql): empties core, then loads the batch."""
        run_sql("CALL core.load_full(%s)", batch_id)

    @task
    def load_incremental(batch_id):
        """Calls core.load_incremental (sql/03_core_loading.sql): inserts new requests,
        updates changed ones."""
        run_sql("CALL core.load_incremental(%s)", batch_id)

    # one of the two loads is always skipped, so the default "all_success" would never run this
    @task(trigger_rule="none_failed_min_one_success")
    def refresh_analytics(batch_id):
        """Calls analytics.fn_refresh (sql/04_analytics.sql): refreshes the materialized
        views read by Power BI."""
        run_sql("SELECT analytics.fn_refresh(%s)", batch_id)

    @task
    def archive_file(batch_id):
        move_file(batch_id, ARCHIVE)

    @task(trigger_rule="one_failed", retries=0)
    def move_to_failed(batch_id):
        """Runs only if a task failed. Raises at the end: otherwise Airflow, which judges
        a run by its last tasks, would show this run as a success."""
        move_file(batch_id, FAILED)
        raise AirflowFailException(f"batch {batch_id} failed: read the log of the red task before this one")

    batch = find_batch()
    checked, staged = check_file(batch), load_staging(batch)
    judged, branch = run_quality_checks(batch), choose_load(batch)
    full, incremental = load_full(batch), load_incremental(batch)
    refreshed, archived = refresh_analytics(batch), archive_file(batch)

    checked >> staged >> judged >> branch >> [full, incremental] >> refreshed >> archived
    [checked, staged, judged, branch, full, incremental, refreshed, archived] >> move_to_failed(batch)


nyc311_pipeline()
