-- =====================================================================
-- 00_contract.sql  —  THE CONTRACT, written in SQL   (Workshop #02, step 0)
-- What it is : the EMPTY building every member builds on: schemas, domains,
--              tables, constraints, indexes, documentation (COMMENT ON),
--              group roles with base rights, and every procedure Airflow
--              will call — with an EMPTY body.
--
-- Runs automatically at the first "docker compose up -d" (folder sql/),
-- BEFORE 01_create_logins.sh.
-- =====================================================================


-- =====================================================================
-- STEP 1 — SCHEMAS: one per stage of the data 
-- =====================================================================
CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS quality;
CREATE SCHEMA IF NOT EXISTS core;
CREATE SCHEMA IF NOT EXISTS audit;
CREATE SCHEMA IF NOT EXISTS analytics;

COMMENT ON SCHEMA staging   IS 'Arrival area: each batch file as received (all text), then fixed, typed and judged. Not trusted.';
COMMENT ON SCHEMA quality   IS 'Quality rules, pipeline settings and every rejected row with its reason.';
COMMENT ON SCHEMA core      IS 'Clean, trusted data: the Workshop 1 model (agency, complaint_type, location, service_request).';
COMMENT ON SCHEMA audit     IS 'Logbook: one row per pipeline step, and the history of status changes.';
COMMENT ON SCHEMA analytics IS 'Views and materialized views read by Power BI. The only schema the dashboard can read.';


-- =====================================================================
-- STEP 2 — DOMAINS (governance layer 1): types with their rule built in
-- CREATE DOMAIN has no IF NOT EXISTS, so we test first.
-- =====================================================================
DO $$
BEGIN
    IF to_regtype('core.borough_name') IS NULL THEN
        CREATE DOMAIN core.borough_name AS VARCHAR(20) NOT NULL
            CHECK (VALUE IN ('MANHATTAN', 'BROOKLYN', 'QUEENS', 'BRONX', 'STATEN ISLAND', 'Unspecified'));
    END IF;
    IF to_regtype('core.zip_code') IS NULL THEN
        CREATE DOMAIN core.zip_code AS VARCHAR(10) NOT NULL
            CHECK (VALUE ~ '^\d{5}$' OR VALUE = 'Unknown');
    END IF;
    IF to_regtype('core.nyc_latitude') IS NULL THEN
        CREATE DOMAIN core.nyc_latitude AS NUMERIC(9,6)
            CHECK (VALUE BETWEEN 40.4 AND 41.0);
    END IF;
    IF to_regtype('core.nyc_longitude') IS NULL THEN
        CREATE DOMAIN core.nyc_longitude AS NUMERIC(9,6)
            CHECK (VALUE BETWEEN -74.3 AND -73.6);
    END IF;
END $$;

COMMENT ON DOMAIN core.borough_name  IS 'One of the 5 NYC boroughs, or Unspecified when missing/invalid (rule V04).';
COMMENT ON DOMAIN core.zip_code      IS '5-digit ZIP kept as text (leading zeros), or Unknown when missing/invalid (rule V05).';
COMMENT ON DOMAIN core.nyc_latitude  IS 'Latitude inside New York City; empty when missing or outside (rule A01).';
COMMENT ON DOMAIN core.nyc_longitude IS 'Longitude inside New York City; empty when missing or outside (rule A01).';


-- =====================================================================
-- STEP 3 — CORE: the Workshop 1 model (same names and types)
-- + 4 traceability columns. 
-- =====================================================================
CREATE TABLE IF NOT EXISTS core.agency (
    agency_code  VARCHAR(20) PRIMARY KEY,
    agency_name  TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS core.complaint_type (
    complaint_type_id  SERIAL PRIMARY KEY,
    complaint_type     TEXT NOT NULL,
    descriptor         TEXT NOT NULL,
    CONSTRAINT uq_complaint_type UNIQUE (complaint_type, descriptor)
);

CREATE TABLE IF NOT EXISTS core.location (
    location_id   SERIAL PRIMARY KEY,
    incident_zip  core.zip_code,
    borough       core.borough_name,
    CONSTRAINT uq_location UNIQUE (incident_zip, borough)
);

CREATE TABLE IF NOT EXISTS core.service_request (
    request_id              BIGINT PRIMARY KEY,
    created_date            TIMESTAMP NOT NULL,
    closed_date             TIMESTAMP,
    due_date                TIMESTAMP,
    status                  VARCHAR(30),
    channel                 VARCHAR(20),
    resolution_description  TEXT,
    latitude                core.nyc_latitude,
    longitude               core.nyc_longitude,
    agency_code             VARCHAR(20) NOT NULL REFERENCES core.agency (agency_code),
    complaint_type_id       INTEGER     NOT NULL REFERENCES core.complaint_type (complaint_type_id),
    location_id             INTEGER     NOT NULL REFERENCES core.location (location_id),
    -- traceability 
    batch_id                TEXT        NOT NULL,
    loaded_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at              TIMESTAMPTZ,
    dq_warnings             TEXT[]      NOT NULL DEFAULT '{}',
    -- governance layer 2: rules on several columns, with DOCUMENTED exceptions
    CONSTRAINT chk_closed_after_created
        CHECK (closed_date IS NULL OR closed_date >= created_date OR 'K01' = ANY (dq_warnings)),
    CONSTRAINT chk_closed_has_date
        CHECK (status IS DISTINCT FROM 'Closed' OR closed_date IS NOT NULL OR 'K02' = ANY (dq_warnings)),
    CONSTRAINT chk_status_not_blank
        CHECK (status IS NULL OR btrim(status) <> '')
);

-- B-tree indexes on the foreign keys (joins) and on the columns the
-- dashboard filters on.
CREATE INDEX IF NOT EXISTS idx_sr_created   ON core.service_request (created_date);
CREATE INDEX IF NOT EXISTS idx_sr_agency    ON core.service_request (agency_code);
CREATE INDEX IF NOT EXISTS idx_sr_complaint ON core.service_request (complaint_type_id);
CREATE INDEX IF NOT EXISTS idx_sr_location  ON core.service_request (location_id);
CREATE INDEX IF NOT EXISTS idx_sr_batch     ON core.service_request (batch_id);

COMMENT ON TABLE  core.agency          IS 'One row per NYC agency (NYPD, HPD...). Natural key: agency_code.';
COMMENT ON TABLE  core.complaint_type  IS 'One row per (complaint_type, descriptor) pair.';
COMMENT ON TABLE  core.location        IS 'One row per (ZIP, borough) pair.';
COMMENT ON TABLE  core.service_request IS 'Fact table: one row per 311 request. Written only by the load procedures.';
COMMENT ON COLUMN core.service_request.request_id  IS 'The 311 unique_key: lets the incremental load recognise a request already loaded.';
COMMENT ON COLUMN core.service_request.batch_id    IS 'Lineage: the batch file that last inserted or changed this row.';
COMMENT ON COLUMN core.service_request.loaded_at   IS 'When the row was first loaded (freshness).';
COMMENT ON COLUMN core.service_request.updated_at  IS 'When the row last changed (set by a trigger, Member 2).';
COMMENT ON COLUMN core.service_request.dq_warnings IS 'Warning rules broken by this row (e.g. {K01}); the row is kept and flagged.';
COMMENT ON CONSTRAINT chk_closed_after_created ON core.service_request IS 'Closed after created, except rows flagged K01 (real requests kept on purpose).';
COMMENT ON CONSTRAINT chk_closed_has_date ON core.service_request IS 'A Closed request needs a closed_date, except rows flagged K02.';


-- =====================================================================
-- STEP 4 — STAGING (intermediate results)
-- =====================================================================

-- 4a. The file exactly as received. ALL TEXT: loading a file never fails.
CREATE TABLE IF NOT EXISTS staging.stg_311 (
    row_num                 BIGSERIAL PRIMARY KEY,
    batch_id                TEXT NOT NULL,
    unique_key              TEXT,
    created_date            TEXT,
    closed_date             TEXT,
    due_date                TEXT,
    agency                  TEXT,
    agency_name             TEXT,
    complaint_type          TEXT,
    descriptor              TEXT,
    status                  TEXT,
    resolution_description  TEXT,
    incident_zip            TEXT,
    borough                 TEXT,
    latitude                TEXT,
    longitude               TEXT,
    open_data_channel_type  TEXT,
    loaded_at               TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_stg_311_batch ON staging.stg_311 (batch_id);

-- 4b. Same rows after fixing and typing, with the verdict of the checks.
--     WRITTEN by quality.run_checks.
CREATE TABLE IF NOT EXISTS staging.stg_311_clean (
    row_num                 BIGINT PRIMARY KEY REFERENCES staging.stg_311 (row_num) ON DELETE CASCADE,
    batch_id                TEXT NOT NULL,
    request_id              BIGINT,
    created_date            TIMESTAMP,
    closed_date             TIMESTAMP,
    due_date                TIMESTAMP,
    status                  TEXT,
    channel                 TEXT,
    resolution_description  TEXT,
    latitude                NUMERIC,
    longitude               NUMERIC,
    agency_code             TEXT,
    agency_name             TEXT,
    complaint_type          TEXT,
    descriptor              TEXT,
    incident_zip            TEXT,
    borough                 TEXT,
    dq_errors               TEXT[]  NOT NULL DEFAULT '{}',
    dq_warnings             TEXT[]  NOT NULL DEFAULT '{}',
    is_duplicate            BOOLEAN NOT NULL DEFAULT FALSE,
    is_loadable             BOOLEAN GENERATED ALWAYS AS (cardinality(dq_errors) = 0 AND NOT is_duplicate) STORED
);
CREATE INDEX IF NOT EXISTS idx_stg_311_clean_batch ON staging.stg_311_clean (batch_id);

COMMENT ON TABLE staging.stg_311       IS 'One row per CSV line, all columns as text, in file order (row_num).';
COMMENT ON TABLE staging.stg_311_clean IS 'Hand-over table: written by quality.run_checks, read by core.load_*; only is_loadable rows are loaded.';
COMMENT ON COLUMN staging.stg_311_clean.dq_errors   IS 'ERROR rules broken: the row is rejected.';
COMMENT ON COLUMN staging.stg_311_clean.dq_warnings IS 'WARNING rules broken: the row is loaded and flagged.';
COMMENT ON COLUMN staging.stg_311_clean.is_loadable IS 'Computed: no error and not an older duplicate copy.';


-- =====================================================================
-- STEP 5 — QUALITY (tables only: the rules are inserted later)
-- =====================================================================
CREATE TABLE IF NOT EXISTS quality.rule (
    rule_code    TEXT PRIMARY KEY CHECK (rule_code ~ '^[ACKVUT]\d{2}$'),
    dimension    TEXT NOT NULL CHECK (dimension IN
                    ('Accuracy', 'Completeness', 'Consistency', 'Validity', 'Uniqueness', 'Timeliness')),
    severity     TEXT NOT NULL CHECK (severity IN ('FIX', 'ERROR', 'WARNING')),
    description  TEXT NOT NULL,
    action       TEXT NOT NULL,
    enforced_in  TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS quality.config (
    key          TEXT PRIMARY KEY,
    value        TEXT NOT NULL,
    description  TEXT
);
INSERT INTO quality.config (key, value, description) VALUES
    ('max_error_pct',    '10',         'Above this % of rows breaking an ERROR rule, the whole batch is refused (T02).'),
    ('min_created_date', '2010-01-01', 'Requests created before this date are invalid (T01).')
ON CONFLICT (key) DO NOTHING;

CREATE TABLE IF NOT EXISTS quality.rejected (
    reject_id       BIGSERIAL PRIMARY KEY,
    batch_id        TEXT NOT NULL,
    row_num         BIGINT,
    raw_request_id  TEXT,
    rule_code       TEXT NOT NULL REFERENCES quality.rule (rule_code),
    reason          TEXT NOT NULL,
    raw_row         JSONB NOT NULL,
    rejected_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_rejected_batch ON quality.rejected (batch_id);

COMMENT ON TABLE quality.rule     IS 'The quality rules as data (code = dimension letter + 2 digits).';
COMMENT ON TABLE quality.config   IS 'Pipeline settings: change a threshold with UPDATE, no code change.';
COMMENT ON TABLE quality.rejected IS 'Every refused row: batch, line, rule, reason, and the whole original line (JSONB).';


-- =====================================================================
-- STEP 6 — AUDIT
-- =====================================================================
CREATE TABLE IF NOT EXISTS audit.pipeline_run (
    run_id          SERIAL PRIMARY KEY,
    batch_id        TEXT NOT NULL,
    step            TEXT NOT NULL CHECK (step IN ('run_checks', 'load_full', 'load_incremental', 'refresh_analytics')),
    mode            TEXT CHECK (mode IN ('FULL', 'INCR')),
    status          TEXT NOT NULL CHECK (status IN ('RUNNING', 'SUCCESS', 'FAILED', 'SKIPPED')),
    rows_read       INTEGER,
    rows_rejected   INTEGER,
    rows_warning    INTEGER,
    rows_inserted   INTEGER,
    rows_updated    INTEGER,
    rows_unchanged  INTEGER,
    started_at      TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    ended_at        TIMESTAMPTZ,
    error_message   TEXT,
    run_by          TEXT NOT NULL DEFAULT current_user
);
CREATE INDEX IF NOT EXISTS idx_pipeline_run_batch ON audit.pipeline_run (batch_id, step);

CREATE TABLE IF NOT EXISTS audit.request_history (
    history_id   BIGSERIAL PRIMARY KEY,
    request_id   BIGINT NOT NULL,
    old_status   VARCHAR(30),
    new_status   VARCHAR(30),
    old_closed   TIMESTAMP,
    new_closed   TIMESTAMP,
    batch_id     TEXT,
    changed_by   TEXT NOT NULL DEFAULT current_user,
    changed_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_request_history_request ON audit.request_history (request_id);

COMMENT ON TABLE audit.pipeline_run    IS 'One row per step of one run: RUNNING at start, then SUCCESS/FAILED with counts. Written by every procedure.';
COMMENT ON TABLE audit.request_history IS 'Old/new status and closed date of a request each time it changes (trigger, Member 2).';


-- =====================================================================
-- STEP 7 — STUB PROCEDURES: final name + parameter, EMPTY body.
-- Airflow calls them; owners replace the body later with
-- CREATE OR REPLACE, keeping exactly the same signature.
--
-- Behaviour every implementation must respect:
--   1. writes its own row in audit.pipeline_run (RUNNING -> SUCCESS/FAILED)
--   2. all or nothing                       (atomicity)
--   3. raises an error when it fails        (so Airflow turns red)
--   4. can run twice on the same batch      (idempotent: no duplicates)
-- =====================================================================
CREATE OR REPLACE PROCEDURE quality.run_checks(p_batch_id TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    RAISE NOTICE 'quality.run_checks(%): not implemented yet (owner: Member 3)', p_batch_id;
END $$;

CREATE OR REPLACE PROCEDURE core.load_full(p_batch_id TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    RAISE NOTICE 'core.load_full(%): not implemented yet (owner: Member 2)', p_batch_id;
END $$;

CREATE OR REPLACE PROCEDURE core.load_incremental(p_batch_id TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    RAISE NOTICE 'core.load_incremental(%): not implemented yet (owner: Member 2)', p_batch_id;
END $$;

-- SECURITY DEFINER: REFRESH MATERIALIZED VIEW is allowed only to the owner of the view,
-- so this function runs with its owner's rights. The fixed search_path prevents an
-- attacker from hijacking object names (security).
CREATE OR REPLACE FUNCTION analytics.fn_refresh(p_batch_id TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, analytics, audit
AS $$
BEGIN
    RAISE NOTICE 'analytics.fn_refresh(%): not implemented yet (owner: Member 2)', p_batch_id;
END $$;

COMMENT ON PROCEDURE quality.run_checks(TEXT)       IS 'Fix, check and judge the staging rows of a batch; fill stg_311_clean and quality.rejected; refuse the batch above max_error_pct. Owner: Member 3.';
COMMENT ON PROCEDURE core.load_full(TEXT)           IS 'Empty core and load the loadable rows of a batch. Owner: Member 2.';
COMMENT ON PROCEDURE core.load_incremental(TEXT)    IS 'Insert new requests and update changed ones (UPSERT). Owner: Member 2.';
COMMENT ON FUNCTION  analytics.fn_refresh(TEXT)     IS 'Refresh the materialized views after a load. Owner: Member 2.';


-- =====================================================================
-- STEP 8 — GROUP ROLES AND BASE RIGHTS (governance)
-- Group roles cannot log in; logins are created by 01_create_logins.sh
-- (passwords come from .env, never from a committed file).
-- Detailed rights and Row-Level Security: Member 3 (05_security.sql).
-- =====================================================================
DO $$
DECLARE r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['pipeline_role', 'analyst_role', 'auditor_role', 'agency_viewer_role'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', r);
        END IF;
    END LOOP;
END $$;

COMMENT ON ROLE pipeline_role      IS 'Airflow: writes staging, quality, core, audit; runs the pipeline procedures.';
COMMENT ON ROLE analyst_role       IS 'Power BI: reads the analytics schema only.';
COMMENT ON ROLE auditor_role       IS 'Auditor: reads audit and quality (read-only).';
COMMENT ON ROLE agency_viewer_role IS 'Agency user: sees only its own agency''s requests (RLS, Member 3).';

-- Least privilege: nobody gets anything by default.
REVOKE ALL ON SCHEMA staging, quality, core, audit, analytics FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA quality, core, analytics FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA staging, quality, core, audit, analytics
    REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

-- pipeline_role (Airflow)
GRANT USAGE ON SCHEMA staging, quality, core, audit, analytics TO pipeline_role;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA staging, core TO pipeline_role;
GRANT SELECT, INSERT, UPDATE, DELETE           ON ALL TABLES IN SCHEMA quality, audit TO pipeline_role;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA staging, quality, core, audit TO pipeline_role;
GRANT EXECUTE ON PROCEDURE quality.run_checks(TEXT), core.load_full(TEXT), core.load_incremental(TEXT)
    TO pipeline_role;
GRANT EXECUTE ON FUNCTION analytics.fn_refresh(TEXT) TO pipeline_role;

-- analyst_role (Power BI): read analytics only
GRANT USAGE  ON SCHEMA analytics TO analyst_role;
GRANT SELECT ON ALL TABLES IN SCHEMA analytics TO analyst_role;

-- auditor_role: read audit and quality only
GRANT USAGE  ON SCHEMA audit, quality TO auditor_role;
GRANT SELECT ON ALL TABLES IN SCHEMA audit, quality TO auditor_role;

-- Objects created LATER by the admin (postgres) get the same rights automatically,
-- so a new table or view never needs a manual GRANT to work.
ALTER DEFAULT PRIVILEGES IN SCHEMA staging, core
    GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON TABLES TO pipeline_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA quality, audit
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO pipeline_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA staging, quality, core, audit
    GRANT USAGE, SELECT ON SEQUENCES TO pipeline_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA analytics
    GRANT SELECT ON TABLES TO analyst_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA audit, quality
    GRANT SELECT ON TABLES TO auditor_role;

-- =====================================================================
-- End of the contract. Check with scripts/check_setup.sql.
-- =====================================================================
