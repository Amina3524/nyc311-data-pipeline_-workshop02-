-- =====================================================================
-- 06_transaction_demos.sql  —  Course 05 IN ACTION                 (Member 2)
--
-- 4 short demos for the report and the presentation, all on the real
-- pipeline. Each one shows ONE idea of the course "Concurrent access and
-- transaction management".
-- Run them in pgAdmin (nyc311, localhost:5433, login postgres).
-- Take a screenshot of each result.
--
--   Demo 1  Durability: COMMIT inside a procedure keeps the evidence
--   Demo 2  Atomicity: a crash in the middle of load_full changes nothing (ROLLBACK)
--   Demo 3  Locks: the second writer waits                  (2 windows)
--   Demo 4  Isolation: unrepeatable read                    (2 windows)
--
-- Rollback to a savepoint is used inside load_full / load_incremental
-- (their BEGIN ... EXCEPTION block).
-- =====================================================================


-- =====================================================================
-- DEMO 1 — Durability: COMMIT inside a procedure keeps the evidence
-- FAULTY_01 is refused (50 % bad rows). The procedure fails, BUT the
-- rejected rows and the FAILED line stay, because run_checks COMMITs them
-- before raising the error.
-- Before: scripts/load_test_file.sql (FAULTY_01 in staging).
-- =====================================================================
CALL quality.run_checks('FAULTY_01');        -- run ALONE. expected: ERROR ... refused (rule T02)

SELECT count(*) AS rejected_rows_kept
FROM quality.rejected WHERE batch_id = 'FAULTY_01';                         -- 20
SELECT run_id, step, status, left(error_message, 60) AS error
FROM audit.pipeline_run WHERE batch_id = 'FAULTY_01'
ORDER BY run_id DESC LIMIT 1;                                               -- run_checks | FAILED
SELECT count(*) AS loadable_rows
FROM staging.stg_311_clean WHERE batch_id = 'FAULTY_01';                    -- 0: nothing can be loaded
-- Course: once committed, a change survives what happens next (durability).


-- =====================================================================
-- DEMO 2 — A crash in the middle of load_full changes nothing
-- We plant a "bomb": a temporary trigger that raises an error when request
-- 80000050 is inserted, i.e. AFTER load_full has already emptied core.
-- Before: TEST_100 checked and loaded (89 rows in core).
-- Run the blocks ONE BY ONE.
-- =====================================================================
-- 5a. the bomb
CREATE OR REPLACE FUNCTION core.fn_demo_crash() RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.request_id = 80000050 THEN
        RAISE EXCEPTION 'simulated crash while loading request %', NEW.request_id;
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER trg_demo_crash BEFORE INSERT ON core.service_request
    FOR EACH ROW EXECUTE FUNCTION core.fn_demo_crash();

-- 5b. before
SELECT count(*) AS requests_before FROM core.service_request;               -- 89

-- 5c. the load (run ALONE)
CALL core.load_full('TEST_100');
-- expected: ERROR load_full(TEST_100) failed: simulated crash while loading request 80000050

-- 5d. after: the TRUNCATE was cancelled too
SELECT count(*) AS requests_after FROM core.service_request;                -- still 89
SELECT step, status, left(error_message, 60) AS error
FROM audit.pipeline_run WHERE step = 'load_full' ORDER BY run_id DESC LIMIT 1;   -- FAILED, with the reason

-- 5e. remove the bomb (do not forget!)
DROP TRIGGER trg_demo_crash ON core.service_request;
DROP FUNCTION core.fn_demo_crash();
-- Course: atomicity. load_full is "all or nothing": core is never left empty or half loaded.


-- =====================================================================
-- DEMO 3 — Locks: the second writer waits (prevents the LOST UPDATE)
-- Open a SECOND Query Tool window (Tools > Query Tool) on nyc311.
-- Follow the steps in order, in the window indicated.
-- =====================================================================
-- [Window 1] step 1: start a change, do NOT commit yet
BEGIN;
UPDATE core.service_request SET resolution_description = 'Written by window 1'
 WHERE request_id = 80000002;

-- [Window 2] step 2: try to change the SAME request  ->  it WAITS (the spinner turns)
--   UPDATE core.service_request SET resolution_description = 'Written by window 2'
--    WHERE request_id = 80000002;

-- [Window 1] step 3: see who waits for whom
SELECT pid, state, wait_event_type, left(query, 60) AS query
FROM pg_stat_activity
WHERE datname = 'nyc311' AND wait_event_type = 'Lock';     -- window 2 is waiting for a Lock

-- [Window 1] step 4: finish  ->  window 2 continues immediately
COMMIT;

-- [any window] step 5: the last writer wins, but NOTHING was lost silently:
SELECT request_id, resolution_description FROM core.service_request WHERE request_id = 80000002;
-- "Written by window 2": window 2 waited, then wrote after window 1 (one after the other).
-- Course: two-phase locking. Without the lock, both could read the old value and one
-- update would overwrite the other without knowing it (lost update).
-- Our load_incremental takes LOCK TABLE ... SHARE ROW EXCLUSIVE: a second load waits,
-- and Power BI (readers) is never blocked.
-- Restore the value afterwards: run scripts/load_test_file.sql, run_checks and load_full.


-- =====================================================================
-- DEMO 4 — Isolation: unrepeatable read (2 windows)
-- READ COMMITTED (PostgreSQL default): the same SELECT can give 2 answers
-- inside one transaction. REPEATABLE READ: always the same answer.
-- =====================================================================
-- [Window 1] step 1
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT status FROM core.service_request WHERE request_id = 80000003;   -- e.g. Closed

-- [Window 2] step 2 (autocommit: saved at once)
--   UPDATE core.service_request SET status = 'In Progress' WHERE request_id = 80000003;

-- [Window 1] step 3: same query, same transaction
SELECT status FROM core.service_request WHERE request_id = 80000003;   -- In Progress: it changed!
COMMIT;

-- Now the same with REPEATABLE READ:
-- [Window 1]  BEGIN ISOLATION LEVEL REPEATABLE READ;
--             SELECT status FROM core.service_request WHERE request_id = 80000003;   -- In Progress
-- [Window 2]  UPDATE core.service_request SET status = 'Closed' WHERE request_id = 80000003;
-- [Window 1]  SELECT status FROM core.service_request WHERE request_id = 80000003;   -- still In Progress
--             COMMIT;
--             SELECT status FROM core.service_request WHERE request_id = 80000003;   -- Closed (now visible)
-- Course: isolation levels and the "unrepeatable read" problem. PostgreSQL gives
-- REPEATABLE READ with a snapshot (MVCC): readers see a frozen picture of the data.
-- Restore afterwards: load_test_file.sql, run_checks, load_full.
