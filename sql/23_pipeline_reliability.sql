-- =====================================================================
-- 23_pipeline_reliability.sql  —  advanced SQL view of Member 4
--
-- One row per pipeline step: how often does it succeed, how long does it take,
-- and is it getting slower? For the dashboard page "Pipeline & data quality".
--
-- Course 01: window functions (LAG, ROW_NUMBER), FILTER, PERCENTILE_CONT
-- Course 03: CTEs
-- Run it as postgres. Safe to run again.
-- =====================================================================
CREATE OR REPLACE VIEW analytics.v_pipeline_reliability AS
WITH finished AS (          -- 1. duration of every finished step
    SELECT run_id, step, batch_id, status, started_at,
           EXTRACT(EPOCH FROM (ended_at - started_at))::numeric AS seconds
    FROM audit.pipeline_run
    WHERE status IN ('SUCCESS', 'FAILED') AND ended_at IS NOT NULL
),
compared AS (               -- 2. each run next to the previous run of the same step
    SELECT f.*,
           seconds - LAG(seconds) OVER (PARTITION BY step ORDER BY run_id) AS change_seconds,
           ROW_NUMBER()           OVER (PARTITION BY step ORDER BY run_id DESC) AS recency
    FROM finished f
)
SELECT step,                -- 3. one summary row per step
       count(*)                                                    AS runs,
       count(*) FILTER (WHERE status = 'FAILED')                   AS failed_runs,
       round(100.0 * count(*) FILTER (WHERE status = 'SUCCESS') / count(*), 1) AS success_pct,
       round(avg(seconds), 3)                                      AS avg_seconds,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY seconds))::numeric, 3) AS median_seconds,
       max(status)         FILTER (WHERE recency = 1)              AS last_status,
       max(batch_id)       FILTER (WHERE recency = 1)              AS last_batch,
       round(max(seconds)        FILTER (WHERE recency = 1), 3)    AS last_seconds,
       round(max(change_seconds) FILTER (WHERE recency = 1), 3)    AS change_vs_previous_run,
       max(started_at)     FILTER (WHERE status = 'FAILED')        AS last_failure_at
FROM compared
GROUP BY step;

COMMENT ON VIEW analytics.v_pipeline_reliability IS
 'One row per pipeline step: success rate, average and median duration, last run compared with the previous one. Owner: Member 4.';
