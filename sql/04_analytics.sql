-- =====================================================================
-- 04_refresh_analytics.sql  —  Member 2 (database and loading)
--
-- analytics.fn_refresh(batch): refreshes EVERY materialized view of the
-- analytics schema after a successful load, and logs the step in
-- audit.pipeline_run (step 'refresh_analytics').
--
-- The views themselves are created by the dashboard scripts
-- (20_analytics_views.sql, 21_..., 22_...). The function finds them in the
-- catalog when it runs, so a new materialized view needs no change here.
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
