-- =====================================================================
-- run_real_batches.sql  —  end-to-end run on the real batches + evidence
--
-- pgAdmin, database nyc311. IMPORTANT: run each CALL line ALONE
-- (select the line, F5). Selecting several CALL lines together gives
-- "invalid transaction termination".
-- Take a screenshot of the Messages tab after each step marked [screenshot].
-- =====================================================================

-- ---------- 1. Initial load (January-October) ----------
CALL quality.run_checks('FULL_2024_01_10');          -- [screenshot]
CALL core.load_full('FULL_2024_01_10');              -- [screenshot]
SELECT analytics.fn_refresh('FULL_2024_01_10');

-- ---------- 2. November: new + 5 modified requests ----------
CALL quality.run_checks('INC_2024_11');
CALL core.load_incremental('INC_2024_11');           -- [screenshot] expect updated >= 5
SELECT analytics.fn_refresh('INC_2024_11');

-- ---------- 3. Rerun of November: nothing may change ----------
CALL core.load_incremental('INC_2024_11');           -- [screenshot] expect 0 inserted, 0 updated

-- ---------- 4. December: new + 5 modified requests ----------
CALL quality.run_checks('INC_2024_12');
CALL core.load_incremental('INC_2024_12');           -- [screenshot] expect updated >= 5
SELECT analytics.fn_refresh('INC_2024_12');

-- ---------- 5. Failure handling: a refused batch ----------
CALL quality.run_checks('FAULTY_01');                -- error expected (T02: 50 % bad rows)
CALL core.load_full('FAULTY_01');                    -- [screenshot] error expected: refused, core unchanged

-- =====================================================================
-- EVIDENCE: run these SELECTs and take a screenshot of each result
-- =====================================================================

-- E1. The audit log of the whole run                                    [screenshot]
SELECT run_id, batch_id, step, mode, status, rows_read, rows_rejected,
       rows_inserted, rows_updated, rows_unchanged, run_by, error_message
FROM audit.pipeline_run
WHERE batch_id IN ('FULL_2024_01_10', 'INC_2024_11', 'INC_2024_12', 'FAULTY_01')
ORDER BY run_id;

-- E2. Final number of requests (expected: about 45,750 minus the rejected rows)  [screenshot]
SELECT count(*) AS requests, count(DISTINCT batch_id) AS batches
FROM core.service_request;

-- E3. The 10 simulated updates, recorded by the trigger                 [screenshot]
SELECT request_id, old_status, new_status, old_closed, new_closed, batch_id, changed_at
FROM audit.request_history
ORDER BY changed_at;
