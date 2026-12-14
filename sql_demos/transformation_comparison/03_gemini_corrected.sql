-- Gemini SELECT after execution feedback.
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

CREATE TEMP TABLE gemini_transformed AS
WITH trimmed_data AS (
    SELECT
        NULLIF(BTRIM(unique_key), '') AS unique_key,
        NULLIF(BTRIM(created_date), '') AS created_date,
        NULLIF(BTRIM(closed_date), '') AS closed_date,
        NULLIF(BTRIM(due_date), '') AS due_date,
        UPPER(NULLIF(BTRIM(agency), '')) AS agency,
        NULLIF(BTRIM(agency_name), '') AS agency_name,
        NULLIF(BTRIM(complaint_type), '') AS complaint_type,
        NULLIF(BTRIM(descriptor), '') AS descriptor,
        NULLIF(BTRIM(status), '') AS status,
        NULLIF(BTRIM(resolution_description), '') AS resolution_description,
        NULLIF(BTRIM(incident_zip), '') AS incident_zip,
        NULLIF(BTRIM(borough), '') AS borough,
        NULLIF(BTRIM(latitude), '') AS latitude,
        NULLIF(BTRIM(longitude), '') AS longitude,
        NULLIF(BTRIM(open_data_channel_type), '') AS open_data_channel_type
    FROM raw_comparison
)
SELECT
    unique_key,
    created_date,
    CASE
        WHEN created_date ~ '^\d{4}-\d{2}-\d{2}' THEN TO_CHAR(created_date::TIMESTAMP, 'YYYY-MM')
    END AS created_month,
    closed_date,
    due_date,
    agency,
    agency_name,
    complaint_type,
    descriptor,
    status,
    resolution_description,
    incident_zip,
    borough,
    latitude,
    longitude,
    open_data_channel_type
FROM trimmed_data;

SELECT
    COUNT(*) AS total_records,
    COUNT(DISTINCT unique_key) AS unique_requests,
    COUNT(*) FILTER (WHERE created_month IS NULL) AS missing_months
FROM gemini_transformed;

SELECT created_month, COUNT(*) AS total_records
FROM gemini_transformed
GROUP BY created_month
ORDER BY created_month;

SELECT
    COUNT(*) FILTER (
        WHERE g.created_month IS DISTINCT FROM SUBSTRING(TRIM(r.created_date), 1, 7)
    ) AS month_differences,
    COUNT(*) FILTER (
        WHERE g.agency IS DISTINCT FROM UPPER(TRIM(r.agency))
    ) AS agency_differences
FROM raw_comparison r
JOIN gemini_transformed g ON TRIM(r.unique_key) = g.unique_key;
