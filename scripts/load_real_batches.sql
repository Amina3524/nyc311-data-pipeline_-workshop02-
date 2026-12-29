-- =====================================================================
-- load_real_batches.sql  —  put Ilhem's 3 real CSV batches into staging.stg_311
--
-- Testing helper used until the Airflow DAG does this step.
-- How: pgAdmin, database nyc311, login postgres. Run the whole script (F5).
-- Files expected in the project folder data/incoming/ (seen as /data/incoming/):
--     FULL_2024_01_10.csv   INC_2024_11.csv   INC_2024_12.csv
-- =====================================================================

DROP TABLE IF EXISTS tmp_csv;
CREATE TEMP TABLE tmp_csv (
    unique_key TEXT, created_date TEXT, closed_date TEXT, due_date TEXT,
    agency TEXT, agency_name TEXT, complaint_type TEXT, descriptor TEXT,
    status TEXT, resolution_description TEXT, incident_zip TEXT, borough TEXT,
    latitude TEXT, longitude TEXT, open_data_channel_type TEXT
);

DO $$
DECLARE
    b TEXT;
BEGIN
    FOREACH b IN ARRAY ARRAY['FULL_2024_01_10', 'INC_2024_11', 'INC_2024_12'] LOOP
        TRUNCATE tmp_csv;
        EXECUTE format('COPY tmp_csv FROM %L WITH (FORMAT csv, HEADER true)',
                       '/data/incoming/' || b || '.csv');
        DELETE FROM staging.stg_311 WHERE batch_id = b;
        INSERT INTO staging.stg_311 (batch_id, unique_key, created_date, closed_date, due_date,
                agency, agency_name, complaint_type, descriptor, status, resolution_description,
                incident_zip, borough, latitude, longitude, open_data_channel_type)
        SELECT b, * FROM tmp_csv;
    END LOOP;
END $$;

-- Expected: FULL_2024_01_10 -> 37649, INC_2024_11 -> 3927, INC_2024_12 -> 4184
SELECT batch_id, count(*) FROM staging.stg_311 GROUP BY batch_id ORDER BY batch_id;
