-- Adapted from team proposal. Requires quality/audit objects. All or nothing.
BEGIN;
CREATE OR REPLACE VIEW analytics.v_pipeline_runs AS
SELECT run_id, batch_id, step, mode, status, started_at, ended_at,
       round(EXTRACT(EPOCH FROM (ended_at - started_at))::numeric, 2) AS duration_seconds,
       rows_read, rows_rejected, rows_warning, rows_inserted, rows_updated, rows_unchanged,
       error_message, run_by
FROM audit.pipeline_run;

CREATE OR REPLACE VIEW analytics.v_data_quality_summary AS
WITH hits AS (
    SELECT rule_code, outcome, sum(rows)::int AS rows_affected
    FROM quality.v_rule_hits
    GROUP BY rule_code, outcome
    UNION ALL
    SELECT 'T02', 'batch refused', count(*)::int
    FROM audit.pipeline_run
    WHERE step = 'run_checks' AND status = 'FAILED' AND error_message LIKE '%(rule T02)%'
)
SELECT q.dimension, q.rule_code, q.severity, q.description,
       COALESCE(h.outcome, 'not triggered') AS outcome,
       COALESCE(h.rows_affected, 0)         AS rows_affected
FROM quality.rule q
LEFT JOIN hits h ON h.rule_code = q.rule_code;

CREATE OR REPLACE VIEW analytics.v_rejected_rows AS
SELECT r.batch_id, r.raw_request_id, r.rule_code, q.dimension, r.reason,
       r.raw_row ->> 'created_date' AS raw_created_date,
       r.raw_row ->> 'agency'       AS raw_agency,
       r.rejected_at
FROM quality.rejected r
JOIN quality.rule q ON q.rule_code = r.rule_code;

CREATE OR REPLACE VIEW analytics.v_data_freshness AS
SELECT (SELECT max(ended_at) FROM audit.pipeline_run
         WHERE status = 'SUCCESS' AND step IN ('load_full', 'load_incremental'))  AS last_successful_load,
       (SELECT batch_id FROM audit.pipeline_run
         WHERE status = 'SUCCESS' AND step IN ('load_full', 'load_incremental')
         ORDER BY ended_at DESC LIMIT 1)                                         AS last_batch,
       (SELECT max(created_date) FROM core.service_request)                      AS data_up_to,
       (SELECT count(*) FROM core.service_request)                               AS requests_in_database,
       (SELECT count(*) FROM audit.pipeline_run WHERE status = 'FAILED')         AS failed_steps,
       (SELECT count(*) FROM audit.request_history)                              AS status_changes_tracked;
GRANT USAGE ON SCHEMA analytics TO powerbi_reader;
GRANT SELECT ON analytics.v_pipeline_runs,analytics.v_data_quality_summary,analytics.v_rejected_rows,analytics.v_data_freshness TO powerbi_reader;
COMMIT;
