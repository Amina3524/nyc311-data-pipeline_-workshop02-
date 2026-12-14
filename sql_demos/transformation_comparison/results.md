# Transformation comparison — observed results

Workshop 2, CivicPulse NYC 311. Results from the student's PowerShell/psql runs on 14 December 2026, PostgreSQL 16 in Docker. These are recorded observations, not a new benchmark or fabricated terminal log.

## Record and transformation checks

| Metric | KNIME | Manual SQL | Gemini initial | Gemini corrected |
| --- | ---: | ---: | --- | ---: |
| Records after transformation / latest version per key | 45,750 | 45,750 | Failed | 45,750 |
| Monthly groups | 12 | 12 | Not available | 12 |
| Missing requests in KNIME vs raw | 0 | Not directly tested | Not available | Not directly tested |
| Missing months | Not separately measured | Not separately measured | Not available | 0 |
| Month differences vs reference SQL (joined keys) | Not directly tested | Reference | Not available | 0 |
| Agency differences vs reference SQL (joined keys) | Not directly tested | Reference | Not available | 0 |
| KNIME field differences vs expected cleaning rules | 0 | Not directly compared | Not available | Not tested |
| Transformation statement time (ms) | Not measured | 184.838 | Failed | 235.780 |

KNIME batches contained 45,760 rows including 10 simulated updates. The latest record per key was retained in full → November → December order. The field validation compared the 15 original fields for 45,750 records (686,250 values) against PowerShell-computed trim/uppercase expectations, not against an exported SQL result. No missing keys or field differences were found. PowerShell string conversion treats null and empty strings equivalently for this check.

## Monthly counts

| Month | KNIME | Manual SQL | Gemini corrected |
| --- | ---: | ---: | ---: |
| 2024-01 | 3779 | 3779 | 3779 |
| 2024-02 | 3150 | 3150 | 3150 |
| 2024-03 | 3563 | 3563 | 3563 |
| 2024-04 | 3466 | 3466 | 3466 |
| 2024-05 | 3710 | 3710 | 3710 |
| 2024-06 | 4073 | 4073 | 4073 |
| 2024-07 | 3972 | 3972 | 3972 |
| 2024-08 | 3855 | 3855 | 3855 |
| 2024-09 | 4030 | 4030 | 4030 |
| 2024-10 | 4051 | 4051 | 4051 |
| 2024-11 | 3922 | 3922 | 3922 |
| 2024-12 | 4179 | 4179 | 4179 |
| Total | 45750 | 45750 | 45750 |

## Observed psql timings

| Statement | Manual SQL (ms) | Gemini initial (ms) | Gemini corrected (ms) |
| --- | ---: | ---: | ---: |
| CREATE TEMP TABLE raw_comparison | 5.619 | 7.559 | 7.374 |
| CSV import | 102.098 | 86.885 | 105.975 |
| Transformation (CREATE TEMP TABLE AS SELECT) | 184.838 | Failed after 8.363 | 235.780 |
| Count query | 20.891 | — | 74.729 |
| Monthly aggregation | 18.886 | — | 11.289 |
| Month/agency comparison | — | — | 379.478 |

The corrected Gemini transformation took about 27.6% longer in these individual runs. This is not a reliable performance ranking: only one successful run per SQL variant was recorded, and the count queries differ. KNIME was not timed.

## Initial Gemini failure

```text
COPY 45750
ERROR:  invalid value "T0" for "HH24"
DETAIL:  Value must be an integer.
```

The input contains timestamps such as `2024-01-01T00:13:42.000`, but the original query expected a space-delimited timestamp mask. After feedback, the corrected query used a native timestamp cast and successfully processed the data. The final validation returned zero month and agency differences for the joined records.

## Interpretation and limitations

KNIME provides visual inspection of transformations and is useful for batch preparation. SQL provides a compact, versionable database implementation. Gemini generated valid SQL syntax but initially failed on real data. Human feedback and execution validation resolved the observed failure. Both Gemini variants convert empty strings to NULL, unlike the reference TRIM expression. Native timestamp casts can still fail on malformed dates; the corrected variant does not support the original American date branch. Both default TRIM and BTRIM remove ordinary spaces rather than all possible whitespace. Full Gemini/reference field equivalence and direct SQL/KNIME field equivalence were not established. This is one dataset and one LLM interaction; do not generalize the timing or error rate to other models or datasets.
