-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 13: Indexing and query optimization
--   Part A - create the production indexes (7 indexes)
--   Part B - before/after comparison with EXPLAIN ANALYZE on a large
--            copy of the data (200 000 participants, 400 000 registrations)
--   Part C - effect of indexes on data modification (INSERT cost)
-- Primary keys and UNIQUE constraints already have implicit B-tree
-- indexes (e.g. uq_reg_participant_event, uq_ticket_code).
-- =====================================================================

SET client_encoding = 'UTF8';

-- =====================================================================
-- PART A - PRODUCTION INDEXES
-- =====================================================================

-- I1. Composite index: "registrations of event X with status Y" is the
--     most frequent query (check-in lists, attendance reports, views).
CREATE INDEX IF NOT EXISTS idx_registration_event_status
    ON registration (event_id, status);

-- I2. Foreign-key index: ticket -> registration (joins in almost every
--     report, cancellation procedure). PostgreSQL does NOT index FKs
--     automatically.
CREATE INDEX IF NOT EXISTS idx_ticket_registration
    ON ticket (registration_id);

-- I3. Foreign-key index: payment -> registration (financial views,
--     fn_event_revenue, fn_participant_total_spent).
CREATE INDEX IF NOT EXISTS idx_payment_registration
    ON payment (registration_id);

-- I4. Expression index: case-insensitive e-mail lookup used by the
--     login page and sp_register_participant (lower(email) = ...).
CREATE INDEX IF NOT EXISTS idx_participant_lower_email
    ON participant (lower(email));

-- I5. Composite index for searching participants by name
--     (customer support screen: WHERE last_name = ? AND first_name = ?).
CREATE INDEX IF NOT EXISTS idx_participant_name
    ON participant (last_name, first_name);

-- I6. Range index on event start time (upcoming events, calendars,
--     fn_events_by_city) together with the venue for overlap checks.
CREATE INDEX IF NOT EXISTS idx_event_venue_start
    ON event (venue_id, start_datetime);

-- I7. Partial index: only PENDING payments (a small subset) are scanned
--     daily by the finance team to chase unpaid bank transfers.
CREATE INDEX IF NOT EXISTS idx_payment_pending_date
    ON payment (payment_date)
    WHERE payment_status = 'PENDING';

ANALYZE;

-- List all indexes of the schema
SELECT tablename, indexname, indexdef
FROM   pg_indexes
WHERE  schemaname = 'public'
ORDER  BY tablename, indexname;

-- On the small sample tables the planner may still prefer a sequential
-- scan, because reading a few pages sequentially is cheaper than an
-- index lookup. Example (I7 is chosen because the partial index is tiny):
EXPLAIN
SELECT payment_id, registration_id, amount, payment_date
FROM   payment
WHERE  payment_status = 'PENDING' AND payment_date < DATE '2026-12-12';

-- =====================================================================
-- PART B - BEFORE / AFTER COMPARISON ON A LARGE DATA SET
-- The tables are cloned into schema perf_demo and filled with synthetic
-- rows so that the effect of the indexes becomes measurable.
-- =====================================================================
DROP SCHEMA IF EXISTS perf_demo CASCADE;
CREATE SCHEMA perf_demo;

CREATE TABLE perf_demo.participant AS
SELECT g AS participant_id,
       (ARRAY['Ahmet','Ayse','Mehmet','Zeynep','Can','Elif','Emre','Selin'])[1 + g % 8] AS first_name,
       'Surname' || (g % 5000)                                                     AS last_name,
       'user' || g || '@mail' || (g % 50) || '.com'                                AS email,
       1 + g % 10                                                                  AS city_id
FROM   generate_series(1, 200000) g;

CREATE TABLE perf_demo.registration AS
SELECT row_number() OVER ()                          AS registration_id,
       p                                              AS participant_id,
       1 + (p * 7 + k * 13) % 30                      AS event_id,
       (ARRAY['CONFIRMED','ATTENDED','CANCELLED','PENDING','NO_SHOW'])[1 + (p + k) % 5] AS status,
       TIMESTAMP '2026-01-01' + ((p * k) % 340) * INTERVAL '1 day' AS registration_date
FROM   generate_series(1, 200000) p, generate_series(1, 2) k;

ALTER TABLE perf_demo.participant  ADD PRIMARY KEY (participant_id);
ALTER TABLE perf_demo.registration ADD PRIMARY KEY (registration_id);
ANALYZE perf_demo.participant;
ANALYZE perf_demo.registration;

SELECT (SELECT COUNT(*) FROM perf_demo.participant)  AS participants,
       (SELECT COUNT(*) FROM perf_demo.registration) AS registrations;

-- ---------------------------------------------------------------------
-- Test 1: case-insensitive e-mail lookup  (index I4)
-- ---------------------------------------------------------------------
-- BEFORE
EXPLAIN ANALYZE
SELECT * FROM perf_demo.participant WHERE lower(email) = 'user123456@mail6.com';

CREATE INDEX perf_idx_participant_lower_email ON perf_demo.participant (lower(email));
ANALYZE perf_demo.participant;

-- AFTER
EXPLAIN ANALYZE
SELECT * FROM perf_demo.participant WHERE lower(email) = 'user123456@mail6.com';

-- ---------------------------------------------------------------------
-- Test 2: confirmed registrations of one event  (index I1)
-- ---------------------------------------------------------------------
-- BEFORE
EXPLAIN ANALYZE
SELECT COUNT(*) FROM perf_demo.registration WHERE event_id = 8 AND status = 'CONFIRMED';

CREATE INDEX perf_idx_registration_event_status ON perf_demo.registration (event_id, status);
ANALYZE perf_demo.registration;

-- AFTER
EXPLAIN ANALYZE
SELECT COUNT(*) FROM perf_demo.registration WHERE event_id = 8 AND status = 'CONFIRMED';

-- ---------------------------------------------------------------------
-- Test 3: name search  (index I5)
-- ---------------------------------------------------------------------
-- BEFORE
EXPLAIN ANALYZE
SELECT participant_id, email FROM perf_demo.participant
WHERE  last_name = 'Surname4321' AND first_name = 'Elif';

CREATE INDEX perf_idx_participant_name ON perf_demo.participant (last_name, first_name);
ANALYZE perf_demo.participant;

-- AFTER
EXPLAIN ANALYZE
SELECT participant_id, email FROM perf_demo.participant
WHERE  last_name = 'Surname4321' AND first_name = 'Elif';

-- ---------------------------------------------------------------------
-- Test 4: join participant -> registrations of one person  (FK index,
--         same idea as I2 / I3)
-- ---------------------------------------------------------------------
-- BEFORE
EXPLAIN ANALYZE
SELECT p.email, r.event_id, r.status
FROM   perf_demo.participant p
JOIN   perf_demo.registration r ON r.participant_id = p.participant_id
WHERE  p.participant_id = 4242;

CREATE INDEX perf_idx_registration_participant ON perf_demo.registration (participant_id);
ANALYZE perf_demo.registration;

-- AFTER
EXPLAIN ANALYZE
SELECT p.email, r.event_id, r.status
FROM   perf_demo.participant p
JOIN   perf_demo.registration r ON r.participant_id = p.participant_id
WHERE  p.participant_id = 4242;

-- ---------------------------------------------------------------------
-- Test 5: a LOW-SELECTIVITY index - status has only 5 values, so every
--         value matches about 20 % of the rows (80 000 of 400 000).
--         The planner may switch to a bitmap scan, but the gain is far
--         smaller than in tests 1-4 while the index still costs storage
--         and slows down every INSERT/UPDATE (see Part C). Such an index
--         is therefore NOT created on the production table.
-- ---------------------------------------------------------------------
-- BEFORE
EXPLAIN ANALYZE
SELECT COUNT(*) FROM perf_demo.registration WHERE status = 'ATTENDED';

CREATE INDEX perf_idx_registration_status ON perf_demo.registration (status);
ANALYZE perf_demo.registration;

-- AFTER
EXPLAIN ANALYZE
SELECT COUNT(*) FROM perf_demo.registration WHERE status = 'ATTENDED';

-- =====================================================================
-- PART C - COST OF INDEXES FOR DATA MODIFICATION
-- The same 50 000-row INSERT is executed on a table without secondary
-- indexes and on a table with 4 secondary indexes.
-- =====================================================================
CREATE TABLE perf_demo.reg_no_index   (LIKE perf_demo.registration);
CREATE TABLE perf_demo.reg_with_index (LIKE perf_demo.registration);
CREATE INDEX ON perf_demo.reg_with_index (event_id, status);
CREATE INDEX ON perf_demo.reg_with_index (participant_id);
CREATE INDEX ON perf_demo.reg_with_index (status);
CREATE INDEX ON perf_demo.reg_with_index (registration_date);

EXPLAIN (ANALYZE, COSTS OFF)
INSERT INTO perf_demo.reg_no_index   SELECT * FROM perf_demo.registration WHERE registration_id <= 50000;

EXPLAIN (ANALYZE, COSTS OFF)
INSERT INTO perf_demo.reg_with_index SELECT * FROM perf_demo.registration WHERE registration_id <= 50000;

-- Storage used by indexes vs. table
SELECT relname                                   AS object,
       pg_size_pretty(pg_relation_size(oid))     AS size
FROM   pg_class
WHERE  relnamespace = 'perf_demo'::regnamespace AND relkind IN ('r','i')
ORDER  BY pg_relation_size(oid) DESC;

-- Clean up the performance test data
DROP SCHEMA perf_demo CASCADE;

-- =====================================================================
-- Index usage statistics on the production tables
-- =====================================================================
SELECT relname AS table_name, indexrelname AS index_name, idx_scan AS times_used
FROM   pg_stat_user_indexes
WHERE  schemaname = 'public' AND indexrelname LIKE 'idx_%'
ORDER  BY relname, indexrelname;
