-- =====================================================================
-- 02_quality_checks.sql  —  QUALITY RULES + quality.run_checks
-- Workshop #02

-- What it contains
--   1. The 19 quality rules, inserted as DATA into quality.rule
--   2. Two small helper functions (safe date / number reading)
--   3. quality.run_checks(batch_id)  — fix, check, judge, reject, gate
--   4. Two reporting views: quality.v_fixes and quality.v_rule_hits

-- Rule codes = dimension letter + 2 digits:
--   A Accuracy · C Completeness · K Consistency · V Validity · U Uniqueness · T Timeliness
-- Severity:
--   FIX     the value is repaired, the row continues (nothing is rejected)
--   ERROR   the row is refused: copied to quality.rejected, never loaded
--   WARNING the row is loaded and flagged in dq_warnings (the core CHECK
--           constraints document these exceptions)


-- 1. THE 19 RULES (data, not code: change a description with an UPDATE)

INSERT INTO quality.rule (rule_code, dimension, severity, description, action, enforced_in) VALUES
-- Completeness ------------------------------------------------------
('C01','Completeness','ERROR',  'unique_key is present',
        'Reject the row',                                      'run_checks; PK core.service_request.request_id'),
('C02','Completeness','ERROR',  'created_date is present',
        'Reject the row',                                      'run_checks; NOT NULL core.service_request.created_date'),
('C03','Completeness','ERROR',  'agency code is present',
        'Reject the row',                                      'run_checks; NOT NULL + FK core.service_request.agency_code'),
('C04','Completeness','ERROR',  'complaint_type is present (not blank)',
        'Reject the row',                                      'run_checks; NOT NULL core.complaint_type.complaint_type'),
('C05','Completeness','FIX',    'descriptor and agency_name are present',
        'descriptor -> ''Unspecified''; agency_name -> name already in core.agency, else the agency code',
                                                               'run_checks; NOT NULL core.complaint_type.descriptor and core.agency.agency_name'),
-- Validity ----------------------------------------------------------
('V01','Validity',    'ERROR',  'unique_key is a whole number (digits only)',
        'Reject the row',                                      'run_checks; type BIGINT of core.service_request.request_id'),
('V02','Validity',    'ERROR',  'created_date is a readable date (ISO or MM/DD/YYYY hh:mm:ss AM/PM)',
        'Reject the row',                                      'run_checks; type TIMESTAMP of core.service_request.created_date'),
('V03','Validity',    'FIX',    'agency code, status and channel are written in one standard form',
        'Trim spaces; agency and channel in UPPER case; status with a capital first letter (CLOSED -> Closed); blank status -> empty',
                                                               'run_checks; CHECK chk_status_not_blank'),
('V04','Validity',    'FIX',    'borough is one of the 5 boroughs',
        'Trim and upper-case; any other value (typo, blank) -> ''Unspecified''',
                                                               'run_checks; domain core.borough_name'),
('V05','Validity',    'FIX',    'incident_zip has 5 digits',
        'ZIP+4 (11373-0042) -> first 5 digits; any other value -> ''Unknown''',
                                                               'run_checks; domain core.zip_code'),
('V06','Validity',    'ERROR',  'text fits its column in core: status <= 30, channel <= 20, agency code <= 20 characters',
        'Reject the row',                                      'run_checks; VARCHAR(30) status, VARCHAR(20) channel and agency_code'),
('V07','Validity',    'FIX',    'closed_date and due_date are readable dates',
        'US format is converted to a timestamp; an unreadable value becomes empty (K02 then warns if the request is Closed)',
                                                               'run_checks; type TIMESTAMP'),
-- Accuracy ----------------------------------------------------------
('A01','Accuracy',    'FIX',    'latitude and longitude are numbers inside New York City (40.4..41.0 / -74.3..-73.6)',
        'Both coordinates are emptied; the request is kept',   'run_checks; domains core.nyc_latitude / core.nyc_longitude'),
-- Consistency -------------------------------------------------------
('K01','Consistency', 'WARNING','closed_date is not before created_date',
        'Keep the row, add K01 to dq_warnings',                'run_checks; CHECK chk_closed_after_created (exception K01)'),
('K02','Consistency', 'WARNING','a request with status Closed has a closed_date',
        'Keep the row, add K02 to dq_warnings',                'run_checks; CHECK chk_closed_has_date (exception K02)'),
-- Uniqueness --------------------------------------------------------
('U01','Uniqueness',  'ERROR',  'unique_key appears once per batch',
        'Keep the LAST valid copy (highest row_num); reject the older copies',
                                                               'run_checks (is_duplicate); PK core.service_request'),
-- Timeliness --------------------------------------------------------
('T01','Timeliness',  'ERROR',  'created_date is not before quality.config.min_created_date',
        'Reject the row',                                      'run_checks; quality.config'),
('T02','Timeliness',  'ERROR',  'batch gate: rows breaking an ERROR rule are at most quality.config.max_error_pct % of the batch',
        'Refuse the WHOLE batch: audit FAILED, error raised, stg_311_clean emptied, rejected rows kept as evidence',
                                                               'run_checks (batch gate); quality.config'),
('T03','Timeliness',  'ERROR',  'created_date is not in the future',
        'Reject the row',                                      'run_checks')
ON CONFLICT (rule_code) DO UPDATE
   SET dimension   = EXCLUDED.dimension,
       severity    = EXCLUDED.severity,
       description = EXCLUDED.description,
       action      = EXCLUDED.action,
       enforced_in = EXCLUDED.enforced_in;


-- =====================================================================
-- 2. HELPERS: read text safely (never raise an error on bad text)
-- =====================================================================

-- Text -> TIMESTAMP, or NULL when unreadable.
-- Accepted: 2024-03-01T01:00:00.000  |  2024-03-01 01:00:00  |  2024-03-01
--           03/02/2024 02:00:00 AM   (US format)
CREATE OR REPLACE FUNCTION quality.to_ts(p TEXT)
RETURNS TIMESTAMP
LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE
AS $body$
DECLARE
    m TEXT[];
BEGIN
    p := btrim(p);
    IF p IS NULL OR p = '' THEN
        RETURN NULL;
    END IF;

    m := regexp_match(p, '^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}(?:\.\d+)?))?)?$');
    IF m IS NOT NULL THEN
        RETURN make_timestamp(m[1]::int, m[2]::int, m[3]::int,
                              COALESCE(m[4], '0')::int, COALESCE(m[5], '0')::int,
                              COALESCE(m[6], '0')::double precision);
    END IF;

    m := regexp_match(p, '^(\d{2})/(\d{2})/(\d{4}) (\d{2}):(\d{2}):(\d{2}) ([AaPp][Mm])$');
    IF m IS NOT NULL THEN
        RETURN make_timestamp(m[3]::int, m[1]::int, m[2]::int,
                              (m[4]::int % 12) + CASE WHEN upper(m[7]) = 'PM' THEN 12 ELSE 0 END,
                              m[5]::int, m[6]::int);
    END IF;

    RETURN NULL;                       -- unknown format, e.g. 'not a date', '##########'
EXCEPTION WHEN OTHERS THEN
    RETURN NULL;                       -- right format, impossible value (month 13, day 31 of Feb...)
END $body$;

-- Text -> NUMERIC, or NULL when it is not a plain decimal number.
CREATE OR REPLACE FUNCTION quality.to_num(p TEXT)
RETURNS NUMERIC
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $body$
    SELECT CASE WHEN btrim(p) ~ '^-?\d+(\.\d+)?$' THEN btrim(p)::numeric END
$body$;

COMMENT ON FUNCTION quality.to_ts(TEXT)  IS 'Reads ISO or US-format dates from text; NULL when unreadable. Used by run_checks (rules V02, V07).';
COMMENT ON FUNCTION quality.to_num(TEXT) IS 'Reads a decimal number from text; NULL when not a number. Used by run_checks (rule A01).';

GRANT EXECUTE ON FUNCTION quality.to_ts(TEXT), quality.to_num(TEXT) TO pipeline_role;

-- =====================================================================
-- 3. quality.run_checks(batch_id)
--
-- Reads staging.stg_311 (text) for ONE batch and, in set-based statements:
--   a) fixes and types every row           -> staging.stg_311_clean
--   b) flags ERRORS / WARNINGS per row     -> dq_errors / dq_warnings
--   c) flags older duplicate copies        -> is_duplicate  (rule U01)
--   d) copies every refused row            -> quality.rejected (one line per broken rule)
--   e) applies the batch gate (T02)        -> refuses the whole batch if too bad
--   f) writes its own line in audit.pipeline_run (RUNNING -> SUCCESS / FAILED)
--
-- Idempotent: the previous result of the same batch is replaced.
-- Counts written to audit.pipeline_run:
--   rows_read     = rows of the batch in staging
--   rows_rejected = rows NOT loadable (error rows + older duplicates)
--   rows_warning  = loadable rows carrying a warning
--   => rows_read = loadable rows + rows_rejected   (the reconciliation)
-- =====================================================================
CREATE OR REPLACE PROCEDURE quality.run_checks(p_batch_id TEXT)
LANGUAGE plpgsql AS $body$
DECLARE
    v_run_id    INTEGER;
    v_err       TEXT;                 -- set when something went wrong
    v_total     INTEGER;
    v_err_rows  INTEGER;              -- rows with at least one ERROR rule (gate numerator)
    v_dup_rows  INTEGER;
    v_rejected  INTEGER;
    v_warn_rows INTEGER;
    v_pct       NUMERIC;
    v_max_pct   NUMERIC;
    v_min_date  DATE;
    v_rec       RECORD;
BEGIN
    -- ---- audit: RUNNING is written and COMMITTED first ------------------
    INSERT INTO audit.pipeline_run (batch_id, step, status)
    VALUES (p_batch_id, 'run_checks', 'RUNNING')
    RETURNING run_id INTO v_run_id;
    COMMIT;                           -- the line survives whatever happens below

    -- ---- the work: all or nothing (an error inside undoes everything) ---
    BEGIN
        SELECT COALESCE((SELECT value::numeric FROM quality.config WHERE key = 'max_error_pct'), 10),
               COALESCE((SELECT value::date    FROM quality.config WHERE key = 'min_created_date'), DATE '2010-01-01')
          INTO v_max_pct, v_min_date;

        -- idempotence: forget any previous verdict of this batch
        DELETE FROM quality.rejected        WHERE batch_id = p_batch_id;
        DELETE FROM staging.stg_311_clean   WHERE batch_id = p_batch_id;

        -- ============ a, b, c : FIX + type + judge every row =============
        INSERT INTO staging.stg_311_clean
              (row_num, batch_id, request_id, created_date, closed_date, due_date,
               status, channel, resolution_description, latitude, longitude,
               agency_code, agency_name, complaint_type, descriptor,
               incident_zip, borough, dq_errors, dq_warnings, is_duplicate)
        WITH
        raw_rows AS (                                   -- stage 1: the file as received, blanks -> NULL
            SELECT s.row_num, s.batch_id,
                   NULLIF(btrim(s.unique_key), '')              AS key_txt,
                   NULLIF(btrim(s.created_date), '')            AS created_txt,
                   NULLIF(btrim(s.closed_date), '')             AS closed_txt,
                   NULLIF(btrim(s.due_date), '')                AS due_txt,
                   NULLIF(upper(btrim(s.agency)), '')           AS agency_txt,
                   NULLIF(btrim(s.agency_name), '')             AS agency_name_txt,
                   NULLIF(btrim(s.complaint_type), '')          AS ctype_txt,
                   NULLIF(btrim(s.descriptor), '')              AS descr_txt,
                   NULLIF(initcap(btrim(s.status)), '')         AS status_txt,
                   s.resolution_description,
                   btrim(s.incident_zip)                        AS zip_txt,
                   upper(btrim(s.borough))                      AS borough_txt,
                   NULLIF(btrim(s.latitude), '')                AS lat_txt,
                   NULLIF(btrim(s.longitude), '')               AS lon_txt,
                   NULLIF(upper(btrim(s.open_data_channel_type)), '') AS channel_txt
            FROM staging.stg_311 s
            WHERE s.batch_id = p_batch_id
        ),
        typed_rows AS (                                 -- stage 2: types + FIX rules (C05, V03, V04, V05, V07, A01)
            SELECT r.*,
                   CASE WHEN r.key_txt ~ '^\d{1,18}$' THEN r.key_txt::bigint END     AS request_id,
                   quality.to_ts(r.created_txt)                                      AS created_ts,
                   quality.to_ts(r.closed_txt)                                       AS closed_ts,
                   quality.to_ts(r.due_txt)                                          AS due_ts,
                   COALESCE(r.descr_txt, 'Unspecified')                              AS descriptor_fixed,          -- C05
                   COALESCE(r.agency_name_txt,
                            (SELECT a.agency_name FROM core.agency a WHERE a.agency_code = r.agency_txt),
                            r.agency_txt)                                            AS agency_name_fixed,         -- C05
                   CASE WHEN r.borough_txt IN ('MANHATTAN','BROOKLYN','QUEENS','BRONX','STATEN ISLAND')
                        THEN r.borough_txt ELSE 'Unspecified' END                    AS borough_fixed,             -- V04
                   CASE WHEN r.zip_txt ~ '^\d{5}$'        THEN r.zip_txt
                        WHEN r.zip_txt ~ '^\d{5}-\d{4}$'  THEN left(r.zip_txt, 5)
                        ELSE 'Unknown' END                                           AS zip_fixed,                 -- V05
                   quality.to_num(r.lat_txt)                                         AS lat_n,
                   quality.to_num(r.lon_txt)                                         AS lon_n
            FROM raw_rows r
        ),
        located_rows AS (                               -- stage 3: A01, coordinates both valid or both empty
            SELECT t.*,
                   (t.lat_n BETWEEN 40.4 AND 41.0 AND t.lon_n BETWEEN -74.3 AND -73.6) AS coords_ok
            FROM typed_rows t
        ),
        flagged_rows AS (                               -- stage 4: ERROR and WARNING rules
            SELECT l.*,
                   array_remove(ARRAY[
                       CASE WHEN l.key_txt IS NULL                                   THEN 'C01' END,
                       CASE WHEN l.key_txt IS NOT NULL AND l.request_id IS NULL      THEN 'V01' END,
                       CASE WHEN l.created_txt IS NULL                               THEN 'C02' END,
                       CASE WHEN l.created_txt IS NOT NULL AND l.created_ts IS NULL  THEN 'V02' END,
                       CASE WHEN l.created_ts < v_min_date                           THEN 'T01' END,
                       CASE WHEN l.created_ts > localtimestamp                       THEN 'T03' END,
                       CASE WHEN l.agency_txt IS NULL                                THEN 'C03' END,
                       CASE WHEN l.ctype_txt  IS NULL                                THEN 'C04' END,
                       CASE WHEN length(l.status_txt) > 30 OR length(l.channel_txt) > 20
                                 OR length(l.agency_txt) > 20                        THEN 'V06' END
                   ]::text[], NULL) AS errs,
                   array_remove(ARRAY[
                       CASE WHEN l.closed_ts < l.created_ts                          THEN 'K01' END,
                       CASE WHEN l.status_txt = 'Closed' AND l.closed_ts IS NULL     THEN 'K02' END
                   ]::text[], NULL) AS warns
            FROM located_rows l
        ),
        ranked_rows AS (                                -- stage 5: U01, last valid copy of a key wins
            SELECT f.*,
                   CASE WHEN cardinality(f.errs) = 0 AND f.request_id IS NOT NULL
                        THEN row_number() OVER (PARTITION BY f.request_id, (cardinality(f.errs) = 0)
                                                ORDER BY f.row_num DESC)
                   END AS copy_rank
            FROM flagged_rows f
        )
        SELECT k.row_num, k.batch_id, k.request_id, k.created_ts, k.closed_ts, k.due_ts,
               k.status_txt, k.channel_txt, k.resolution_description,
               CASE WHEN k.coords_ok THEN k.lat_n END,
               CASE WHEN k.coords_ok THEN k.lon_n END,
               k.agency_txt, k.agency_name_fixed, k.ctype_txt, k.descriptor_fixed,
               k.zip_fixed, k.borough_fixed,
               k.errs, k.warns,
               COALESCE(k.copy_rank > 1, FALSE)
        FROM ranked_rows k;

        -- ============ d : every refused row, one line per broken rule ====
        INSERT INTO quality.rejected (batch_id, row_num, raw_request_id, rule_code, reason, raw_row)
        SELECT c.batch_id, c.row_num, s.unique_key, e.rule_code,
               CASE e.rule_code
                   WHEN 'C01' THEN 'unique_key is empty'
                   WHEN 'V01' THEN format('unique_key "%s" is not a whole number', s.unique_key)
                   WHEN 'C02' THEN 'created_date is empty'
                   WHEN 'V02' THEN format('created_date "%s" is not a readable date', s.created_date)
                   WHEN 'T01' THEN format('created_date %s is before the minimum allowed date %s', c.created_date::date, v_min_date)
                   WHEN 'T03' THEN format('created_date %s is in the future', c.created_date)
                   WHEN 'C03' THEN 'agency code is empty'
                   WHEN 'C04' THEN 'complaint_type is empty'
                   WHEN 'V06' THEN CASE
                        WHEN length(c.status) > 30
                             THEN format('status "%s" has %s characters; the maximum is 30', c.status, length(c.status))
                        WHEN length(c.channel) > 20
                             THEN format('channel "%s" has %s characters; the maximum is 20', c.channel, length(c.channel))
                        ELSE format('agency code "%s" has %s characters; the maximum is 20', c.agency_code, length(c.agency_code))
                        END
               END,
               to_jsonb(s) - 'row_num' - 'batch_id' - 'loaded_at'
        FROM staging.stg_311_clean c
        JOIN staging.stg_311 s USING (row_num)
        CROSS JOIN LATERAL unnest(c.dq_errors) AS e(rule_code)
        WHERE c.batch_id = p_batch_id
        UNION ALL
        SELECT d.batch_id, d.row_num, s.unique_key, 'U01',
               format('unique_key %s appears more than once in the batch; this older copy (row_num %s) was replaced by row_num %s',
                      d.request_id, d.row_num, k.keep_row),
               to_jsonb(s) - 'row_num' - 'batch_id' - 'loaded_at'
        FROM staging.stg_311_clean d
        JOIN staging.stg_311 s USING (row_num)
        CROSS JOIN LATERAL (SELECT max(w.row_num) AS keep_row
                            FROM staging.stg_311_clean w
                            WHERE w.batch_id = d.batch_id AND w.request_id = d.request_id
                              AND NOT w.is_duplicate AND cardinality(w.dq_errors) = 0) k
        WHERE d.batch_id = p_batch_id AND d.is_duplicate;

        -- ============ counts for the audit line and the gate =============
        SELECT count(*),
               count(*) FILTER (WHERE cardinality(dq_errors) > 0),
               count(*) FILTER (WHERE is_duplicate),
               count(*) FILTER (WHERE NOT is_loadable),
               count(*) FILTER (WHERE is_loadable AND cardinality(dq_warnings) > 0)
          INTO v_total, v_err_rows, v_dup_rows, v_rejected, v_warn_rows
          FROM staging.stg_311_clean
         WHERE batch_id = p_batch_id;

        IF v_total = 0 THEN
            RAISE EXCEPTION 'no rows found in staging.stg_311 for batch "%"', p_batch_id;
        END IF;
        v_pct := round(100.0 * v_err_rows / v_total, 2);

        -- readable summary (pgAdmin "Messages" tab, Airflow log)
        RAISE NOTICE 'run_checks(%): % rows read | % rejected (% error rows + % older duplicates) | % loadable with a warning | error rate % %% (limit % %%)',
                     p_batch_id, v_total, v_rejected, v_err_rows, v_dup_rows, v_warn_rows, v_pct, v_max_pct;
        FOR v_rec IN SELECT rule_code, outcome, rows FROM quality.v_rule_hits
                      WHERE batch_id = p_batch_id ORDER BY rule_code, outcome LOOP
            RAISE NOTICE '   % %: % row(s)', v_rec.rule_code, v_rec.outcome, v_rec.rows;
        END LOOP;
    EXCEPTION WHEN OTHERS THEN
        v_err := SQLERRM;             -- everything done inside this block is undone
    END;

    -- ---- e : the batch gate (rule T02) -----------------------------------
    IF v_err IS NULL AND v_pct > v_max_pct THEN
        DELETE FROM staging.stg_311_clean WHERE batch_id = p_batch_id;   -- nothing can be loaded
        v_err := format('Batch %s refused (rule T02): %s of %s rows (%s %%) break an ERROR rule; the limit is %s %%. See quality.rejected.',
                        p_batch_id, v_err_rows, v_total, v_pct, v_max_pct);
    END IF;

    -- ---- f : the audit line ----------------------------------------------
    IF v_err IS NOT NULL THEN
        UPDATE audit.pipeline_run
           SET status = 'FAILED', ended_at = clock_timestamp(),
               rows_read = v_total, rows_rejected = v_rejected, rows_warning = v_warn_rows,
               error_message = v_err
         WHERE run_id = v_run_id;
        COMMIT;                       -- the FAILED line survives the error below
        RAISE EXCEPTION '%', v_err;   -- Airflow turns red
    END IF;

    UPDATE audit.pipeline_run
       SET status = 'SUCCESS', ended_at = clock_timestamp(),
           rows_read = v_total, rows_rejected = v_rejected, rows_warning = v_warn_rows
     WHERE run_id = v_run_id;
END $body$;

COMMENT ON PROCEDURE quality.run_checks(TEXT) IS
 'Fix, check and judge the staging rows of a batch; fill stg_311_clean and quality.rejected; refuse the batch above max_error_pct (T02). Call with autocommit ON. Owner: Member 3.';


-- =====================================================================
-- 4. REPORTING VIEWS (evidence for the report and the demo)
-- =====================================================================

-- Every repair made on a LOADABLE row: what came in, what went to core.
CREATE OR REPLACE VIEW quality.v_fixes AS
SELECT c.batch_id, c.row_num, f.rule_code, f.field, f.raw_value, f.fixed_value
FROM staging.stg_311_clean c
JOIN staging.stg_311 s USING (row_num)
CROSS JOIN LATERAL (VALUES
    ('C05', 'descriptor',   s.descriptor,              c.descriptor,
        NULLIF(btrim(s.descriptor), '') IS NULL),
    ('C05', 'agency_name',  s.agency_name,             c.agency_name,
        NULLIF(btrim(s.agency_name), '') IS NULL),
    ('V03', 'agency',       s.agency,                  c.agency_code,
        s.agency IS DISTINCT FROM c.agency_code),
    ('V03', 'status',       s.status,                  c.status,
        s.status IS DISTINCT FROM c.status),
    ('V03', 'channel',      s.open_data_channel_type,  c.channel,
        s.open_data_channel_type IS DISTINCT FROM c.channel),
    ('V04', 'borough',      s.borough,                 c.borough,
        s.borough IS DISTINCT FROM c.borough),
    ('V05', 'incident_zip', s.incident_zip,            c.incident_zip,
        s.incident_zip IS DISTINCT FROM c.incident_zip),
    ('V07', 'created_date', s.created_date,            c.created_date::text,
        s.created_date ~ '^\s*\d{2}/\d{2}/\d{4}'),
    ('V07', 'closed_date',  s.closed_date,             c.closed_date::text,
        s.closed_date ~ '^\s*\d{2}/\d{2}/\d{4}' OR (NULLIF(btrim(s.closed_date), '') IS NOT NULL AND c.closed_date IS NULL)),
    ('V07', 'due_date',     s.due_date,                c.due_date::text,
        s.due_date ~ '^\s*\d{2}/\d{2}/\d{4}'    OR (NULLIF(btrim(s.due_date), '')    IS NOT NULL AND c.due_date    IS NULL)),
    ('A01', 'latitude/longitude', concat_ws(' / ', s.latitude, s.longitude), NULL,
        (NULLIF(btrim(s.latitude), '') IS NOT NULL OR NULLIF(btrim(s.longitude), '') IS NOT NULL)
        AND c.latitude IS NULL)
) AS f(rule_code, field, raw_value, fixed_value, applies)
WHERE c.is_loadable AND f.applies;

-- One line per batch, rule and outcome (rejected / warning / fixed).
CREATE OR REPLACE VIEW quality.v_rule_hits AS
SELECT batch_id, rule_code, 'rejected'::text AS outcome, count(*)::int AS rows
  FROM quality.rejected GROUP BY batch_id, rule_code
UNION ALL
SELECT c.batch_id, w.rule_code, 'warning', count(*)::int
  FROM staging.stg_311_clean c CROSS JOIN LATERAL unnest(c.dq_warnings) AS w(rule_code)
 WHERE c.is_loadable GROUP BY c.batch_id, w.rule_code
UNION ALL
SELECT batch_id, rule_code, 'fixed', count(DISTINCT row_num)::int
  FROM quality.v_fixes GROUP BY batch_id, rule_code;

COMMENT ON VIEW quality.v_fixes     IS 'Every repair (rule FIX) made on a loadable row: raw value -> fixed value. Evidence for the quality documentation.';
COMMENT ON VIEW quality.v_rule_hits IS 'How many rows each rule rejected, warned or fixed, per batch.';
