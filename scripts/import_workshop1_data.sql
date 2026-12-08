-- =====================================================================
-- import_workshop1_data.sql  —  copy the Workshop 1 data into core (ONE TIME)
--
-- Why: Member 1 can rebuild the Power BI dashboard on the new database NOW,
-- without waiting for the pipeline. When the pipeline later reloads the same
-- data (FULL batch), these rows are replaced. They carry batch_id 'W1_IMPORT'.
-- A helper, NOT the pipeline: it only adapts the old values to the new types.
--
-- Before running:
--   1. In pgAdmin, on the Workshop 1 database (port 5432), export each table
--      to CSV WITH HEADER (right-click the table > Import/Export Data > Export):
--         agency.csv, complaint_type.csv, location.csv, service_request.csv
--   2. Put the 4 files in Workshop2/data/workshop1/   (not committed: .gitignore)
-- Then: pgAdmin -> nyc311 (localhost:5433), login postgres, run the whole script.
-- The column order of the CSVs must be the Workshop 1 ERD order (default export).
-- =====================================================================

BEGIN;   -- all or nothing (Course 05): if one step fails, nothing is imported

-- 1. Read the 4 CSV files into temporary tables (as text: nothing can fail here)
CREATE TEMP TABLE w1_agency (agency_code TEXT, agency_name TEXT) ON COMMIT DROP;
CREATE TEMP TABLE w1_complaint_type (complaint_type_id TEXT, complaint_type TEXT, descriptor TEXT) ON COMMIT DROP;
CREATE TEMP TABLE w1_location (location_id TEXT, incident_zip TEXT, borough TEXT) ON COMMIT DROP;
CREATE TEMP TABLE w1_service_request (
    request_id TEXT, created_date TEXT, closed_date TEXT, due_date TEXT, status TEXT,
    channel TEXT, resolution_description TEXT, latitude TEXT, longitude TEXT,
    agency_code TEXT, complaint_type_id TEXT, location_id TEXT) ON COMMIT DROP;

COPY w1_agency          FROM '/data/workshop1/agency.csv'          WITH (FORMAT csv, HEADER true);
COPY w1_complaint_type  FROM '/data/workshop1/complaint_type.csv'  WITH (FORMAT csv, HEADER true);
COPY w1_location        FROM '/data/workshop1/location.csv'        WITH (FORMAT csv, HEADER true);
COPY w1_service_request FROM '/data/workshop1/service_request.csv' WITH (FORMAT csv, HEADER true);

-- 2. Adapt the old locations to the new domains (keep the old id for the mapping)
CREATE TEMP TABLE w1_location_map ON COMMIT DROP AS
SELECT location_id::INT AS old_id,
       CASE WHEN btrim(incident_zip) ~ '^\d{5}(-\d{4})?$' THEN left(btrim(incident_zip), 5)
            ELSE 'Unknown' END AS incident_zip,
       CASE WHEN upper(btrim(borough)) IN ('MANHATTAN', 'BROOKLYN', 'QUEENS', 'BRONX', 'STATEN ISLAND')
            THEN upper(btrim(borough)) ELSE 'Unspecified' END AS borough
FROM w1_location;

-- 3. Fill the dimension tables (natural keys, no duplicates)
INSERT INTO core.agency (agency_code, agency_name)
SELECT btrim(agency_code), COALESCE(NULLIF(btrim(agency_name), ''), btrim(agency_code))
FROM w1_agency
ON CONFLICT (agency_code) DO NOTHING;

INSERT INTO core.complaint_type (complaint_type, descriptor)
SELECT DISTINCT btrim(complaint_type), COALESCE(NULLIF(btrim(descriptor), ''), 'Unspecified')
FROM w1_complaint_type
ON CONFLICT (complaint_type, descriptor) DO NOTHING;

INSERT INTO core.location (incident_zip, borough)
SELECT DISTINCT incident_zip, borough FROM w1_location_map
ON CONFLICT (incident_zip, borough) DO NOTHING;

-- 4. Fill service_request, translating the old ids to the new ones
INSERT INTO core.service_request (
    request_id, created_date, closed_date, due_date, status, channel, resolution_description,
    latitude, longitude, agency_code, complaint_type_id, location_id, batch_id, dq_warnings)
SELECT s.request_id::BIGINT,
       s.created_date::TIMESTAMP,
       NULLIF(s.closed_date, '')::TIMESTAMP,
       NULLIF(s.due_date, '')::TIMESTAMP,
       NULLIF(btrim(s.status), ''),
       NULLIF(btrim(s.channel), ''),
       s.resolution_description,
       CASE WHEN NULLIF(s.latitude, '')::NUMERIC  BETWEEN 40.4  AND 41.0  THEN NULLIF(s.latitude, '')::NUMERIC(9,6)  END,
       CASE WHEN NULLIF(s.longitude, '')::NUMERIC BETWEEN -74.3 AND -73.6 THEN NULLIF(s.longitude, '')::NUMERIC(9,6) END,
       btrim(s.agency_code),
       ct.complaint_type_id,
       l.location_id,
       'W1_IMPORT',
       -- the 2 documented exceptions, needed by the CHECK constraints
       array_remove(ARRAY[
           CASE WHEN NULLIF(s.closed_date, '')::TIMESTAMP < s.created_date::TIMESTAMP THEN 'K01' END,
           CASE WHEN btrim(s.status) = 'Closed' AND NULLIF(s.closed_date, '') IS NULL THEN 'K02' END
       ], NULL)
FROM w1_service_request s
JOIN w1_complaint_type oct ON oct.complaint_type_id = s.complaint_type_id
JOIN core.complaint_type ct
     ON ct.complaint_type = btrim(oct.complaint_type)
    AND ct.descriptor = COALESCE(NULLIF(btrim(oct.descriptor), ''), 'Unspecified')
JOIN w1_location_map olm ON olm.old_id = s.location_id::INT
JOIN core.location l ON l.incident_zip = olm.incident_zip AND l.borough = olm.borough
ON CONFLICT (request_id) DO NOTHING;

-- 5. Check: the number of requests must equal the Workshop 1 count
SELECT (SELECT COUNT(*) FROM w1_service_request) AS in_workshop1_file,
       (SELECT COUNT(*) FROM core.service_request WHERE batch_id = 'W1_IMPORT') AS imported;

COMMIT;

-- 6. Up-to-date statistics for the planner (Course 02)
ANALYZE core.agency, core.complaint_type, core.location, core.service_request;

-- Next: recreate the 17 Workshop 1 views in the analytics schema. Open your
-- Workshop 1 views script, add this line at the very top, and run it:
--     SET search_path = analytics, core;
-- (unqualified table names then find core, and the views are created in analytics)
