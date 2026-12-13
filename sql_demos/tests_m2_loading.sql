-- =====================================================================
-- tests_member2_loading.sql  —  tests of 03_core_loading.sql   (Member 2)
--
-- Run the blocks ONE BY ONE in pgAdmin (nyc311, localhost:5433), autocommit ON,
-- and compare with the "expected" comments. Take a screenshot of each result:
-- it is execution evidence for the report.
--
-- Before: sql/02_quality_checks.sql and sql/03_core_loading.sql installed,
--         scripts/load_test_file.sql run (TEST_100 and FAULTY_01 in staging).
-- =====================================================================


-- ---------------------------------------------------------------------
-- TEST 1 — Safety: a batch refused by the checks cannot be loaded
-- ---------------------------------------------------------------------
CALL quality.run_checks('FAULTY_01');      -- expected: ERROR (rule T02), that's normal
CALL core.load_full('FAULTY_01');
-- expected: ERROR  load_full(FAULTY_01) failed: batch "FAULTY_01" cannot be loaded:
--           its last run_checks is FAILED


-- ---------------------------------------------------------------------
-- TEST 2 — Full load of TEST_100
-- ---------------------------------------------------------------------
CALL quality.run_checks('TEST_100');       -- expected: 89 loadable rows
CALL core.load_full('TEST_100');
-- expected NOTICE: 89 rows read | 89 inserted | 0 updated | 0 unchanged

SELECT count(*) AS requests FROM core.service_request;                    -- expected: 89
SELECT count(*) AS with_warning FROM core.service_request
WHERE cardinality(dq_warnings) > 0;                                       -- expected: 2 (K01, K02)
SELECT DISTINCT batch_id FROM core.service_request;                       -- expected: TEST_100 (lineage)


-- ---------------------------------------------------------------------
-- TEST 3 — Idempotency: the same batch again, incrementally
-- ---------------------------------------------------------------------
CALL core.load_incremental('TEST_100');
-- expected NOTICE: 89 rows read | 0 inserted | 0 updated | 89 unchanged
SELECT count(*) AS requests FROM core.service_request;                    -- expected: still 89


-- ---------------------------------------------------------------------
-- TEST 4 — A modified record is UPDATED, not duplicated
-- Simulates the next file bringing a new version of request 80000001.
-- ---------------------------------------------------------------------
UPDATE staging.stg_311
   SET resolution_description = 'Updated: the agency inspected again.'
 WHERE batch_id = 'TEST_100' AND unique_key = '80000001';
CALL quality.run_checks('TEST_100');
CALL core.load_incremental('TEST_100');
-- expected NOTICE: 89 rows read | 0 inserted | 1 updated | 88 unchanged
SELECT request_id, resolution_description, batch_id
FROM core.service_request WHERE request_id = 80000001;                    -- expected: the new text


-- ---------------------------------------------------------------------
-- TEST 5 — Atomicity: a failed load changes NOTHING in core
-- ---------------------------------------------------------------------
SELECT count(*) AS before_failed_load FROM core.service_request;          -- expected: 89
CALL core.load_full('BATCH_THAT_DOES_NOT_EXIST');
-- expected: ERROR ... batch "BATCH_THAT_DOES_NOT_EXIST" was never checked
SELECT count(*) AS after_failed_load FROM core.service_request;           -- expected: still 89


-- ---------------------------------------------------------------------
-- TEST 6 — The audit trail of everything above
-- ---------------------------------------------------------------------
SELECT run_id, batch_id, step, mode, status, rows_read, rows_inserted, rows_updated,
       rows_unchanged, run_by, left(error_message, 70) AS error
FROM audit.pipeline_run
WHERE step IN ('load_full', 'load_incremental')
ORDER BY run_id;
-- expected: FAILED (FAULTY_01), SUCCESS 89 inserted, SUCCESS 89 unchanged,
--           SUCCESS 1 updated, FAILED (never checked)


-- ---------------------------------------------------------------------
-- AFTER THE TESTS — put TEST_100 back as it was (test 4 changed one row)
-- ---------------------------------------------------------------------
-- Run scripts/load_test_file.sql again, then:
-- CALL quality.run_checks('TEST_100');


-- ---------------------------------------------------------------------
-- TEST 7 — Triggers: updated_at and the history of a request
-- Request 80000001 is "Closed". We simulate its life:
--   step A: an older file where it was still "In Progress"
--   step B: the newer file where it is "Closed" again
-- Run the CALL lines ONE BY ONE.
-- ---------------------------------------------------------------------
-- step A
UPDATE staging.stg_311 SET status = 'In Progress', closed_date = ''
 WHERE batch_id = 'TEST_100' AND unique_key = '80000001';
CALL quality.run_checks('TEST_100');
CALL core.load_incremental('TEST_100');          -- expected: 1 updated

-- step B
UPDATE staging.stg_311 SET status = 'Closed', closed_date = '2024-03-06T00:00:00.000'
 WHERE batch_id = 'TEST_100' AND unique_key = '80000001';
CALL quality.run_checks('TEST_100');
CALL core.load_incremental('TEST_100');          -- expected: 1 updated

SELECT request_id, status, closed_date, updated_at
FROM core.service_request WHERE request_id = 80000001;
-- expected: Closed, 2024-03-06, updated_at filled (time of step B)

SELECT request_id, old_status, new_status, old_closed, new_closed, batch_id, changed_by, changed_at
FROM audit.request_history WHERE request_id = 80000001 ORDER BY history_id;
-- expected: 2 lines:  Closed -> In Progress (closed date emptied)
--                     In Progress -> Closed (closed date back)


-- ---------------------------------------------------------------------
-- TEST 8 — Refresh of the dashboard views (needs sql/04_analytics.sql)
-- Run the CALL / SELECT fn_refresh lines ONE BY ONE.
-- ---------------------------------------------------------------------
CALL quality.run_checks('TEST_100');
CALL core.load_full('TEST_100');
SELECT analytics.fn_refresh('TEST_100');
-- expected NOTICE: fn_refresh(TEST_100): 5 materialized view(s) refreshed

SELECT * FROM analytics.mv_monthly_trend ORDER BY month;   -- run as postgres or powerbi_reader (airflow_loader may not read analytics)
-- expected with TEST_100: 1 row, March 2024, 89 requests, previous month empty
-- (with the real batches: one row per month, and the change vs the previous month)

SELECT step, status, rows_read, ended_at FROM audit.pipeline_run
WHERE step = 'refresh_analytics' ORDER BY run_id DESC LIMIT 1;
-- expected: refresh_analytics | SUCCESS | 5


-- ---------------------------------------------------------------------
-- TEST 9 — Every view of the dashboard answers (run as postgres)
-- ---------------------------------------------------------------------
SELECT c.relname AS view_name,
       CASE c.relkind WHEN 'm' THEN 'materialized' ELSE 'view' END AS kind
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'analytics' AND c.relkind IN ('v', 'm')
ORDER BY kind, view_name;
-- expected: 26 rows = 17 Workshop 1 views + 4 monitoring views (view) + 5 materialized

SELECT * FROM analytics.v_kpi_overview;            -- expected with TEST_100: 89 requests
SELECT * FROM analytics.mv_agency_scorecard ORDER BY speed_rank;
SELECT * FROM analytics.v_data_quality_summary ORDER BY rule_code;
SELECT * FROM analytics.v_data_freshness;          -- expected: last_batch TEST_100
