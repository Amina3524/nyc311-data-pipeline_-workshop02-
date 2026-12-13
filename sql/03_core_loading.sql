-- =====================================================================
-- 03_core_loading.sql  —  LOADING staging -> core          (Member 2)
--
-- What it contains
--   1. core.fn_assert_checked(batch)  the safety check before any load
--   2. core.fn_upsert_batch(batch)    the shared engine: insert or update
--   3. core.load_full(batch)          empty core, then load the batch
--   4. core.load_incremental(batch)   add new requests, update changed ones
--
-- Input : staging.stg_311_clean, rows where is_loadable = true
--         (written by quality.run_checks, Member 3)
-- Output: core.agency, core.complaint_type, core.location, core.service_request
--         + one line per load in audit.pipeline_run
--
-- Courses applied
--   04 PL/pgSQL : functions (RETURNS TABLE), procedures, exceptions, CTEs
--   05 Transactions: atomicity (all or nothing), COMMIT in a procedure,
--                    locks to prevent lost updates, idempotency
--   06 Governance  : lineage (batch_id), audit trail, constraints respected
--
-- Call with autocommit ON (pgAdmin default, Airflow default): a procedure
-- that COMMITs cannot be called inside an outer BEGIN ... COMMIT.
-- Safe to run again (CREATE OR REPLACE).
-- =====================================================================


-- =====================================================================
-- 1. fn_assert_checked: never load a batch that was not checked
-- =====================================================================
-- Looks at the LATEST run_checks line of the batch in audit.pipeline_run:
-- an older SUCCESS followed by a newer FAILED means "not loadable".
CREATE OR REPLACE FUNCTION core.fn_assert_checked(p_batch_id TEXT)
RETURNS VOID
LANGUAGE plpgsql AS $body$
DECLARE
    v_status   TEXT;
    v_loadable INTEGER;
BEGIN
    SELECT status INTO v_status
    FROM audit.pipeline_run
    WHERE batch_id = p_batch_id AND step = 'run_checks'
    ORDER BY run_id DESC
    LIMIT 1;

    IF v_status IS NULL THEN
        RAISE EXCEPTION 'batch "%" was never checked: run quality.run_checks first', p_batch_id;
    ELSIF v_status <> 'SUCCESS' THEN
        RAISE EXCEPTION 'batch "%" cannot be loaded: its last run_checks is %', p_batch_id, v_status;
    END IF;

    SELECT count(*) INTO v_loadable
    FROM staging.stg_311_clean
    WHERE batch_id = p_batch_id AND is_loadable;

    IF v_loadable = 0 THEN
        RAISE EXCEPTION 'batch "%" has no loadable row in staging.stg_311_clean', p_batch_id;
    END IF;
END $body$;

COMMENT ON FUNCTION core.fn_assert_checked(TEXT) IS
 'Raises an error unless the latest run_checks of the batch is SUCCESS and the batch has loadable rows. Owner: Member 2.';


-- =====================================================================
-- 2. fn_upsert_batch: the engine shared by both loads
-- =====================================================================
-- UPSERT = INSERT a row, or UPDATE it if its key already exists.
--   * new request            -> inserted
--   * known request, changed -> updated   (e.g. In Progress -> Closed)
--   * known request, same    -> untouched (counted as unchanged)
-- Running it twice on the same batch changes nothing the 2nd time: idempotent.
CREATE OR REPLACE FUNCTION core.fn_upsert_batch(p_batch_id TEXT)
RETURNS TABLE (rows_read INTEGER, rows_inserted INTEGER, rows_updated INTEGER, rows_unchanged INTEGER)
LANGUAGE plpgsql AS $body$
DECLARE
    v_read     INTEGER;
    v_inserted INTEGER;
    v_updated  INTEGER;
BEGIN
    -- 2a. the 3 dimension tables first (service_request points to them)
    --     ON CONFLICT DO NOTHING: a value already known is simply kept.
    INSERT INTO core.agency (agency_code, agency_name)
    SELECT DISTINCT ON (agency_code) agency_code, agency_name
    FROM staging.stg_311_clean
    WHERE batch_id = p_batch_id AND is_loadable
    ORDER BY agency_code, row_num DESC                 -- the latest name in the file
    ON CONFLICT (agency_code) DO NOTHING;

    INSERT INTO core.complaint_type (complaint_type, descriptor)
    SELECT DISTINCT complaint_type, descriptor
    FROM staging.stg_311_clean
    WHERE batch_id = p_batch_id AND is_loadable
    ON CONFLICT (complaint_type, descriptor) DO NOTHING;

    INSERT INTO core.location (incident_zip, borough)
    SELECT DISTINCT incident_zip, borough
    FROM staging.stg_311_clean
    WHERE batch_id = p_batch_id AND is_loadable
    ON CONFLICT (incident_zip, borough) DO NOTHING;

    -- 2b. the requests: translate text values into the dimension ids, then UPSERT
    WITH src AS (
        SELECT c.request_id, c.created_date, c.closed_date, c.due_date, c.status, c.channel,
               c.resolution_description, c.latitude, c.longitude, c.agency_code,
               ct.complaint_type_id, l.location_id, c.dq_warnings
        FROM staging.stg_311_clean c
        JOIN core.complaint_type ct
             ON ct.complaint_type = c.complaint_type AND ct.descriptor = c.descriptor
        JOIN core.location l
             ON l.incident_zip = c.incident_zip AND l.borough = c.borough
        WHERE c.batch_id = p_batch_id AND c.is_loadable
    ),
    upserted AS (
        INSERT INTO core.service_request AS t (
            request_id, created_date, closed_date, due_date, status, channel,
            resolution_description, latitude, longitude, agency_code,
            complaint_type_id, location_id, batch_id, dq_warnings)
        SELECT request_id, created_date, closed_date, due_date, status, channel,
               resolution_description, latitude, longitude, agency_code,
               complaint_type_id, location_id, p_batch_id, dq_warnings
        FROM src
        ON CONFLICT (request_id) DO UPDATE
           SET created_date           = EXCLUDED.created_date,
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
               batch_id               = EXCLUDED.batch_id,      -- lineage: last file that changed it
               dq_warnings            = EXCLUDED.dq_warnings
         -- update ONLY if something really changed (otherwise: unchanged, untouched)
         WHERE (t.created_date, t.closed_date, t.due_date, t.status, t.channel,
                t.resolution_description, t.latitude, t.longitude, t.agency_code,
                t.complaint_type_id, t.location_id, t.dq_warnings)
               IS DISTINCT FROM
               (EXCLUDED.created_date, EXCLUDED.closed_date, EXCLUDED.due_date, EXCLUDED.status,
                EXCLUDED.channel, EXCLUDED.resolution_description, EXCLUDED.latitude,
                EXCLUDED.longitude, EXCLUDED.agency_code, EXCLUDED.complaint_type_id,
                EXCLUDED.location_id, EXCLUDED.dq_warnings)
        RETURNING (xmax = 0) AS is_insert      -- true = new row, false = updated row
    )
    SELECT count(*) FILTER (WHERE is_insert), count(*) FILTER (WHERE NOT is_insert)
      INTO v_inserted, v_updated
      FROM upserted;

    SELECT count(*) INTO v_read
    FROM staging.stg_311_clean
    WHERE batch_id = p_batch_id AND is_loadable;

    -- every loadable row must have reached core: a missing dimension would silently drop rows
    IF v_read <> (SELECT count(*) FROM core.service_request t
                  JOIN staging.stg_311_clean c ON c.request_id = t.request_id
                  WHERE c.batch_id = p_batch_id AND c.is_loadable) THEN
        RAISE EXCEPTION 'batch "%": some loadable rows did not reach core.service_request', p_batch_id;
    END IF;

    RETURN QUERY SELECT v_read, v_inserted, v_updated, v_read - v_inserted - v_updated;
END $body$;

COMMENT ON FUNCTION core.fn_upsert_batch(TEXT) IS
 'Inserts or updates the loadable rows of a batch into core (dimensions, then requests). Returns read / inserted / updated / unchanged. Owner: Member 2.';


-- =====================================================================
-- 3. load_full: empty core, then load the batch (all or nothing)
-- =====================================================================
CREATE OR REPLACE PROCEDURE core.load_full(p_batch_id TEXT)
LANGUAGE plpgsql AS $body$
DECLARE
    v_run_id INTEGER;
    v_err    TEXT;
    r        RECORD;
BEGIN
    -- audit: RUNNING is written and COMMITTED first, so even a crash leaves a trace
    INSERT INTO audit.pipeline_run (batch_id, step, mode, status)
    VALUES (p_batch_id, 'load_full', 'FULL', 'RUNNING')
    RETURNING run_id INTO v_run_id;
    COMMIT;

    -- the work: a block with EXCEPTION = a sub-transaction.
    -- If anything fails inside, EVERYTHING inside is undone, TRUNCATE included.
    BEGIN
        PERFORM core.fn_assert_checked(p_batch_id);

        -- TRUNCATE takes an exclusive lock: readers wait until the end of the load,
        -- and they never see an empty or half-loaded core.
        TRUNCATE core.service_request, core.location, core.complaint_type, core.agency;

        SELECT * INTO r FROM core.fn_upsert_batch(p_batch_id);
    EXCEPTION WHEN OTHERS THEN
        v_err := SQLERRM;
    END;

    IF v_err IS NOT NULL THEN
        UPDATE audit.pipeline_run
           SET status = 'FAILED', ended_at = clock_timestamp(), error_message = v_err
         WHERE run_id = v_run_id;
        COMMIT;                                   -- the FAILED line survives
        RAISE EXCEPTION 'load_full(%) failed: %', p_batch_id, v_err;   -- Airflow turns red
    END IF;

    UPDATE audit.pipeline_run
       SET status = 'SUCCESS', ended_at = clock_timestamp(),
           rows_read = r.rows_read, rows_inserted = r.rows_inserted,
           rows_updated = r.rows_updated, rows_unchanged = r.rows_unchanged
     WHERE run_id = v_run_id;

    RAISE NOTICE 'load_full(%): % rows read | % inserted | % updated | % unchanged',
                 p_batch_id, r.rows_read, r.rows_inserted, r.rows_updated, r.rows_unchanged;
END $body$;

COMMENT ON PROCEDURE core.load_full(TEXT) IS
 'Empties core and loads the loadable rows of a checked batch, all or nothing. Call with autocommit ON. Owner: Member 2.';


-- =====================================================================
-- 4. load_incremental: add new requests, update changed ones, never delete
-- =====================================================================
CREATE OR REPLACE PROCEDURE core.load_incremental(p_batch_id TEXT)
LANGUAGE plpgsql AS $body$
DECLARE
    v_run_id INTEGER;
    v_err    TEXT;
    r        RECORD;
BEGIN
    INSERT INTO audit.pipeline_run (batch_id, step, mode, status)
    VALUES (p_batch_id, 'load_incremental', 'INCR', 'RUNNING')
    RETURNING run_id INTO v_run_id;
    COMMIT;

    BEGIN
        PERFORM core.fn_assert_checked(p_batch_id);

        -- Course 05, lost update: two loads updating the same requests at the same
        -- time could overwrite each other. This lock mode conflicts with itself, so a
        -- second load WAITS until the first one ends; readers (Power BI) are not blocked.
        LOCK TABLE core.service_request IN SHARE ROW EXCLUSIVE MODE;

        SELECT * INTO r FROM core.fn_upsert_batch(p_batch_id);
    EXCEPTION WHEN OTHERS THEN
        v_err := SQLERRM;
    END;

    IF v_err IS NOT NULL THEN
        UPDATE audit.pipeline_run
           SET status = 'FAILED', ended_at = clock_timestamp(), error_message = v_err
         WHERE run_id = v_run_id;
        COMMIT;
        RAISE EXCEPTION 'load_incremental(%) failed: %', p_batch_id, v_err;
    END IF;

    UPDATE audit.pipeline_run
       SET status = 'SUCCESS', ended_at = clock_timestamp(),
           rows_read = r.rows_read, rows_inserted = r.rows_inserted,
           rows_updated = r.rows_updated, rows_unchanged = r.rows_unchanged
     WHERE run_id = v_run_id;

    RAISE NOTICE 'load_incremental(%): % rows read | % inserted | % updated | % unchanged',
                 p_batch_id, r.rows_read, r.rows_inserted, r.rows_updated, r.rows_unchanged;
END $body$;

COMMENT ON PROCEDURE core.load_incremental(TEXT) IS
 'Inserts new requests and updates changed ones of a checked batch (UPSERT), never deletes. Call with autocommit ON. Owner: Member 2.';


-- =====================================================================
-- Rights: the helpers are called inside the procedures, by the pipeline login
-- =====================================================================
GRANT EXECUTE ON FUNCTION core.fn_assert_checked(TEXT), core.fn_upsert_batch(TEXT) TO pipeline_role;


-- =====================================================================
-- 5. TRIGGERS on core.service_request (governance layer 3, Course 04)
-- A trigger is code the database runs BY ITSELF when a row changes:
-- nobody can forget it, whatever program updates the row.
-- They fire on UPDATE only: an insert is not a "change", and a full load
-- (TRUNCATE + INSERT) is a rebuild, not a change.
-- =====================================================================

-- 5a. BEFORE UPDATE: stamp the time of the change on the row itself.
--     BEFORE = we can still modify NEW (the row about to be written).
CREATE OR REPLACE FUNCTION core.fn_set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql AS $body$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;                       -- the row that will really be written
END $body$;

DROP TRIGGER IF EXISTS trg_sr_updated_at ON core.service_request;
CREATE TRIGGER trg_sr_updated_at
    BEFORE UPDATE ON core.service_request
    FOR EACH ROW
    EXECUTE FUNCTION core.fn_set_updated_at();

-- 5b. AFTER UPDATE: keep the old and new status / closed date in the history.
--     AFTER = the change is done; WHEN = fire only if status or closed_date changed.
CREATE OR REPLACE FUNCTION audit.fn_log_request_change()
RETURNS TRIGGER
LANGUAGE plpgsql AS $body$
BEGIN
    INSERT INTO audit.request_history
          (request_id, old_status, new_status, old_closed, new_closed, batch_id)
    VALUES (NEW.request_id, OLD.status, NEW.status, OLD.closed_date, NEW.closed_date, NEW.batch_id);
    RETURN NULL;                      -- the result of an AFTER trigger is ignored
END $body$;

DROP TRIGGER IF EXISTS trg_sr_history ON core.service_request;
CREATE TRIGGER trg_sr_history
    AFTER UPDATE ON core.service_request
    FOR EACH ROW
    WHEN (OLD.status IS DISTINCT FROM NEW.status
          OR OLD.closed_date IS DISTINCT FROM NEW.closed_date)
    EXECUTE FUNCTION audit.fn_log_request_change();

COMMENT ON FUNCTION core.fn_set_updated_at()      IS 'Trigger: sets updated_at when a request changes. Owner: Member 2.';
COMMENT ON FUNCTION audit.fn_log_request_change() IS 'Trigger: writes old/new status and closed date into audit.request_history. Owner: Member 2.';
