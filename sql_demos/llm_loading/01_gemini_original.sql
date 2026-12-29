-- =====================================================================
-- 01_gemini_original.sql — Gemini's answer, kept UNMODIFIED as evidence
-- (Experiment 3 of the LLM document). Do NOT run it on the team database:
-- it creates a second core.load_incremental and fails on the audit table.
-- =====================================================================

CREATE TABLE IF NOT EXISTS audit.request_history (
    history_id      BIGSERIAL PRIMARY KEY,
    request_id      BIGINT NOT NULL,
    old_status      VARCHAR(30),
    new_status      VARCHAR(30),
    old_closed_date TIMESTAMP,
    new_closed_date TIMESTAMP,
    batch_id        TEXT,
    changed_at      TIMESTAMP NOT NULL DEFAULT clock_timestamp()
);

CREATE OR REPLACE FUNCTION audit.trg_log_request_history()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO audit.request_history (
        request_id,
        old_status,
        new_status,
        old_closed_date,
        new_closed_date,
        batch_id
    )
    VALUES (
        NEW.request_id,
        OLD.status,
        NEW.status,
        OLD.closed_date,
        NEW.closed_date,
        NEW.batch_id
    );

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_service_request_history ON core.service_request;

CREATE TRIGGER trg_service_request_history
AFTER UPDATE ON core.service_request
FOR EACH ROW
WHEN (
    OLD.status IS DISTINCT FROM NEW.status
    OR OLD.closed_date IS DISTINCT FROM NEW.closed_date
)
EXECUTE FUNCTION audit.trg_log_request_history();


CREATE OR REPLACE PROCEDURE core.load_incremental(
    IN    p_batch_id TEXT,
    INOUT p_inserted BIGINT DEFAULT 0,
    INOUT p_updated  BIGINT DEFAULT 0
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_run_id      BIGINT;
    v_rows_read   BIGINT := 0;
    v_unchanged   BIGINT := 0;
BEGIN
    -- Log start in audit.pipeline_run
    INSERT INTO audit.pipeline_run (
        batch_id, step, mode, status, started_at
    )
    VALUES (
        p_batch_id, 'load_core', 'INCREMENTAL', 'RUNNING', clock_timestamp()
    )
    RETURNING run_id INTO v_run_id;

    -- Count loadable rows in this batch
    SELECT COUNT(*)
    INTO v_rows_read
    FROM staging.stg_311_clean
    WHERE batch_id = p_batch_id
      AND is_loadable IS TRUE;

    -- 1. Dimension: core.agency
    INSERT INTO core.agency (agency_code, agency_name)
    SELECT DISTINCT
        LEFT(TRIM(s.agency_code), 20)::VARCHAR(20),
        s.agency_name
    FROM staging.stg_311_clean s
    WHERE s.batch_id = p_batch_id
      AND s.is_loadable IS TRUE
      AND s.agency_code IS NOT NULL
    ON CONFLICT (agency_code) DO UPDATE
    SET agency_name = EXCLUDED.agency_name
    WHERE core.agency.agency_name IS DISTINCT FROM EXCLUDED.agency_name;

    -- 2. Dimension: core.complaint_type (NULL-safe)
    INSERT INTO core.complaint_type (complaint_type, descriptor)
    SELECT DISTINCT
        s.complaint_type,
        s.descriptor
    FROM staging.stg_311_clean s
    WHERE s.batch_id = p_batch_id
      AND s.is_loadable IS TRUE
      AND NOT EXISTS (
          SELECT 1
          FROM core.complaint_type ct
          WHERE ct.complaint_type IS NOT DISTINCT FROM s.complaint_type
            AND ct.descriptor     IS NOT DISTINCT FROM s.descriptor
      );

    -- 3. Dimension: core.location (NULL-safe)
    INSERT INTO core.location (incident_zip, borough)
    SELECT DISTINCT
        s.incident_zip,
        s.borough
    FROM staging.stg_311_clean s
    WHERE s.batch_id = p_batch_id
      AND s.is_loadable IS TRUE
      AND NOT EXISTS (
          SELECT 1
          FROM core.location l
          WHERE l.incident_zip IS NOT DISTINCT FROM s.incident_zip
            AND l.borough      IS NOT DISTINCT FROM s.borough
      );

    -- 4. Fact: core.service_request (upsert only when data actually changed)
    WITH upserted AS (
        INSERT INTO core.service_request (
            request_id,
            created_date,
            closed_date,
            due_date,
            status,
            channel,
            resolution_description,
            latitude,
            longitude,
            agency_code,
            complaint_type_id,
            location_id,
            batch_id,
            loaded_at,
            updated_at,
            dq_warnings
        )
        SELECT DISTINCT ON (s.request_id)
            s.request_id,
            s.created_date,
            s.closed_date,
            s.due_date,
            LEFT(TRIM(s.status), 30)::VARCHAR(30),
            LEFT(TRIM(s.channel), 20)::VARCHAR(20),
            s.resolution_description,
            s.latitude,
            s.longitude,
            LEFT(TRIM(s.agency_code), 20)::VARCHAR(20),
            ct.complaint_type_id,
            l.location_id,
            s.batch_id,
            clock_timestamp(),
            clock_timestamp(),
            s.dq_warnings
        FROM staging.stg_311_clean s
        LEFT JOIN core.complaint_type ct
            ON ct.complaint_type IS NOT DISTINCT FROM s.complaint_type
           AND ct.descriptor     IS NOT DISTINCT FROM s.descriptor
        LEFT JOIN core.location l
            ON l.incident_zip IS NOT DISTINCT FROM s.incident_zip
           AND l.borough      IS NOT DISTINCT FROM s.borough
        WHERE s.batch_id = p_batch_id
          AND s.is_loadable IS TRUE
        ORDER BY s.request_id, s.row_num DESC
        ON CONFLICT (request_id) DO UPDATE
        SET
            created_date           = EXCLUDED.created_date,
            closed_date            = EXCLUDED.closed_date,
            due_date               = EXCLUDED.due_date,
            status                 = EXCLUDED.status,
            channel                = EXCLUDED.channel,
            resolution_description = EXCLUDED.resolution_description,
            latitude               = EXCLUDED.latitude,
            longitude              = EXCLUDED.longitude,
            agency_code            = EXCLUDED.agency_code,
            complaint_type_id      = EXCLUDED.complaint_type_id,
            location_id            = EXCLUDED.location_id,
            batch_id               = EXCLUDED.batch_id,
            updated_at             = clock_timestamp(),
            dq_warnings            = EXCLUDED.dq_warnings
        WHERE (
            core.service_request.created_date,
            core.service_request.closed_date,
            core.service_request.due_date,
            core.service_request.status,
            core.service_request.channel,
            core.service_request.resolution_description,
            core.service_request.latitude,
            core.service_request.longitude,
            core.service_request.agency_code,
            core.service_request.complaint_type_id,
            core.service_request.location_id,
            core.service_request.dq_warnings
        ) IS DISTINCT FROM (
            EXCLUDED.created_date,
            EXCLUDED.closed_date,
            EXCLUDED.due_date,
            EXCLUDED.status,
            EXCLUDED.channel,
            EXCLUDED.resolution_description,
            EXCLUDED.latitude,
            EXCLUDED.longitude,
            EXCLUDED.agency_code,
            EXCLUDED.complaint_type_id,
            EXCLUDED.location_id,
            EXCLUDED.dq_warnings
        )
        RETURNING (xmax = 0) AS is_inserted
    )
    SELECT
        COUNT(*) FILTER (WHERE is_inserted),
        COUNT(*) FILTER (WHERE NOT is_inserted)
    INTO p_inserted, p_updated
    FROM upserted;

    v_unchanged := GREATEST(v_rows_read - p_inserted - p_updated, 0);

    UPDATE audit.pipeline_run
    SET
        status         = 'SUCCESS',
        rows_read      = v_rows_read,
        rows_inserted  = p_inserted,
        rows_updated   = p_updated,
        rows_unchanged = v_unchanged,
        ended_at       = clock_timestamp()
    WHERE run_id = v_run_id;

EXCEPTION WHEN OTHERS THEN
    UPDATE audit.pipeline_run
    SET
        status        = 'FAILED',
        error_message = SQLERRM,
        ended_at      = clock_timestamp()
    WHERE run_id = v_run_id;
    RAISE;
END;
$$;


CREATE OR REPLACE PROCEDURE core.load_full(p_batch_id TEXT)
LANGUAGE plpgsql
AS $$
DECLARE
    v_run_id      BIGINT;
    v_rows_read   BIGINT := 0;
    v_inserted    BIGINT := 0;
BEGIN
    -- Log start and commit immediately so the RUNNING row survives if anything fails
    INSERT INTO audit.pipeline_run (
        batch_id, step, mode, status, started_at
    )
    VALUES (
        p_batch_id, 'load_core', 'FULL', 'RUNNING', clock_timestamp()
    )
    RETURNING run_id INTO v_run_id;
    COMMIT;

    -- Inner block acts as a savepoint: failure rolls back TRUNCATE + partial inserts
    BEGIN
        SELECT COUNT(*)
        INTO v_rows_read
        FROM staging.stg_311_clean
        WHERE batch_id = p_batch_id
          AND is_loadable IS TRUE;

        -- 1. Dimension: core.agency
        INSERT INTO core.agency (agency_code, agency_name)
        SELECT DISTINCT
            LEFT(TRIM(s.agency_code), 20)::VARCHAR(20),
            s.agency_name
        FROM staging.stg_311_clean s
        WHERE s.batch_id = p_batch_id
          AND s.is_loadable IS TRUE
          AND s.agency_code IS NOT NULL
        ON CONFLICT (agency_code) DO UPDATE
        SET agency_name = EXCLUDED.agency_name
        WHERE core.agency.agency_name IS DISTINCT FROM EXCLUDED.agency_name;

        -- 2. Dimension: core.complaint_type
        INSERT INTO core.complaint_type (complaint_type, descriptor)
        SELECT DISTINCT
            s.complaint_type,
            s.descriptor
        FROM staging.stg_311_clean s
        WHERE s.batch_id = p_batch_id
          AND s.is_loadable IS TRUE
          AND NOT EXISTS (
              SELECT 1
              FROM core.complaint_type ct
              WHERE ct.complaint_type IS NOT DISTINCT FROM s.complaint_type
                AND ct.descriptor     IS NOT DISTINCT FROM s.descriptor
          );

        -- 3. Dimension: core.location
        INSERT INTO core.location (incident_zip, borough)
        SELECT DISTINCT
            s.incident_zip,
            s.borough
        FROM staging.stg_311_clean s
        WHERE s.batch_id = p_batch_id
          AND s.is_loadable IS TRUE
          AND NOT EXISTS (
              SELECT 1
              FROM core.location l
              WHERE l.incident_zip IS NOT DISTINCT FROM s.incident_zip
                AND l.borough      IS NOT DISTINCT FROM s.borough
          );

        -- 4. Transactional TRUNCATE + full reload of fact table
        TRUNCATE TABLE core.service_request;

        INSERT INTO core.service_request (
            request_id,
            created_date,
            closed_date,
            due_date,
            status,
            channel,
            resolution_description,
            latitude,
            longitude,
            agency_code,
            complaint_type_id,
            location_id,
            batch_id,
            loaded_at,
            updated_at,
            dq_warnings
        )
        SELECT DISTINCT ON (s.request_id)
            s.request_id,
            s.created_date,
            s.closed_date,
            s.due_date,
            LEFT(TRIM(s.status), 30)::VARCHAR(30),
            LEFT(TRIM(s.channel), 20)::VARCHAR(20),
            s.resolution_description,
            s.latitude,
            s.longitude,
            LEFT(TRIM(s.agency_code), 20)::VARCHAR(20),
            ct.complaint_type_id,
            l.location_id,
            s.batch_id,
            clock_timestamp(),
            clock_timestamp(),
            s.dq_warnings
        FROM staging.stg_311_clean s
        LEFT JOIN core.complaint_type ct
            ON ct.complaint_type IS NOT DISTINCT FROM s.complaint_type
           AND ct.descriptor     IS NOT DISTINCT FROM s.descriptor
        LEFT JOIN core.location l
            ON l.incident_zip IS NOT DISTINCT FROM s.incident_zip
           AND l.borough      IS NOT DISTINCT FROM s.borough
        WHERE s.batch_id = p_batch_id
          AND s.is_loadable IS TRUE
        ORDER BY s.request_id, s.row_num DESC;

        GET DIAGNOSTICS v_inserted = ROW_COUNT;

        UPDATE audit.pipeline_run
        SET
            status         = 'SUCCESS',
            rows_read      = v_rows_read,
            rows_inserted  = v_inserted,
            rows_updated   = 0,
            rows_unchanged = 0,
            ended_at       = clock_timestamp()
        WHERE run_id = v_run_id;

        COMMIT;

    EXCEPTION WHEN OTHERS THEN
        -- Subtransaction already rolled back core.service_request; persist FAILED log
        UPDATE audit.pipeline_run
        SET
            status        = 'FAILED',
            rows_read     = v_rows_read,
            rows_inserted = 0,
            rows_updated  = 0,
            error_message = SQLERRM,
            ended_at      = clock_timestamp()
        WHERE run_id = v_run_id;

        COMMIT;
        RAISE; -- Re-raise so Airflow marks the task as failed
    END;
END;
$$;

