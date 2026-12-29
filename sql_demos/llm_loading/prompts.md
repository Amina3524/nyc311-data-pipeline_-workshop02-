# Experiment 3 — Prompts given to Gemini (loading procedures)

Model: [Gemini model name] — date of the test: [date]

## Context given first

```
I use PostgreSQL 16. Here are my tables:
- staging.stg_311_clean(row_num BIGINT, batch_id TEXT, request_id BIGINT, created_date TIMESTAMP,
  closed_date TIMESTAMP, due_date TIMESTAMP, status TEXT, channel TEXT, resolution_description TEXT,
  latitude NUMERIC, longitude NUMERIC, agency_code TEXT, agency_name TEXT, complaint_type TEXT,
  descriptor TEXT, incident_zip TEXT, borough TEXT, dq_warnings TEXT[], is_loadable BOOLEAN)
- core.agency(agency_code VARCHAR(20) PK, agency_name TEXT)
- core.complaint_type(complaint_type_id SERIAL PK, complaint_type TEXT, descriptor TEXT, UNIQUE(complaint_type, descriptor))
- core.location(location_id SERIAL PK, incident_zip TEXT, borough TEXT, UNIQUE(incident_zip, borough))
- core.service_request(request_id BIGINT PK, created_date, closed_date, due_date, status VARCHAR(30),
  channel VARCHAR(20), resolution_description, latitude, longitude, agency_code FK, complaint_type_id FK,
  location_id FK, batch_id TEXT, loaded_at, updated_at, dq_warnings TEXT[])
- audit.pipeline_run(run_id, batch_id, step, mode, status, rows_read, rows_inserted, rows_updated,
  rows_unchanged, started_at, ended_at, error_message)
```

## P1 — Incremental load

Write a PL/pgSQL procedure core.load_incremental(p_batch_id TEXT) that loads the rows of
staging.stg_311_clean where batch_id = p_batch_id and is_loadable into core: first the 3 dimension
tables, then core.service_request. A request that already exists must be updated, not duplicated.
Loading the same batch twice must not change anything. Return the number of inserted and updated rows.

## P2 — Full load with transaction safety

Write a PL/pgSQL procedure core.load_full(p_batch_id TEXT) that empties core.service_request and
reloads the batch. If anything fails, the table must not stay empty. Log the start and the result
(SUCCESS or FAILED with the error message) in audit.pipeline_run, and make the failure visible to Airflow.

## P3 — History trigger

Write a trigger on core.service_request that records in a table audit.request_history the old and new
status and closed_date each time a request changes status or closing date.

## Round 2 — Error feedback (same chat)

```
When I ran your code on my database, I got these errors:
ERROR: procedure core.load_incremental(unknown) is not unique
ERROR: new row for relation "pipeline_run" violates check constraint "pipeline_run_mode_check"
ERROR: new row for relation "pipeline_run" violates check constraint "pipeline_run_step_check"
ERROR: column "old_closed_date" of relation "request_history" does not exist

Constraints: audit.pipeline_run.mode must be 'FULL' or 'INCR';
step must be 'run_checks', 'load_full', 'load_incremental' or 'refresh_analytics'.
audit.request_history(history_id, request_id, old_status, new_status, old_closed,
new_closed, batch_id, changed_by, changed_at).
The procedures must keep the signature core.load_incremental(p_batch_id TEXT) and
core.load_full(p_batch_id TEXT). Please correct your code.
```
