# Expected results of the shared test files

Use these files to test your part **alone**, without waiting for the others. If your numbers differ, something in your part (or in the contract) is wrong.

## TEST_100 (`data/test_batches/TEST_100.csv`, loaded with `core.load_full`)

**Overall counts**

| Check | Expected |
|---|---|
| rows in staging.stg_311 | **100** |
| `run_checks`: rows_read / rows_rejected / rows_warning | **100 / 11 / 5** (status SUCCESS: 8 ERROR rows = 8 % < 10 %; the 3 duplicates are not counted) |
| `load_full`: rows_inserted | **89** |
| rows in quality.rejected | **11** (one per rejected row; each breaks exactly one rule) |

**Rejected rows (11)**

| request (`unique_key`) | Rule |
|---|---|
| (empty) | C01 |
| `ABC-123` | V01 |
| 80000023 | C02 |
| 80000024 | V02 |
| 80000025 | T01 |
| 80000026 | C03 |
| 80000027 | C04 |
| 80000040 | V03 (status of 49 characters, the column allows 30) |
| 80000031, 80000032, 80000033 (older copies) | U01 |

**Loaded with a warning (5)**

| request_id | Warning | What happens |
|---|---|---|
| 80000011 | K01 | kept as is |
| 80000012 | K02 | kept as is |
| 80000013 | V04 | borough = Unspecified |
| 80000014 | V05 | ZIP = Unknown |
| 80000015 | A01 | latitude/longitude = NULL |

**Fixed values (loaded normally)**

| request_id | In the file | In core |
|---|---|---|
| 80000001 | `  brooklyn ` | BROOKLYN |
| 80000002 | ` hpd` | HPD |
| 80000003 | ZIP `11373-0042` | 11373 |
| 80000004 | `03/02/2024 02:00:00 AM` | 2024-03-02 02:00:00 |
| 80000005 | `CLOSED` | Closed |
| 80000006 | empty descriptor | Unspecified |
| 80000007 | channel `online` | ONLINE |

**Duplicates:** 80000031, 80000032 and 80000033 are loaded with resolution "Updated: the agency inspected again." (the newest copy wins).

**Run it twice:** same results. The second run_checks replaces the first results, and load_full rebuilds the same 89 rows.

## FAULTY_01 (`data/test_batches/FAULTY_01.csv`)

| Check | Expected |
|---|---|
| `run_checks` | **FAILED**, error `T02: 20 of 40 rows (50.0 %) break an ERROR rule; the limit is 10 %` |
| quality.rejected | **20** rows, rule V02 (kept for analysis) |
| core.service_request | **unchanged** (no row with batch_id FAULTY_01) |
| Airflow | `run_quality_checks` red, file moved to `data/failed/` |

## INC_BAD_COLUMNS (`data/test_batches/INC_BAD_COLUMNS.csv`)

| Check | Expected |
|---|---|
| Airflow `check_file` | refused: the column `agency` is missing |
| staging, quality, core | **unchanged** (the file never reaches the database) |
| file | moved to `data/failed/` |

## Coverage

TEST_100 covers **all 19 rules**: every rule is broken by at least one row, and each broken row breaks only one rule
(T02 is covered by FAULTY_01; the file structure check by INC_BAD_COLUMNS).

## Real batches (filled in when Member 1 produces them)

| Batch | Expected |
|---|---|
| FULL_2024_01_10 | inserted = all loadable rows |
| INC_2024_11 | updated = number of modified records printed by Member 1's batch script |
| INC_2024_11 again | **0 inserted, 0 updated** (rerun without duplicates) |
| INC_2024_12 | updated = its number of modified records |
| `SELECT COUNT(*) FROM audit.request_history` | sum of the two modified numbers |
