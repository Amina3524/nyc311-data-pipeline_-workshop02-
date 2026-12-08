-- =====================================================================
-- load_test_file.sql  —  put a test CSV into staging.stg_311, from pgAdmin
--
-- A testing helper, NOT part of the pipeline: in the real pipeline, Airflow
-- does this step. It lets Members 2 and 3 test their procedures alone,
-- without KNIME or Airflow.
--
-- How: pgAdmin, database nyc311 (port 5433), login postgres (the admin: COPY FROM a file needs it).
--      Change the 2 values marked <<< and run the whole script (F5).
-- Works because docker-compose.yml shares ./data with PostgreSQL as /data.
-- =====================================================================

-- 1. a temporary table with the 15 CSV columns, all text
DROP TABLE IF EXISTS tmp_csv;
CREATE TEMP TABLE tmp_csv (
    unique_key TEXT, created_date TEXT, closed_date TEXT, due_date TEXT,
    agency TEXT, agency_name TEXT, complaint_type TEXT, descriptor TEXT,
    status TEXT, resolution_description TEXT, incident_zip TEXT, borough TEXT,
    latitude TEXT, longitude TEXT, open_data_channel_type TEXT
);

-- 2. read the file                                         <<< file name
COPY tmp_csv FROM '/data/test_batches/TEST_100.csv' WITH (FORMAT csv, HEADER true);

-- 3. remove an earlier copy of the same batch, then copy it into staging
--                                                          <<< batch_id (= file name without .csv)
DELETE FROM staging.stg_311 WHERE batch_id = 'TEST_100';
INSERT INTO staging.stg_311 (batch_id, unique_key, created_date, closed_date, due_date,
        agency, agency_name, complaint_type, descriptor, status, resolution_description,
        incident_zip, borough, latitude, longitude, open_data_channel_type)
SELECT 'TEST_100', * FROM tmp_csv;

-- 4. check: TEST_100 -> 100 rows, FAULTY_01 -> 40 rows
SELECT batch_id, COUNT(*) FROM staging.stg_311 GROUP BY batch_id;
