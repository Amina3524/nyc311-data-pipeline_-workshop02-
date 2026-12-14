# Data Preparation and Analytics

## 1. KNIME Data Preparation

The workflow is available in:
knime/CivicPulse_Data_Preparation.knwf

Transformations:
- Removal of surrounding whitespace.
- Agency code standardization.
- Creation month extraction.
- Full and incremental batch generation.
- Simulation of 10 updates to existing requests.

## 2. Generated Batches

| Batch | Records |
|---|---:|
| FULL_2024_01_10 | 37649 |
| INC_2024_11 | 3927 |
| INC_2024_12 | 4184 |
| Total | 45760 |

Unique requests: 45750.
Simulated updates: 10.

## 3. KNIME Execution Instructions

1. Import the KNWF workflow into KNIME.
2. Configure the Local File System Connector with your WS2 directory.
3. Verify the CSV Reader input path.
4. Configure the three CSV Writers with your local output paths.
5. Select Overwrite and enable column headers.
6. Execute the workflow.

Manual path configuration is required on another computer.

## 4. Advanced SQL Analytics

- Agency monthly performance.
- Monthly growth and agency rankings.
- Workload share and closure rates.
- Backlog aging materialized view.
- Complaint ranking evolution materialized view.

## 5. Power BI Dashboard

The dashboard contains five operational pages:

- Overview
- Geography
- Performance
- Agency Performance
- Complaints and Backlog

The dashboard uses PostgreSQL analytics views.

Database: nyc311
Host: localhost
Port: 5433
User: powerbi_reader

Database credentials must be configured locally.

The dataset is a sample and does not represent total NYC 311 activity.

## 6. Transformation Comparison

| Indicator | Result |
|---|---:|
| Records compared | 45750 |
| KNIME field values checked against cleaning rules | 686250 |
| Missing KNIME records | 0 |
| KNIME field differences | 0 |
| Manual SQL transformation time | 184.838 ms |
| Corrected Gemini transformation time | 235.780 ms |
| Gemini month differences | 0 |
| Gemini agency differences | 0 |

The initial Gemini query failed because of an incorrect
timestamp format assumption. After execution feedback,
the corrected query succeeded.

The SQL timings are individual measurements, not a
statistically reliable performance benchmark.

Full field equivalence for Gemini was not established.

Reproduction scripts and prompts:
sql_demos/transformation_comparison/

## 7. Known Limitations

- KNIME paths require manual configuration.
- Materialized views require refreshing after data loading.
- Pipeline monitoring depends on the quality and audit layers.
- Full end-to-end Airflow integration remains to be validated.
- LLM-generated transformations require human validation.
