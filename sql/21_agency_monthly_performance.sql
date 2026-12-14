-- CivicPulse WS02
-- Advanced analytical view: Agency Monthly Performance
-- Monthly aggregation, time-series continuity,
-- window functions, growth and agency rankings.

CREATE OR REPLACE VIEW analytics.v_agency_monthly_performance AS
WITH monthly_stats AS (
    SELECT
        month::date AS month,
        agency_code AS agency,
        agency_name,
        COUNT(*) AS total_requests,

        COUNT(*) FILTER (
            WHERE status = 'Closed'
        ) AS closed_requests,

        ROUND(
            PERCENTILE_CONT(0.5) WITHIN GROUP (
                ORDER BY EXTRACT(EPOCH FROM resolution_time) / 3600
            ) FILTER (
                WHERE status = 'Closed'
            )::numeric, 2
        ) AS median_resolution_hours

    FROM analytics.v_requests
    WHERE month IS NOT NULL
    GROUP BY month::date, agency_code, agency_name
),

months AS (
    SELECT GENERATE_SERIES(
        MIN(month),
        MAX(month),
        INTERVAL '1 month'
    )::date AS month
    FROM monthly_stats
),

agencies AS (
    SELECT DISTINCT agency, agency_name
    FROM monthly_stats
),

complete_months AS (
    SELECT
        m.month,
        a.agency,
        a.agency_name,

        COALESCE(s.total_requests, 0) AS total_requests,
        COALESCE(s.closed_requests, 0) AS closed_requests,

        COALESCE(s.total_requests, 0)
        - COALESCE(s.closed_requests, 0) AS open_requests,

        100.0 * s.closed_requests
        / NULLIF(s.total_requests, 0) AS closure_rate,

        s.median_resolution_hours

    FROM months m
    CROSS JOIN agencies a
    LEFT JOIN monthly_stats s
        ON s.month = m.month
        AND s.agency = a.agency
),

historical_comparison AS (
    SELECT
        *,
        LAG(total_requests) OVER (
            PARTITION BY agency
            ORDER BY month
        ) AS previous_month_requests

    FROM complete_months
)

SELECT
    month,
    agency,
    agency_name,
    total_requests,
    closed_requests,
    open_requests,
    ROUND(closure_rate, 2) AS closure_rate,
    median_resolution_hours,
    previous_month_requests,

    ROUND(
        100.0 * (total_requests - previous_month_requests)
        / NULLIF(previous_month_requests, 0),
        2
    ) AS monthly_growth_pct,

    CASE WHEN total_requests > 0 THEN
        DENSE_RANK() OVER (
            PARTITION BY month
            ORDER BY total_requests DESC
        )
    END AS workload_rank,

    CASE WHEN total_requests > 0 THEN
        DENSE_RANK() OVER (
            PARTITION BY month
            ORDER BY closure_rate DESC NULLS LAST
        )
    END AS closure_rank,

    ROUND(
        100.0 * total_requests
        / NULLIF(SUM(total_requests) OVER (
            PARTITION BY month
        ), 0),
        2
    ) AS workload_share_pct

FROM historical_comparison;

GRANT SELECT ON analytics.v_agency_monthly_performance TO powerbi_reader;
