# Experiment 3 — Results (Gemini vs team loading procedures)

Test data: TEST_100 (100 rows, 89 loadable after quality checks), on a separate copy of the
database that also contains the team's objects.

## Round 1 — first answer, unmodified

| Component | Result |
|---|---|
| load_incremental | `procedure core.load_incremental(unknown) is not unique`, then `violates check constraint "pipeline_run_mode_check"` |
| load_full | `violates check constraint "pipeline_run_step_check"` |
| history trigger | `column "old_closed_date" of relation "request_history" does not exist` |

## Round 2 — after error feedback

| Test | Expected | Gemini round 2 |
|---|---|---|
| Installs | yes | yes (4 errors fixed) |
| First load | 89 inserted | 89 inserted |
| Same batch again | 0 / 0 | 0 / 0 |
| One request changed | 1 updated, 1 history row | 1 updated, **2 history rows** (second trigger next to the team's) |
| Full load | SUCCESS | never succeeds: "cannot commit while a subtransaction is active" |
| Crash during the load | FAILED row in the audit log | no audit row (rolled back) |
| Batch refused by the checks (FAULTY_01) | refused | SUCCESS with 0 rows |
| Batch never checked | refused | SUCCESS with 0 rows |
| 27-character channel | rejected by quality rule V06 | silently cut to 20 characters |
| Two loads at once | second one waits (lock) | not protected |

Decision: no generated code adopted; the team procedures (sql/03_core_loading.sql) were kept and
validated on the real batches (45,750 requests, 10 updates, no duplicates).
