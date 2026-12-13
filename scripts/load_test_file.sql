-- 1. Create the 15-column temporary table
DROP TABLE IF EXISTS tmp_csv;
CREATE TEMP TABLE tmp_csv (
    unique_key TEXT, created_date TEXT, closed_date TEXT, due_date TEXT,
    agency TEXT, agency_name TEXT, complaint_type TEXT, descriptor TEXT,
    status TEXT, resolution_description TEXT, incident_zip TEXT, borough TEXT,
    latitude TEXT, longitude TEXT, open_data_channel_type TEXT
);

-- 2. Load TEST_100 (100 rows)
COPY tmp_csv FROM '/data/test_batches/TEST_100.csv' WITH (FORMAT csv, HEADER true);
DELETE FROM staging.stg_311 WHERE batch_id = 'TEST_100';
INSERT INTO staging.stg_311 (batch_id, unique_key, created_date, closed_date, due_date,
        agency, agency_name, complaint_type, descriptor, status, resolution_description,
        incident_zip, borough, latitude, longitude, open_data_channel_type)
SELECT 'TEST_100', * FROM tmp_csv;

-- 3. Empty tmp_csv and load FAULTY_01 (40 rows)
TRUNCATE tmp_csv;
COPY tmp_csv FROM '/data/test_batches/FAULTY_01.csv' WITH (FORMAT csv, HEADER true);
DELETE FROM staging.stg_311 WHERE batch_id = 'FAULTY_01';
INSERT INTO staging.stg_311 (batch_id, unique_key, created_date, closed_date, due_date,
        agency, agency_name, complaint_type, descriptor, status, resolution_description,
        incident_zip, borough, latitude, longitude, open_data_channel_type)
SELECT 'FAULTY_01', * FROM tmp_csv;

-- 4. Empty tmp_csv and load FAULTY_02 (30 rows)
TRUNCATE tmp_csv;
COPY tmp_csv FROM '/data/test_batches/FAULTY_02.csv' WITH (FORMAT csv, HEADER true);
DELETE FROM staging.stg_311 WHERE batch_id = 'FAULTY_02';
INSERT INTO staging.stg_311 (batch_id, unique_key, created_date, closed_date, due_date,
        agency, agency_name, complaint_type, descriptor, status, resolution_description,
        incident_zip, borough, latitude, longitude, open_data_channel_type)
SELECT 'FAULTY_02', * FROM tmp_csv;

-- 5. Verify all three batches are in staging (FAULTY_01 -> 40, FAULTY_02 -> 30, TEST_100 -> 100)
SELECT batch_id, COUNT(*) FROM staging.stg_311 GROUP BY batch_id ORDER BY batch_id;