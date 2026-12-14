-- PostgreSQL 16 / psql. Run in a fresh session; all tables are temporary.
-- Copy the raw CSV into the PostgreSQL container first (see README.md).
\set ON_ERROR_STOP on
\timing on

CREATE TEMP TABLE raw_comparison (
    unique_key TEXT,
    created_date TEXT,
    closed_date TEXT,
    due_date TEXT,
    agency TEXT,
    agency_name TEXT,
    complaint_type TEXT,
    descriptor TEXT,
    status TEXT,
    resolution_description TEXT,
    incident_zip TEXT,
    borough TEXT,
    latitude TEXT,
    longitude TEXT,
    open_data_channel_type TEXT
);

\copy raw_comparison FROM '/tmp/civicpulse_raw_comparison.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8');

CREATE TEMP TABLE sql_transformed AS
SELECT
    TRIM(unique_key) AS unique_key,
    TRIM(created_date) AS created_date,
    TRIM(closed_date) AS closed_date,
    TRIM(due_date) AS due_date,
    UPPER(TRIM(agency)) AS agency,
    TRIM(agency_name) AS agency_name,
    TRIM(complaint_type) AS complaint_type,
    TRIM(descriptor) AS descriptor,
    TRIM(status) AS status,
    TRIM(resolution_description) AS resolution_description,
    TRIM(incident_zip) AS incident_zip,
    TRIM(borough) AS borough,
    TRIM(latitude) AS latitude,
    TRIM(longitude) AS longitude,
    TRIM(open_data_channel_type) AS open_data_channel_type,
    SUBSTRING(TRIM(created_date), 1, 7) AS creation_month
FROM raw_comparison;

SELECT COUNT(*) AS total_records FROM sql_transformed;

SELECT creation_month, COUNT(*) AS total_records
FROM sql_transformed
GROUP BY creation_month
ORDER BY creation_month;
