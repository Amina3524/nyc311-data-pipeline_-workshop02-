-- Adapted from team proposal 04_analytics.sql. No DROP CASCADE.
-- Rank is deterministic top 10, previous calendar month (not merely previous observed month).
BEGIN;
CREATE MATERIALIZED VIEW IF NOT EXISTS analytics.mv_backlog_aging AS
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
CREATE UNIQUE INDEX IF NOT EXISTS uq_mv_backlog_aging ON analytics.mv_backlog_aging (borough, bucket_order);
CREATE MATERIALIZED VIEW IF NOT EXISTS analytics.mv_complaint_rank_change AS
WITH monthly AS (
 SELECT date_trunc('month', sr.created_date)::date AS month, ct.complaint_type, count(*) AS requests
 FROM core.service_request sr JOIN core.complaint_type ct ON ct.complaint_type_id=sr.complaint_type_id
 WHERE sr.created_date IS NOT NULL GROUP BY 1,2
), ranked AS (
 SELECT *, ROW_NUMBER() OVER (PARTITION BY month ORDER BY requests DESC, complaint_type) AS rank_in_month FROM monthly
)
SELECT c.month,c.rank_in_month,c.complaint_type,c.requests,p.rank_in_month-c.rank_in_month AS rank_movement
FROM ranked c LEFT JOIN ranked p ON p.complaint_type=c.complaint_type AND p.month=(c.month-interval '1 month')::date
WHERE c.rank_in_month<=10;
CREATE UNIQUE INDEX IF NOT EXISTS uq_mv_complaint_rank_change ON analytics.mv_complaint_rank_change(month,complaint_type);
REFRESH MATERIALIZED VIEW analytics.mv_backlog_aging;
REFRESH MATERIALIZED VIEW analytics.mv_complaint_rank_change;
GRANT USAGE ON SCHEMA analytics TO powerbi_reader;
GRANT SELECT ON analytics.mv_backlog_aging,analytics.mv_complaint_rank_change TO powerbi_reader;
COMMIT;
