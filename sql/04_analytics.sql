-- =====================================================================
-- 04_analytics.sql  —  EVERYTHING POWER BI READS + analytics.fn_refresh   (Member 2)
--
-- What it contains
--   PART 1. The 17 Workshop 1 views, UNCHANGED (from 2.Databse/views.sql of the
--           Workshop 1 repo), now created in analytics and reading core
--   PART 2. 5 new MATERIALIZED views for the enhanced dashboard
--   PART 3. 4 monitoring views: pipeline runs, data quality, rejected rows, freshness
--   PART 4. analytics.fn_refresh(batch): refreshes every materialized view
--
-- Courses applied
--   01 Advanced analytical SQL : window functions (LAG, RANK, DENSE_RANK, NTILE,
--                                running SUM, moving AVG, SUM() OVER ()), FILTER,
--                                PERCENTILE_CONT, ROLLUP / GROUPING
--   03 Intermediate results    : CTEs (multi-step queries), views vs MATERIALIZED views
--   04 PL/pgSQL                : dynamic SQL with format(%I), SECURITY DEFINER
--   05 Transactions / MVCC     : REFRESH ... CONCURRENTLY (readers never blocked)
--   06 Governance              : monitoring of quality and of the pipeline
--
-- Normal view = a saved QUERY, recomputed at each read (always up to date).
-- Materialized view = a saved RESULT, fast to read, updated by fn_refresh after each load.
-- Every materialized view has a UNIQUE index: required by REFRESH ... CONCURRENTLY.
--
-- Safe to run again. Run it as postgres (the views must belong to the admin).
-- =====================================================================

SET search_path = analytics, core;   -- views are created in analytics, read core


-- =====================================================================
-- PART 1 — The 17 Workshop 1 views (unchanged SQL)
-- With search_path = analytics, core: "CREATE VIEW v_x" is created in analytics,
-- and "FROM service_request" finds core.service_request.
-- =====================================================================
-- =====================================================================
-- Views for the Power BI dashboard
-- =====================================================================

DROP VIEW IF EXISTS
    v_kpi_overview, v_data_quality,
    v_requests_by_hour, v_requests_by_weekday, v_requests_by_weekday_hour,
    v_busiest_hour_by_type,
    v_monthly_requests, v_requests_by_borough, v_open_requests_by_borough,
    v_top_complaint_types, v_top3_types_by_borough, v_top_zip_codes,
    v_resolution_by_type, v_resolution_by_agency, v_open_closed_by_agency,
    v_solved_within_by_agency,
    v_requests
CASCADE;


-- =====================================================================
-- BASE VIEW
-- =====================================================================

-- v_requests: one row per request, with the names from the 3 other tables.
-- Business rule: resolution_time is only computed when the closing date
-- exists and is not before the creation date.
CREATE VIEW v_requests AS
SELECT
    sr.request_id,
    sr.created_date,
    sr.closed_date,
    DATE_TRUNC('month', sr.created_date) AS month,
    EXTRACT(HOUR FROM sr.created_date)   AS hour_of_day,
    EXTRACT(ISODOW FROM sr.created_date) AS weekday_number,   -- 1 = Monday ... 7 = Sunday
    sr.status,
    sr.channel,
    a.agency_code,
    a.agency_name,
    ct.complaint_type,
    ct.descriptor,
    l.borough,
    l.incident_zip,
    sr.latitude,
    sr.longitude,
    CASE WHEN sr.closed_date >= sr.created_date
         THEN sr.closed_date - sr.created_date
    END AS resolution_time
FROM service_request sr
JOIN agency a          ON sr.agency_code       = a.agency_code
JOIN complaint_type ct ON sr.complaint_type_id = ct.complaint_type_id
JOIN location l        ON sr.location_id       = l.location_id;


-- =====================================================================
-- OVERVIEW AND DATA QUALITY
-- =====================================================================

-- v_kpi_overview: the 4 main numbers for the top of the dashboard (one row)
CREATE VIEW v_kpi_overview AS
SELECT
    COUNT(*)                                     AS total_requests,
    COUNT(*) FILTER (WHERE status <> 'Closed')   AS open_requests,
    ROUND(100.0 * COUNT(*) FILTER (WHERE status = 'Closed') / COUNT(*), 1) AS closure_rate_pct,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY resolution_time)           AS median_resolution_time
FROM v_requests;

-- v_data_quality: number of requests affected by each data problem
CREATE VIEW v_data_quality AS
SELECT 'No due date' AS check_name, COUNT(*) AS rows_affected
FROM service_request WHERE due_date IS NULL
UNION ALL
SELECT 'No closed date', COUNT(*)
FROM service_request WHERE closed_date IS NULL
UNION ALL
SELECT 'Status Closed but no closed date', COUNT(*)
FROM service_request WHERE status = 'Closed' AND closed_date IS NULL
UNION ALL
SELECT 'Closed before created', COUNT(*)
FROM service_request WHERE closed_date < created_date
UNION ALL
SELECT 'No GPS coordinates', COUNT(*)
FROM service_request WHERE latitude IS NULL OR longitude IS NULL;


-- =====================================================================
-- WHEN do requests arrive?  (file when_requests_arrive.sql)
-- =====================================================================

CREATE VIEW v_requests_by_hour AS
SELECT
    EXTRACT(HOUR FROM created_date) AS hour_of_day,
    COUNT(*) AS requests,
    ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM service_request), 1) AS pct_of_requests
FROM service_request
GROUP BY EXTRACT(HOUR FROM created_date);

CREATE VIEW v_requests_by_weekday AS
SELECT
    EXTRACT(ISODOW FROM created_date) AS weekday_number,
    COUNT(*) AS requests,
    ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM service_request), 1) AS pct_of_requests
FROM service_request
GROUP BY EXTRACT(ISODOW FROM created_date);

-- for the heatmap (day of the week x hour)
CREATE VIEW v_requests_by_weekday_hour AS
SELECT
    EXTRACT(ISODOW FROM created_date) AS weekday_number,
    EXTRACT(HOUR FROM created_date)   AS hour_of_day,
    COUNT(*) AS requests
FROM service_request
GROUP BY EXTRACT(ISODOW FROM created_date), EXTRACT(HOUR FROM created_date);

CREATE VIEW v_busiest_hour_by_type AS
WITH ranked_type_hours AS (
    SELECT
        ct.complaint_type,
        EXTRACT(HOUR FROM sr.created_date) AS hour_of_day,
        COUNT(*) AS requests,
        DENSE_RANK() OVER (PARTITION BY ct.complaint_type ORDER BY COUNT(*) DESC) AS rank
    FROM service_request sr
    JOIN complaint_type ct ON sr.complaint_type_id = ct.complaint_type_id
    WHERE ct.complaint_type IN ('Illegal Parking', 'Noise - Residential', 'HEAT/HOT WATER',
                                'Blocked Driveway', 'Noise - Street/Sidewalk')
    GROUP BY ct.complaint_type, EXTRACT(HOUR FROM sr.created_date)
)
SELECT complaint_type, hour_of_day AS busiest_hour, requests
FROM ranked_type_hours
WHERE rank = 1;


-- =====================================================================
-- WHAT and WHERE  (file demand_and_geography.sql)
-- =====================================================================

CREATE VIEW v_monthly_requests AS
WITH monthly_counts AS (
    SELECT DATE_TRUNC('month', created_date) AS month,
           COUNT(*) AS total_requests
    FROM service_request
    GROUP BY DATE_TRUNC('month', created_date)
)
SELECT month,
       total_requests,
       total_requests - LAG(total_requests) OVER (ORDER BY month) AS net_change
FROM monthly_counts;

CREATE VIEW v_requests_by_borough AS
SELECT l.borough,
       COUNT(*) AS total_requests,
       ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM service_request), 2) AS request_pct
FROM service_request sr
JOIN location l ON sr.location_id = l.location_id
GROUP BY l.borough;

-- open = any status other than 'Closed'; open rate = open / total of the borough
CREATE VIEW v_open_requests_by_borough AS
SELECT l.borough,
       COUNT(*) AS total_requests,
       COUNT(*) FILTER (WHERE sr.status <> 'Closed') AS open_requests,
       ROUND(100.0 * COUNT(*) FILTER (WHERE sr.status <> 'Closed') / COUNT(*), 2) AS open_rate_pct
FROM service_request sr
JOIN location l ON sr.location_id = l.location_id
WHERE l.borough <> 'Unspecified'
GROUP BY l.borough;

CREATE VIEW v_top_complaint_types AS
SELECT ct.complaint_type,
       COUNT(*) AS request_count
FROM service_request sr
JOIN complaint_type ct ON sr.complaint_type_id = ct.complaint_type_id
GROUP BY ct.complaint_type
ORDER BY request_count DESC
LIMIT 10;

CREATE VIEW v_top3_types_by_borough AS
WITH ranked_borough_complaints AS (
    SELECT l.borough,
           ct.complaint_type,
           COUNT(*) AS requests,
           DENSE_RANK() OVER (PARTITION BY l.borough ORDER BY COUNT(*) DESC) AS rank
    FROM service_request sr
    JOIN location l        ON sr.location_id       = l.location_id
    JOIN complaint_type ct ON sr.complaint_type_id = ct.complaint_type_id
    WHERE l.borough <> 'Unspecified'
    GROUP BY l.borough, ct.complaint_type
)
SELECT borough, rank, complaint_type, requests
FROM ranked_borough_complaints
WHERE rank <= 3;

CREATE VIEW v_top_zip_codes AS
SELECT l.incident_zip,
       l.borough,
       COUNT(*) AS request_count
FROM service_request sr
JOIN location l ON sr.location_id = l.location_id
WHERE l.incident_zip <> 'Unknown'
GROUP BY l.incident_zip, l.borough
ORDER BY request_count DESC
LIMIT 10;


-- =====================================================================
-- HOW FAST  (files 03_resolution_analysis.sql and 04_agency_analysis.sql)
-- =====================================================================

-- Query 1: typical time to solve a request, per complaint type
CREATE VIEW v_resolution_by_type AS
SELECT ct.complaint_type,
       COUNT(*) AS nb_closed,
       ROUND(CAST(PERCENTILE_CONT(0.5) WITHIN GROUP (
         ORDER BY EXTRACT(EPOCH FROM (sr.closed_date - sr.created_date))/3600
       ) AS NUMERIC), 1) AS median_hours,
       ROUND(CAST(PERCENTILE_CONT(0.5) WITHIN GROUP (
         ORDER BY EXTRACT(EPOCH FROM (sr.closed_date - sr.created_date))/86400
       ) AS NUMERIC), 1) AS median_days
FROM service_request sr
JOIN complaint_type ct ON ct.complaint_type_id = sr.complaint_type_id
WHERE sr.closed_date IS NOT NULL
  AND sr.closed_date >= sr.created_date
GROUP BY ct.complaint_type;

-- Query 2: typical solving time and number of requests, per agency
CREATE VIEW v_resolution_by_agency AS
SELECT a.agency_code,
       a.agency_name,
       COUNT(*) AS nb_requests,
       COUNT(*) FILTER (WHERE sr.closed_date IS NOT NULL
                        AND sr.closed_date >= sr.created_date) AS nb_closed_valid,
       ROUND(CAST(PERCENTILE_CONT(0.5) WITHIN GROUP (
         ORDER BY EXTRACT(EPOCH FROM (sr.closed_date - sr.created_date))/3600
       ) FILTER (WHERE sr.closed_date IS NOT NULL
                 AND sr.closed_date >= sr.created_date) AS NUMERIC), 1) AS median_hours,
       ROUND(CAST(PERCENTILE_CONT(0.5) WITHIN GROUP (
         ORDER BY EXTRACT(EPOCH FROM (sr.closed_date - sr.created_date))/86400
       ) FILTER (WHERE sr.closed_date IS NOT NULL
                 AND sr.closed_date >= sr.created_date) AS NUMERIC), 1) AS median_days
FROM service_request sr
JOIN agency a ON a.agency_code = sr.agency_code
GROUP BY a.agency_code, a.agency_name;

-- Query 3: number of open and closed requests, per agency
CREATE VIEW v_open_closed_by_agency AS
SELECT a.agency_code,
       a.agency_name,
       COUNT(*) AS nb_requests,
       COUNT(*) FILTER (WHERE sr.status <> 'Closed') AS open_requests,
       COUNT(*) FILTER (WHERE sr.status = 'Closed')  AS closed_requests,
       ROUND(100.0 * COUNT(*) FILTER (WHERE sr.status <> 'Closed') / COUNT(*), 1) AS pct_open
FROM service_request sr
JOIN agency a ON a.agency_code = sr.agency_code
GROUP BY a.agency_code, a.agency_name;

-- Query 4: % of requests solved within 24 hours and within 7 days, per agency
CREATE VIEW v_solved_within_by_agency AS
SELECT a.agency_code,
       a.agency_name,
       COUNT(*) AS nb_requests,
       COUNT(*) FILTER (WHERE sr.closed_date IS NOT NULL
                        AND sr.closed_date >= sr.created_date) AS nb_closed_valid,
       ROUND(100.0 * COUNT(*) FILTER (WHERE sr.closed_date >= sr.created_date
                        AND sr.closed_date - sr.created_date <= INTERVAL '24 hours')
             / NULLIF(COUNT(*) FILTER (WHERE sr.closed_date IS NOT NULL
                        AND sr.closed_date >= sr.created_date), 0), 1) AS pct_24h,
       ROUND(100.0 * COUNT(*) FILTER (WHERE sr.closed_date >= sr.created_date
                        AND sr.closed_date - sr.created_date <= INTERVAL '7 days')
             / NULLIF(COUNT(*) FILTER (WHERE sr.closed_date IS NOT NULL
                        AND sr.closed_date >= sr.created_date), 0), 1) AS pct_7d
FROM service_request sr
JOIN agency a ON a.agency_code = sr.agency_code
GROUP BY a.agency_code, a.agency_name;


-- =====================================================================
-- PART 2 — The new materialized views (enhanced dashboard)
-- =====================================================================
DROP MATERIALIZED VIEW IF EXISTS analytics.mv_monthly_trend, analytics.mv_agency_scorecard,
    analytics.mv_backlog_aging, analytics.mv_complaint_rank_change,
    analytics.mv_borough_agency_rollup CASCADE;

-- ---------------------------------------------------------------------
-- 2.1 mv_monthly_trend — one row per month
-- Chart: line "requests per month" + KPI "change vs last month".
-- LAG = value of the previous month; moving AVG = average of the last 3 months;
-- running SUM = total since the first month. K01 rows (closed before created)
-- are left out of the resolution time: their duration would be negative.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW analytics.mv_monthly_trend AS
WITH per_month AS (                                   -- step 1: one row per month
    SELECT date_trunc('month', created_date)::date                         AS month,
           count(*)                                                        AS requests,
           count(*) FILTER (WHERE status = 'Closed')                       AS closed_requests,
           round(avg(EXTRACT(EPOCH FROM (closed_date - created_date)) / 3600)
                 FILTER (WHERE closed_date IS NOT NULL
                           AND NOT 'K01' = ANY (dq_warnings))::numeric, 1)  AS avg_resolution_hours
    FROM core.service_request
    GROUP BY 1
)
SELECT month,                                         -- step 2: compare each month with the others
       requests,
       closed_requests,
       round(100.0 * closed_requests / requests, 1)                         AS pct_closed,
       avg_resolution_hours,
       LAG(requests) OVER w                                                 AS requests_previous_month,
       requests - LAG(requests) OVER w                                      AS change_vs_previous,
       round(100.0 * (requests - LAG(requests) OVER w)
             / NULLIF(LAG(requests) OVER w, 0), 1)                          AS pct_change_vs_previous,
       round(avg(requests) OVER (ORDER BY month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 1)
                                                                            AS moving_avg_3_months,
       sum(requests) OVER (ORDER BY month)                                  AS running_total
FROM per_month
WINDOW w AS (ORDER BY month);
CREATE UNIQUE INDEX uq_mv_monthly_trend ON analytics.mv_monthly_trend (month);
COMMENT ON MATERIALIZED VIEW analytics.mv_monthly_trend IS
 'Requests per month, % closed, average resolution time (K01 excluded), change vs previous month (LAG), 3-month moving average, running total.';

-- ---------------------------------------------------------------------
-- 2.2 mv_agency_scorecard — one row per agency
-- Chart: table / bar "which agencies are fastest, which have the biggest backlog".
-- PERCENTILE_CONT(0.5) = median (not disturbed by a few very long requests);
-- RANK = 1 for the fastest; NTILE(4) = quartile (1 = fastest 25 %);
-- SUM() OVER () = total of all agencies, to compute a share.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW analytics.mv_agency_scorecard AS
WITH base AS (
    SELECT agency_code, status,
           CASE WHEN closed_date >= created_date
                THEN EXTRACT(EPOCH FROM (closed_date - created_date)) / 3600 END AS hours_to_close
    FROM core.service_request
),
per_agency AS (
    SELECT agency_code,
           count(*)                                         AS requests,
           count(*) FILTER (WHERE status <> 'Closed')       AS open_requests,
           percentile_cont(0.5) WITHIN GROUP (ORDER BY hours_to_close)
               FILTER (WHERE hours_to_close IS NOT NULL)    AS median_hours
    FROM base
    GROUP BY agency_code
)
SELECT p.agency_code,
       a.agency_name,
       p.requests,
       round(100.0 * p.requests / sum(p.requests) OVER (), 1)              AS share_of_requests_pct,
       p.open_requests,
       round(100.0 * p.open_requests / p.requests, 1)                       AS open_rate_pct,
       round(p.median_hours::numeric, 1)                                    AS median_resolution_hours,
       rank()   OVER (ORDER BY p.median_hours NULLS LAST)                   AS speed_rank,
       ntile(4) OVER (ORDER BY p.median_hours NULLS LAST)                   AS speed_quartile
FROM per_agency p
JOIN core.agency a ON a.agency_code = p.agency_code;
CREATE UNIQUE INDEX uq_mv_agency_scorecard ON analytics.mv_agency_scorecard (agency_code);
COMMENT ON MATERIALIZED VIEW analytics.mv_agency_scorecard IS
 'Per agency: requests, share, open rate, median resolution time, speed rank (RANK) and quartile (NTILE).';

-- ---------------------------------------------------------------------
-- 2.3 mv_backlog_aging — open requests by borough and age bucket
-- Chart: stacked bar "how old is the backlog in each borough".
-- Age is measured at the most recent creation date in the data (not today),
-- so the result does not change just because time passes.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW analytics.mv_backlog_aging AS
WITH as_of AS (
    SELECT max(created_date) AS as_of_date FROM core.service_request
),
open_requests AS (
    SELECT l.borough::text AS borough, a.as_of_date, a.as_of_date - sr.created_date AS age
    FROM core.service_request sr
    JOIN core.location l ON l.location_id = sr.location_id
    CROSS JOIN as_of a
    WHERE sr.status IS DISTINCT FROM 'Closed'
),
bucketed AS (
    SELECT borough, as_of_date,
           CASE WHEN age <= INTERVAL '7 days'  THEN 1
                WHEN age <= INTERVAL '30 days' THEN 2
                WHEN age <= INTERVAL '90 days' THEN 3
                ELSE 4 END AS bucket_order
    FROM open_requests
)
SELECT borough,
       bucket_order,
       CASE bucket_order WHEN 1 THEN '0-7 days' WHEN 2 THEN '8-30 days'
                         WHEN 3 THEN '31-90 days' ELSE 'More than 90 days' END    AS age_bucket,
       count(*)                                                                  AS open_requests,
       round(100.0 * count(*) / sum(count(*)) OVER (PARTITION BY borough), 1)    AS pct_of_borough_backlog,
       max(as_of_date)                                                           AS as_of_date
FROM bucketed
GROUP BY borough, bucket_order;
CREATE UNIQUE INDEX uq_mv_backlog_aging ON analytics.mv_backlog_aging (borough, bucket_order);
COMMENT ON MATERIALIZED VIEW analytics.mv_backlog_aging IS
 'Open requests per borough and age bucket (0-7, 8-30, 31-90, 90+ days), with % of the borough backlog.';

-- ---------------------------------------------------------------------
-- 2.4 mv_complaint_rank_change — top 10 complaint types per month and their movement
-- Chart: table "top 10 this month, with arrows up/down".
-- DENSE_RANK per month; LAG on the rank of the same type the previous month
-- (+2 = climbed 2 places). LAG is computed BEFORE keeping the top 10.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW analytics.mv_complaint_rank_change AS
WITH monthly AS (
    SELECT date_trunc('month', sr.created_date)::date AS month, ct.complaint_type, count(*) AS requests
    FROM core.service_request sr
    JOIN core.complaint_type ct ON ct.complaint_type_id = sr.complaint_type_id
    GROUP BY 1, 2
),
ranked AS (
    SELECT month, complaint_type, requests,
           dense_rank() OVER (PARTITION BY month ORDER BY requests DESC, complaint_type) AS rank_in_month
    FROM monthly
),
with_movement AS (
    SELECT *, LAG(rank_in_month) OVER (PARTITION BY complaint_type ORDER BY month) - rank_in_month
              AS rank_movement
    FROM ranked
)
SELECT month, rank_in_month, complaint_type, requests, rank_movement
FROM with_movement
WHERE rank_in_month <= 10;
CREATE UNIQUE INDEX uq_mv_complaint_rank_change ON analytics.mv_complaint_rank_change (month, complaint_type);
COMMENT ON MATERIALIZED VIEW analytics.mv_complaint_rank_change IS
 'Top 10 complaint types per month (DENSE_RANK) and their rank movement vs the previous month (LAG).';

-- ---------------------------------------------------------------------
-- 2.5 mv_borough_agency_rollup — borough x agency with subtotals and grand total
-- Chart: matrix borough x agency with totals.
-- ROLLUP adds the subtotal rows; GROUPING() tells which row is a total.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW analytics.mv_borough_agency_rollup AS
SELECT COALESCE(l.borough::text, 'ALL BOROUGHS')   AS borough,
       COALESCE(sr.agency_code, 'ALL AGENCIES')     AS agency_code,
       GROUPING(l.borough, sr.agency_code)          AS grouping_level,   -- 0 detail, 1 borough total, 3 grand total
       count(*)                                     AS requests,
       count(*) FILTER (WHERE sr.status IS DISTINCT FROM 'Closed') AS open_requests
FROM core.service_request sr
JOIN core.location l ON l.location_id = sr.location_id
GROUP BY ROLLUP (l.borough, sr.agency_code);
CREATE UNIQUE INDEX uq_mv_borough_agency_rollup ON analytics.mv_borough_agency_rollup (borough, agency_code);
COMMENT ON MATERIALIZED VIEW analytics.mv_borough_agency_rollup IS
 'Requests and open requests per borough and agency, with borough subtotals and a grand total (ROLLUP).';


-- =====================================================================
-- PART 3 — Monitoring views (normal views: always live, nothing to refresh)
-- Dashboard page "Pipeline & data quality".
-- =====================================================================
DROP VIEW IF EXISTS analytics.v_pipeline_runs, analytics.v_data_quality_summary,
    analytics.v_rejected_rows, analytics.v_data_freshness CASCADE;

-- 3.1 every step of every run, with its duration
CREATE VIEW analytics.v_pipeline_runs AS
SELECT run_id, batch_id, step, mode, status, started_at, ended_at,
       round(EXTRACT(EPOCH FROM (ended_at - started_at))::numeric, 2) AS duration_seconds,
       rows_read, rows_rejected, rows_warning, rows_inserted, rows_updated, rows_unchanged,
       error_message, run_by
FROM audit.pipeline_run;

-- 3.2 each quality rule and how many rows it rejected, flagged or fixed (all batches)
CREATE VIEW analytics.v_data_quality_summary AS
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

-- 3.3 the refused rows, readable
CREATE VIEW analytics.v_rejected_rows AS
SELECT r.batch_id, r.raw_request_id, r.rule_code, q.dimension, r.reason,
       r.raw_row ->> 'created_date' AS raw_created_date,
       r.raw_row ->> 'agency'       AS raw_agency,
       r.rejected_at
FROM quality.rejected r
JOIN quality.rule q ON q.rule_code = r.rule_code;

-- 3.4 how fresh is the data? (one row)
CREATE VIEW analytics.v_data_freshness AS
SELECT (SELECT max(ended_at) FROM audit.pipeline_run
         WHERE status = 'SUCCESS' AND step IN ('load_full', 'load_incremental'))  AS last_successful_load,
       (SELECT batch_id FROM audit.pipeline_run
         WHERE status = 'SUCCESS' AND step IN ('load_full', 'load_incremental')
         ORDER BY ended_at DESC LIMIT 1)                                         AS last_batch,
       (SELECT max(created_date) FROM core.service_request)                      AS data_up_to,
       (SELECT count(*) FROM core.service_request)                               AS requests_in_database,
       (SELECT count(*) FROM audit.pipeline_run WHERE status = 'FAILED')         AS failed_steps,
       (SELECT count(*) FROM audit.request_history)                              AS status_changes_tracked;

COMMENT ON VIEW analytics.v_pipeline_runs        IS 'Every pipeline step with status, duration and row counts.';
COMMENT ON VIEW analytics.v_data_quality_summary IS 'Each quality rule (6 dimensions) and how many rows it rejected, flagged or fixed.';
COMMENT ON VIEW analytics.v_rejected_rows        IS 'Refused rows with their rule, dimension and reason.';
COMMENT ON VIEW analytics.v_data_freshness       IS 'Last successful load, last batch, data up to, number of requests, failures.';


-- =====================================================================
-- PART 4 — analytics.fn_refresh(batch): refresh ALL materialized views
-- Called by Airflow after each load.
-- =====================================================================
CREATE OR REPLACE FUNCTION analytics.fn_refresh(p_batch_id TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER                                   -- only a view's OWNER may refresh it
SET search_path = pg_catalog, analytics, audit     -- fixed: names cannot be hijacked
AS $body$
DECLARE
    v_run_id INTEGER;
    v_mv     RECORD;
    v_count  INTEGER := 0;
BEGIN
    INSERT INTO audit.pipeline_run (batch_id, step, status)
    VALUES (p_batch_id, 'refresh_analytics', 'RUNNING')
    RETURNING run_id INTO v_run_id;

    -- every materialized view of the analytics schema, found in the catalog
    FOR v_mv IN
        SELECT matviewname, ispopulated
        FROM pg_matviews
        WHERE schemaname = 'analytics'
        ORDER BY matviewname
    LOOP
        IF v_mv.ispopulated THEN
            -- CONCURRENTLY: Power BI keeps reading the old version during the refresh
            EXECUTE format('REFRESH MATERIALIZED VIEW CONCURRENTLY analytics.%I', v_mv.matviewname);
        ELSE
            -- a view never filled cannot be refreshed concurrently the first time
            EXECUTE format('REFRESH MATERIALIZED VIEW analytics.%I', v_mv.matviewname);
        END IF;
        v_count := v_count + 1;
    END LOOP;

    UPDATE audit.pipeline_run
       SET status = 'SUCCESS', ended_at = clock_timestamp(), rows_read = v_count
     WHERE run_id = v_run_id;

    RAISE NOTICE 'fn_refresh(%): % materialized view(s) refreshed', p_batch_id, v_count;
    -- Note: a FUNCTION cannot COMMIT. If a refresh fails, the error goes to Airflow,
    -- but the whole function is undone, including its audit line.
END $body$;

COMMENT ON FUNCTION analytics.fn_refresh(TEXT) IS
 'Refreshes every materialized view of analytics (CONCURRENTLY when possible) and logs it in audit.pipeline_run. Owner: Member 2.';

RESET search_path;
