-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 01: Database creation
-- Run as a superuser while connected to the default "postgres" database:
--     psql -U postgres -f 01_database_creation.sql
-- =====================================================================

-- Terminate other connections so the database can be recreated cleanly
SELECT pg_terminate_backend(pid)
FROM   pg_stat_activity
WHERE  datname = 'event_mgmt' AND pid <> pg_backend_pid();

DROP DATABASE IF EXISTS event_mgmt;

CREATE DATABASE event_mgmt
    WITH ENCODING   = 'UTF8'
         TEMPLATE   = template0
         CONNECTION LIMIT = 100;

COMMENT ON DATABASE event_mgmt IS
    'CMPE3111 Group 10 - Event and Conference Management System';

-- Switch to the new database (psql meta-command)
\connect event_mgmt

SET client_encoding = 'UTF8';
-- All business timestamps are stored as TIMESTAMP (local Istanbul time)
ALTER DATABASE event_mgmt SET datestyle TO 'ISO, DMY';
