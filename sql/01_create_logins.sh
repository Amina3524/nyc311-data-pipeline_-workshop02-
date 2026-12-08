#!/bin/bash
# =====================================================================
# 01_create_logins.sh  —  creates the 4 logins, with passwords read from .env
#
# Runs automatically at the first "docker compose up -d", right after
# 00_contract.sql (which created the group roles).
# Why a shell script and not a .sql file: a .sql file would have to contain
# the passwords, and it is committed to Git. Here the passwords come from
# environment variables that docker-compose.yml reads from .env (never committed).
#
# Run it again by hand (e.g. after changing a password in .env):
#   docker compose up -d                      (so the container gets the new .env values)
#   docker compose exec postgres bash /docker-entrypoint-initdb.d/01_create_logins.sh
# =====================================================================
set -euo pipefail

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
     -v pipeline_pw="$PIPELINE_DB_PASSWORD" \
     -v bi_pw="$BI_DB_PASSWORD" \
     -v auditor_pw="$AUDITOR_DB_PASSWORD" \
     -v viewer_pw="$AGENCY_VIEWER_DB_PASSWORD" <<'EOSQL'
-- The list of logins: name, password (from .env), group role (from 00_contract.sql)
CREATE TEMP TABLE wanted_login (login TEXT, pw TEXT, grp TEXT);
INSERT INTO wanted_login VALUES
    ('airflow_loader', :'pipeline_pw', 'pipeline_role'),
    ('powerbi_reader', :'bi_pw',       'analyst_role'),
    ('auditor',        :'auditor_pw',  'auditor_role'),
    ('nypd_viewer',    :'viewer_pw',   'agency_viewer_role');

-- format(%I, %L) quotes names and values safely (no SQL injection; Course 04)
SELECT format('CREATE ROLE %I LOGIN IN ROLE %I', login, grp)
FROM wanted_login w
WHERE NOT EXISTS (SELECT 1 FROM pg_roles r WHERE r.rolname = w.login)
\gexec

-- (re)set the password, so changing .env and rerunning this script works
SELECT format('ALTER ROLE %I WITH LOGIN PASSWORD %L', login, pw)
FROM wanted_login
\gexec

-- only these logins (and the admin) may connect to the database
SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', current_database())
\gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', current_database(), login)
FROM wanted_login
\gexec
EOSQL

echo "01_create_logins.sh: logins airflow_loader, powerbi_reader, auditor, nypd_viewer are ready."
