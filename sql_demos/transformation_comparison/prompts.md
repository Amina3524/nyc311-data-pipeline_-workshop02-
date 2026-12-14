# Gemini experiment prompts

Provider: Google Gemini. Exact model/version and generation settings were not recorded. The prompts below are the ones supplied for the experiment; the SQL responses are preserved in scripts 02 and 03, wrapped in temporary-table setup and validation queries.

## Initial prompt

I have a PostgreSQL table named raw_comparison containing NYC 311 service requests. All columns are stored as TEXT.

The columns are: unique_key, created_date, closed_date, due_date, agency, agency_name, complaint_type, descriptor, status, resolution_description, incident_zip, borough, latitude, longitude, open_data_channel_type.

Generate a PostgreSQL SELECT query that:

- Removes leading and trailing whitespace from every column.
- Converts agency codes to uppercase.
- Extracts the creation month from created_date in YYYY-MM format.
- Preserves missing values.
- Preserves all original records and identifiers.
- Does not modify or delete the source data.

Explain the assumptions and limitations of the generated query.

## Feedback prompt

I executed your generated SQL query in PostgreSQL 16 using 45,750 NYC 311 records.

The CSV import succeeded, but the transformation failed with the following error:

ERROR: invalid value "T0" for "HH24"
DETAIL: Value must be an integer.

The actual created_date format in our dataset is:

2024-01-01T00:13:42.000

Please identify the root cause, correct your original SQL query, and explain what assumption caused the failure. Preserve all original transformation requirements and avoid unnecessary complexity.

## Response analysis

The initial response used a CTE, BTRIM/NULLIF and two regex branches with TO_TIMESTAMP. The format mask did not account for the ISO T separator. The corrected response used a native TIMESTAMP cast and TO_CHAR for the ISO-like branch, omitting the American-format branch. Both responses convert empty strings to NULL. Their SQL is preserved without changing the generated SELECT logic. The reported execution evidence is in results.md.
