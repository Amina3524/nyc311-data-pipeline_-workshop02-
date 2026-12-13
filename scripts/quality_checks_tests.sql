--Tests
--Test 1 — Verify the Rules & Config Were Installed
SELECT rule_code, dimension, severity, description, action
FROM quality.rule
ORDER BY rule_code;

-- Should show max_error_pct = 10 and min_created_date = 2010-01-01
SELECT * FROM quality.config;

-- 1. Run quality checks on TEST_100 (should succeed: 8.00% error rate <= 10%)
CALL quality.run_checks('TEST_100');

-- 2. Check the rule-by-rule summary (rejected, warning, fixed)
SELECT * FROM quality.v_rule_hits
WHERE batch_id = 'TEST_100'
ORDER BY rule_code, outcome;

-- 3. Inspect the 11 rejected rows (8 ERROR rows + 3 U01 duplicates)
SELECT row_num, raw_request_id, rule_code, reason, raw_row
FROM quality.rejected
WHERE batch_id = 'TEST_100'
ORDER BY row_num, rule_code;

-- 4. Inspect the 2 loadable rows flagged with WARNINGS (K01 and K02)
SELECT row_num, request_id, created_date, closed_date, status, dq_warnings
FROM staging.stg_311_clean
WHERE batch_id = 'TEST_100'
  AND cardinality(dq_warnings) > 0;

-- 5. Inspect before/after repairs made by FIX rules
SELECT * FROM quality.v_fixes
WHERE batch_id = 'TEST_100'
ORDER BY row_num, rule_code;

-- 6. Idempotency test: run a second time and verify counts do NOT double
CALL quality.run_checks('TEST_100');

SELECT count(*) AS clean_rows FROM staging.stg_311_clean WHERE batch_id = 'TEST_100'; -- 100
SELECT count(*) AS rejected_rows FROM quality.rejected WHERE batch_id = 'TEST_100';   -- 11
SELECT * FROM audit.pipeline_run WHERE batch_id = 'TEST_100' ORDER BY run_id;

-- Test 3 — Batch Gate Failure (FAULTY_01, Rule T02)
-- 1. Expect an ERROR message in pgAdmin:
--    "Batch FAULTY_01 refused (rule T02): 20 of 40 rows (50.00 %) break an ERROR rule; the limit is 10 %."
CALL quality.run_checks('FAULTY_01');

-- 2. Verify staging.stg_311_clean was emptied so Member 2 cannot load bad data
SELECT count(*) AS clean_rows_after_gate
FROM staging.stg_311_clean
WHERE batch_id = 'FAULTY_01'; -- expected: 0

-- 3. Verify rejected rows were STILL kept as audit evidence
SELECT rule_code, count(*) AS rejected_count
FROM quality.rejected
WHERE batch_id = 'FAULTY_01'
GROUP BY rule_code; -- expected: V02 = 20

-- 4. Verify audit.pipeline_run recorded FAILED with the error message
SELECT run_id, batch_id, step, status, rows_read, rows_rejected, error_message
FROM audit.pipeline_run
WHERE batch_id = 'FAULTY_01'
ORDER BY run_id DESC;

--Test 4 — FAULTY_02 -- ALL 19 RULES
-- 1. [Step A] Run at default 10% limit -> triggers rule T02 (10/30 = 33.33% > 10%)
CALL quality.run_checks('FAULTY_02');

-- 2. [Step B] Temporarily raise threshold to 40% and re-run (19 loadable, 11 rejected, 2 warnings)
UPDATE quality.config SET value = '40' WHERE key = 'max_error_pct';
CALL quality.run_checks('FAULTY_02');

-- 3. Verify all 19 rules fired in quality.v_rule_hits
SELECT * FROM quality.v_rule_hits
WHERE batch_id = 'FAULTY_02'
ORDER BY rule_code, outcome;

-- 4. Inspect applied repairs (v_fixes) and quarantined rows (quality.rejected)
SELECT * FROM quality.v_fixes WHERE batch_id = 'FAULTY_02' ORDER BY row_num, rule_code;
SELECT row_num, raw_request_id, rule_code, reason FROM quality.rejected WHERE batch_id = 'FAULTY_02' ORDER BY row_num, rule_code;

-- 5. Always reset max_error_pct back to 10%!
UPDATE quality.config SET value = '10' WHERE key = 'max_error_pct';