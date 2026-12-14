# CivicPulse — Visual, SQL and LLM-assisted transformations

This folder records the Workshop 2 transformation experiment, separate from the production pipeline. It does not change the staging, quality, core, audit or analytics schemas, nor does it modify the dashboard. SQL tables are temporary and disappear when each psql session closes.

## Contents

- `01_manual_sql.sql`: reference cleaning and month extraction.
- `02_gemini_initial.sql`: original Gemini query, expected to fail on the workshop timestamp format. Kept deliberately unchanged.
- `03_gemini_corrected.sql`: Gemini's corrected query and month/agency comparison.
- `04_validate_knime.ps1`: reconstruct the latest version of each request from the KNIME batches and check expected cleaned values.
- `prompts.md`: initial prompt, feedback and response analysis.
- `results.md`: observed results, timings, failure and limitations.

## Reproduce locally

Prerequisites: Windows PowerShell, Docker Compose with the `postgres` service running, PostgreSQL database `nyc311`, and the raw sample in `data/raw/`. The KNIME validation additionally needs the three generated batches in `data/incoming/`. The dataset is not included in this folder; use the same workshop sample (45,750 records). Run from WS2 repository root.

```powershell
docker compose cp ".\data\raw\raw_311_2024_sample.csv" postgres:/tmp/civicpulse_raw_comparison.csv
```

Run each script in its own session:

```powershell
Get-Content -Raw .\sql_demos\transformation_comparison\01_manual_sql.sql | docker compose exec -T postgres psql -U postgres -d nyc311 -v ON_ERROR_STOP=1
```

```powershell
Get-Content -Raw .\sql_demos\transformation_comparison\02_gemini_initial.sql | docker compose exec -T postgres psql -U postgres -d nyc311 -v ON_ERROR_STOP=1
```

The second command should fail with `invalid value "T0" for "HH24"` on the original dataset; this is part of the experiment. Continue with the corrected query in a new session.

```powershell
Get-Content -Raw .\sql_demos\transformation_comparison\03_gemini_corrected.sql | docker compose exec -T postgres psql -U postgres -d nyc311 -v ON_ERROR_STOP=1
```

To validate KNIME outputs:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\sql_demos\transformation_comparison\04_validate_knime.ps1
```

Expected: 45,750 unique requests and the 12 monthly counts recorded in `results.md`. The initial Gemini failure is intentional. Timings vary across runs. The PowerShell validation reuses the observed experiment's rules and is not a direct SQL export comparison. Preserve the actual screenshots/terminal logs separately if required by the report.

Optional cleanup after the experiment (only the copied temporary CSV in the container):

```powershell
docker compose exec -T postgres rm -f /tmp/civicpulse_raw_comparison.csv
```
