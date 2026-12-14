-- Run after a successful load if Airflow does not yet call analytics.fn_refresh.
-- The two indexes in script 22 allow concurrent refresh after initial population.
BEGIN;
REFRESH MATERIALIZED VIEW analytics.mv_backlog_aging;
REFRESH MATERIALIZED VIEW analytics.mv_complaint_rank_change;
COMMIT;
