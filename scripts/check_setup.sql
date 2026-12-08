-- =====================================================================
-- check_setup.sql  —  "is my environment correct?"  (everyone, after the first start)
-- pgAdmin -> database nyc311 (localhost:5433), login postgres. Run all (F5),
-- then compare each result with the expected value in the comment.
-- =====================================================================

-- 1. The 5 schemas                                       expected: 5 rows
SELECT schema_name FROM information_schema.schemata
WHERE schema_name IN ('staging', 'quality', 'core', 'audit', 'analytics')
ORDER BY 1;

-- 2. Tables per schema                                   expected: audit 2, core 4, quality 3, staging 2
SELECT table_schema, COUNT(*) AS tables
FROM information_schema.tables
WHERE table_schema IN ('staging', 'quality', 'core', 'audit') AND table_type = 'BASE TABLE'
GROUP BY table_schema ORDER BY 1;

-- 3. The 4 domains                                       expected: 4 rows
SELECT n.nspname || '.' || t.typname AS domain
FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
WHERE t.typtype = 'd' AND n.nspname = 'core' ORDER BY 1;

-- 4. The 4 pipeline routines                             expected: 4 rows
SELECT n.nspname || '.' || p.proname AS routine,
       CASE p.prokind WHEN 'p' THEN 'procedure' ELSE 'function' END AS kind
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE (n.nspname, p.proname) IN (('quality', 'run_checks'), ('core', 'load_full'),
                                 ('core', 'load_incremental'), ('analytics', 'fn_refresh'))
ORDER BY 1;

-- 5. Logins and their group role                         expected: 4 rows, can_login = true
SELECT m.rolname AS login, g.rolname AS group_role, m.rolcanlogin AS can_login
FROM pg_roles m
JOIN pg_auth_members am ON am.member = m.oid
JOIN pg_roles g ON g.oid = am.roleid
WHERE m.rolname IN ('airflow_loader', 'powerbi_reader', 'auditor', 'nypd_viewer')
ORDER BY 1;

-- 6. The 2 settings                                      expected: max_error_pct 10, min_created_date 2010-01-01
SELECT key, value FROM quality.config ORDER BY key;

-- 7. A stub answers                                      expected: NOTICE "... not implemented yet"
CALL core.load_full('CHECK_SETUP');

-- 8. A domain refuses a bad value                        expected: ERROR ... violates check constraint "zip_code_check"
--    (run this line alone; it is SUPPOSED to fail)
-- INSERT INTO core.location (incident_zip, borough) VALUES ('1234', 'BROOKLYN');
