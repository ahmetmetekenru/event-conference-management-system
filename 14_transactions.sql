-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 14: Transaction management and concurrency
--
-- PART 1 (runs top-to-bottom in one session)
--   TX1  Ticket purchase - BEGIN ... COMMIT (atomicity, consistency)
--   TX2  Purchase for a sold-out event - error -> ROLLBACK
--   TX3  Group booking with SAVEPOINT / ROLLBACK TO SAVEPOINT
--   TX4  Price change rejected by the manager - explicit ROLLBACK
--   TX5  Event cancellation - many tables changed all-or-nothing
--   TX6  Consistent financial report - SERIALIZABLE READ ONLY
-- PART 2 (two sessions; open two psql / pgAdmin query windows)
--   CC1  Overselling the last seat - prevented with SELECT ... FOR UPDATE
--   CC2  Non-repeatable read: READ COMMITTED vs REPEATABLE READ
--   CC3  Concurrent update under REPEATABLE READ -> serialization failure
--   CC4  Deadlock between two ticket agents
--   (recorded output of PART 2 with two real connections: see the
--    comment block "EXECUTION EVIDENCE" at the end of this file)
--
-- ACID in this system
--   Atomicity  : registration + tickets + payment are saved together or not at all
--   Consistency: constraints and triggers (quota, status rules) hold after every commit
--   Isolation  : concurrent agents do not see half-finished sales; locks prevent overselling
--   Durability : after COMMIT the sale survives a crash (WAL); see backup file 15
-- =====================================================================

SET client_encoding = 'UTF8';

-- =====================================================================
-- TX1 - Successful ticket purchase (explicit transaction)
-- A participant who has not registered for the Film Music Orchestra
-- Night (event 29) yet buys a General Admission ticket.
-- =====================================================================
SELECT ticket_type_id, type_name, sold_count FROM ticket_type WHERE event_id = 29;

BEGIN;   -- default isolation level READ COMMITTED

INSERT INTO registration (participant_id, event_id, status)
SELECT MIN(p.participant_id), 29, 'CONFIRMED'
FROM   participant p
WHERE  NOT EXISTS (SELECT 1 FROM registration r
                   WHERE r.participant_id = p.participant_id AND r.event_id = 29)
RETURNING registration_id, participant_id, event_id, status;

INSERT INTO ticket (registration_id, ticket_type_id, ticket_code, purchase_price)
VALUES (currval('registration_registration_id_seq'),
        (SELECT ticket_type_id FROM ticket_type WHERE event_id = 29 AND type_name = 'General Admission'),
        NULL, NULL)                      -- code and price are filled by trigger T2
RETURNING ticket_id, ticket_code, purchase_price;

INSERT INTO payment (registration_id, amount, payment_method, payment_status, transaction_ref)
SELECT registration_id, SUM(purchase_price), 'CREDIT_CARD', 'COMPLETED',
       'TXN-TX1-' || registration_id
FROM   ticket WHERE registration_id = currval('registration_registration_id_seq')
GROUP  BY registration_id
RETURNING payment_id, amount, payment_status;

COMMIT;

-- all three rows are now permanent and sold_count was increased by T1
SELECT ticket_type_id, type_name, sold_count FROM ticket_type WHERE event_id = 29;

-- =====================================================================
-- TX2 - Purchase attempt for the SOLD_OUT Kubernetes seminar (event 17)
-- The registration INSERT succeeds, the ticket INSERT is rejected by the
-- trigger, the transaction becomes "aborted" and must be rolled back.
-- Result: NO orphan registration without a ticket is left behind.
-- =====================================================================
SELECT COUNT(*) AS registrations_event_17_before FROM registration WHERE event_id = 17;

BEGIN;
INSERT INTO registration (participant_id, event_id, status)
SELECT MIN(p.participant_id), 17, 'PENDING'
FROM   participant p
WHERE  NOT EXISTS (SELECT 1 FROM registration r WHERE r.participant_id = p.participant_id AND r.event_id = 17)
RETURNING registration_id;
-- EXPECTED ERROR: Trigger: cannot issue a ticket for an event with status SOLD_OUT
INSERT INTO ticket (registration_id, ticket_type_id, ticket_code, purchase_price)
VALUES (currval('registration_registration_id_seq'),
        (SELECT ticket_type_id FROM ticket_type WHERE event_id = 17 AND type_name = 'Standard'), NULL, NULL);
-- EXPECTED ERROR: current transaction is aborted (every statement is refused until ROLLBACK)
SELECT 1;
ROLLBACK;

SELECT COUNT(*) AS registrations_event_17_after FROM registration WHERE event_id = 17;

-- =====================================================================
-- TX3 - Group booking with SAVEPOINT
-- A company books seats for two employees for the ML Ops Workshop
-- (event 19). The second employee is already registered (UNIQUE
-- violation). Only that part is undone; the first booking is kept.
-- =====================================================================
BEGIN;

INSERT INTO registration (participant_id, event_id, status)
SELECT MIN(p.participant_id), 19, 'PENDING'
FROM   participant p
WHERE  NOT EXISTS (SELECT 1 FROM registration r WHERE r.participant_id = p.participant_id AND r.event_id = 19)
RETURNING registration_id, participant_id;

INSERT INTO ticket (registration_id, ticket_type_id, ticket_code, purchase_price)
VALUES (currval('registration_registration_id_seq'),
        (SELECT ticket_type_id FROM ticket_type WHERE event_id = 19 AND type_name = 'Standard'), NULL, NULL)
RETURNING ticket_id, ticket_code, purchase_price;

SAVEPOINT first_employee_done;

-- EXPECTED ERROR: duplicate key value violates unique constraint "uq_reg_participant_event"
INSERT INTO registration (participant_id, event_id, status)
SELECT MIN(participant_id), 19, 'CONFIRMED' FROM registration WHERE event_id = 19;

ROLLBACK TO SAVEPOINT first_employee_done;   -- undo only the failed part

INSERT INTO payment (registration_id, amount, payment_method, payment_status, transaction_ref)
SELECT registration_id, SUM(purchase_price), 'BANK_TRANSFER', 'PENDING', 'TXN-TX3-' || registration_id
FROM   ticket WHERE registration_id = (SELECT MAX(registration_id) FROM registration WHERE event_id = 19)
GROUP  BY registration_id
RETURNING payment_id, amount, payment_status;

COMMIT;

SELECT r.registration_id, r.participant_id, r.status, t.ticket_code, p.amount, p.payment_status
FROM   registration r JOIN ticket t USING (registration_id) JOIN payment p USING (registration_id)
WHERE  r.registration_id = (SELECT MAX(registration_id) FROM registration WHERE event_id = 19);

-- =====================================================================
-- TX4 - Explicit ROLLBACK of a business decision
-- Marketing proposes a 50 % discount on all open events. The manager
-- reviews the effect inside the transaction and rejects it.
-- =====================================================================
SELECT ROUND(AVG(price), 2) AS avg_price_before FROM ticket_type tt
JOIN event e USING (event_id) WHERE e.status = 'OPEN';

BEGIN;
UPDATE ticket_type tt SET price = price * 0.5
FROM   event e WHERE e.event_id = tt.event_id AND e.status = 'OPEN';
SELECT ROUND(AVG(price), 2) AS avg_price_inside_tx FROM ticket_type tt
JOIN event e USING (event_id) WHERE e.status = 'OPEN';
ROLLBACK;     -- decision: rejected

SELECT ROUND(AVG(price), 2) AS avg_price_after_rollback FROM ticket_type tt
JOIN event e USING (event_id) WHERE e.status = 'OPEN';

-- =====================================================================
-- TX5 - Event cancellation (Financial Literacy for Students, event 18)
-- Event, registrations, tickets and payments must change together.
-- REPEATABLE READ guarantees that all statements see the same snapshot.
-- =====================================================================
SELECT e.status AS event_status,
       COUNT(DISTINCT r.registration_id) AS registrations,
       COUNT(t.ticket_id) FILTER (WHERE t.status = 'ACTIVE') AS active_tickets
FROM   event e LEFT JOIN registration r USING (event_id) LEFT JOIN ticket t USING (registration_id)
WHERE  e.event_id = 18 GROUP BY e.status;

BEGIN ISOLATION LEVEL REPEATABLE READ;

SELECT event_id, status FROM event WHERE event_id = 18 FOR UPDATE;   -- lock the event row

UPDATE ticket t SET status = 'CANCELLED'
FROM   registration r
WHERE  r.registration_id = t.registration_id AND r.event_id = 18 AND t.status = 'ACTIVE';

UPDATE payment p SET payment_status = 'REFUNDED'
FROM   registration r
WHERE  r.registration_id = p.registration_id AND r.event_id = 18
  AND  p.payment_status IN ('COMPLETED','PENDING');

UPDATE registration SET status = 'CANCELLED'
WHERE  event_id = 18 AND status <> 'CANCELLED';

UPDATE event SET status = 'CANCELLED',
       description = description || ' - CANCELLED: speaker unavailable'
WHERE  event_id = 18;

COMMIT;

SELECT e.status AS event_status,
       COUNT(DISTINCT r.registration_id) FILTER (WHERE r.status = 'CANCELLED') AS cancelled_registrations,
       COUNT(t.ticket_id) FILTER (WHERE t.status = 'ACTIVE')                    AS active_tickets,
       (SELECT SUM(sold_count) FROM ticket_type WHERE event_id = 18)            AS sold_count
FROM   event e LEFT JOIN registration r USING (event_id) LEFT JOIN ticket t USING (registration_id)
WHERE  e.event_id = 18 GROUP BY e.status;

-- =====================================================================
-- TX6 - Consistent end-of-day report (SERIALIZABLE, READ ONLY)
-- Both queries see exactly the same snapshot even if sales continue in
-- other sessions, so the totals always match.
-- =====================================================================
BEGIN TRANSACTION ISOLATION LEVEL SERIALIZABLE READ ONLY;
SHOW transaction_isolation;
SELECT SUM(ticket_income) AS ticket_income_from_view FROM vw_event_financials;
SELECT SUM(amount)        AS ticket_income_from_payments FROM payment WHERE payment_status = 'COMPLETED';
-- EXPECTED ERROR: cannot execute UPDATE in a read-only transaction
UPDATE payment SET amount = amount WHERE payment_id = 1;
ROLLBACK;

-- =====================================================================
-- PART 2 - CONCURRENCY (execute step by step in TWO sessions A and B)
-- =====================================================================

/* ---------------------------------------------------------------------
 CC1 - Two ticket agents sell the LAST seat at the same time
 Without locking, both agents read "1 seat left" and both sell (lost
 update / overselling). SELECT ... FOR UPDATE serialises them.

 Preparation (any session):
    UPDATE ticket_type SET quota = sold_count + 1 WHERE ticket_type_id = 68;

 Step | Session A                                   | Session B
 -----+---------------------------------------------+------------------------------------------
  1   | BEGIN;                                      |
  2   | SELECT quota - sold_count AS left           |
      | FROM ticket_type WHERE ticket_type_id = 68  |
      | FOR UPDATE;            -- returns 1, locks  |
  3   |                                             | BEGIN;
  4   |                                             | SELECT quota - sold_count FROM ticket_type
      |                                             | WHERE ticket_type_id = 68 FOR UPDATE;
      |                                             | -- WAITS (blocked by A's row lock)
  5   | UPDATE ticket_type SET sold_count =         |
      | sold_count + 1 WHERE ticket_type_id = 68;   |
  6   | COMMIT;                                     | -- unblocked, now returns 0
  7   |                                             | ROLLBACK;  -- "sold out" shown to customer
 Restore afterwards: UPDATE ticket_type SET sold_count = sold_count - 1,
                     quota = 330 WHERE ticket_type_id = 68;
--------------------------------------------------------------------- */

/* ---------------------------------------------------------------------
 CC2 - Non-repeatable read
 Step | Session A                                   | Session B
 -----+---------------------------------------------+------------------------------------------
  1   | BEGIN ISOLATION LEVEL READ COMMITTED;       |
  2   | SELECT price FROM ticket_type               |
      | WHERE ticket_type_id = 68;    -- e.g. 2700  |
  3   |                                             | UPDATE ticket_type SET price = price + 100
      |                                             | WHERE ticket_type_id = 68;  (autocommit)
  4   | SELECT price ... ;  -- 2800: value changed  |
      | COMMIT;              (non-repeatable read)  |
  5   | BEGIN ISOLATION LEVEL REPEATABLE READ;      |
  6   | SELECT price ... ;           -- 2800        |
  7   |                                             | UPDATE ticket_type SET price = price - 100
      |                                             | WHERE ticket_type_id = 68;
  8   | SELECT price ... ;  -- still 2800 (snapshot)|
  9   | COMMIT;                                     |
--------------------------------------------------------------------- */

/* ---------------------------------------------------------------------
 CC3 - Concurrent update under REPEATABLE READ (lost-update protection)
 Two managers change the same VIP price at the same time.
 Step | Session A                                   | Session B
 -----+---------------------------------------------+------------------------------------------
  1   | BEGIN ISOLATION LEVEL REPEATABLE READ;      | BEGIN ISOLATION LEVEL REPEATABLE READ;
  2   | SELECT price FROM ticket_type               | SELECT price FROM ticket_type
      | WHERE ticket_type_id = 68;                  | WHERE ticket_type_id = 68;
  3   | UPDATE ticket_type SET price = price + 50   |
      | WHERE ticket_type_id = 68;                  |
  4   |                                             | UPDATE ticket_type SET price = price + 100
      |                                             | WHERE ticket_type_id = 68;
      |                                             | -- WAITS for A
  5   | COMMIT;                                     | ERROR: could not serialize access due to
      |                                             | concurrent update  -> ROLLBACK and retry
 (Under READ COMMITTED session B would simply overwrite A's change.)
 Restore afterwards: UPDATE ticket_type SET price = price - 50 WHERE ticket_type_id = 68;
--------------------------------------------------------------------- */

/* ---------------------------------------------------------------------
 CC4 - Deadlock
 Agent A moves a seat from category 67 to 68, agent B from 68 to 67.
 Step | Session A                                   | Session B
 -----+---------------------------------------------+------------------------------------------
  1   | BEGIN;                                      | BEGIN;
  2   | UPDATE ticket_type SET quota = quota - 1    |
      | WHERE ticket_type_id = 67;   -- locks 67    |
  3   |                                             | UPDATE ticket_type SET quota = quota - 1
      |                                             | WHERE ticket_type_id = 68;  -- locks 68
  4   | UPDATE ticket_type SET quota = quota + 1    |
      | WHERE ticket_type_id = 68;   -- waits for B |
  5   |                                             | UPDATE ticket_type SET quota = quota + 1
      |                                             | WHERE ticket_type_id = 67;  -- waits for A
      |                                             | => after deadlock_timeout (1 s) PostgreSQL
      |                                             |    aborts ONE transaction:
      |                                             |    ERROR: deadlock detected
  6   | -- continues, COMMIT;                       | ROLLBACK;
 Prevention: always lock rows in the same order (e.g. ORDER BY
 ticket_type_id ... FOR UPDATE) and keep transactions short.
--------------------------------------------------------------------- */

-- Useful monitoring query while the sessions are running:
SELECT pid, state, wait_event_type, wait_event, LEFT(query, 60) AS query
FROM   pg_stat_activity
WHERE  datname = current_database() AND pid <> pg_backend_pid();


/* =====================================================================
   EXECUTION EVIDENCE - PART 2 executed with two real connections
   ===================================================================== 

CMPE3111 - Group 10 - Event and Conference Management System
Concurrency evidence for 14_transactions.sql (PART 2)
Executed: 2026-12-12 17:40:49 on PostgreSQL 16.2, two concurrent connections
Format: [elapsed time] session | statement / result

==============================================================================
CC1 - Two agents try to sell the LAST VIP seat (SELECT ... FOR UPDATE)
==============================================================================
[  0.13s] setup    | SELECT quota, sold_count FROM ticket_type WHERE ticket_type_id = 68
[  0.14s] setup    |    -> [(330, 5)]
[  0.14s] setup    | UPDATE ticket_type SET quota = sold_count + 1 WHERE ticket_type_id = 68
[  0.14s] setup    |    -> UPDATE 1
[  0.32s] Session A| BEGIN
[  0.32s] Session A|    -> BEGIN
[  0.32s] Session A| SELECT quota - sold_count AS seats_left FROM ticket_type WHERE ticket_type_id = 68 FOR UPDATE
[  0.33s] Session A|    -> [(1,)]
[  0.34s] Session B| BEGIN
[  0.34s] Session B|    -> BEGIN
[  0.34s] Session B| SELECT quota - sold_count AS seats_left FROM ticket_type WHERE ticket_type_id = 68 FOR UPDATE
[  1.84s] monitor  | SELECT pid, state, wait_event_type, wait_event FROM pg_stat_activity WHERE datname='event_mgmt' AND wait_event_type = 'Lock'
[  1.85s] monitor  |    -> [(2148, 'active', 'Lock', 'transactionid')]
[  1.85s] Session A| UPDATE ticket_type SET sold_count = sold_count + 1 WHERE ticket_type_id = 68
[  1.87s] Session A|    -> UPDATE 1
[  1.87s] Session A| COMMIT
[  1.87s] Session A|    -> COMMIT
[  1.87s] Session B|    -> [(0,)]
[  1.87s] Session B|    (B was blocked until A committed; B now sees 0 seats -> sale refused)
[  1.87s] Session B| ROLLBACK
[  1.87s] Session B|    -> ROLLBACK
[  1.87s] restore  | UPDATE ticket_type SET sold_count = sold_count - 1, quota = 330 WHERE ticket_type_id = 68
[  1.89s] restore  |    -> UPDATE 1

==============================================================================
CC2 - Non-repeatable read: READ COMMITTED vs REPEATABLE READ
==============================================================================
[  2.01s] Session A| BEGIN ISOLATION LEVEL READ COMMITTED
[  2.01s] Session A|    -> BEGIN
[  2.01s] Session A| SELECT price FROM ticket_type WHERE ticket_type_id = 68
[  2.02s] Session A|    -> [(Decimal('2700.00'),)]
[  2.02s] Session B| UPDATE ticket_type SET price = price + 100 WHERE ticket_type_id = 68  -- autocommit
[  2.02s] Session B|    -> UPDATE 1
[  2.02s] Session A| SELECT price FROM ticket_type WHERE ticket_type_id = 68
[  2.02s] Session A|    -> [(Decimal('2800.00'),)]
[  2.02s] Session A|    (same query, different result inside ONE transaction = non-repeatable read)
[  2.02s] Session A| COMMIT
[  2.02s] Session A|    -> COMMIT
[  2.02s] Session A| BEGIN ISOLATION LEVEL REPEATABLE READ
[  2.02s] Session A|    -> BEGIN
[  2.02s] Session A| SELECT price FROM ticket_type WHERE ticket_type_id = 68
[  2.02s] Session A|    -> [(Decimal('2800.00'),)]
[  2.02s] Session B| UPDATE ticket_type SET price = price - 100 WHERE ticket_type_id = 68  -- autocommit
[  2.02s] Session B|    -> UPDATE 1
[  2.02s] Session A| SELECT price FROM ticket_type WHERE ticket_type_id = 68
[  2.03s] Session A|    -> [(Decimal('2800.00'),)]
[  2.03s] Session A|    (snapshot isolation: A still sees the value from its first read)
[  2.03s] Session A| COMMIT
[  2.03s] Session A|    -> COMMIT
[  2.03s] Session A| SELECT price FROM ticket_type WHERE ticket_type_id = 68
[  2.03s] Session A|    -> [(Decimal('2700.00'),)]

==============================================================================
CC3 - Concurrent update under REPEATABLE READ -> serialization failure
==============================================================================
[  2.20s] Session A| BEGIN ISOLATION LEVEL REPEATABLE READ
[  2.20s] Session A|    -> BEGIN
[  2.20s] Session B| BEGIN ISOLATION LEVEL REPEATABLE READ
[  2.20s] Session B|    -> BEGIN
[  2.20s] Session A| SELECT price FROM ticket_type WHERE ticket_type_id = 68
[  2.20s] Session A|    -> [(Decimal('2700.00'),)]
[  2.20s] Session B| SELECT price FROM ticket_type WHERE ticket_type_id = 68
[  2.21s] Session B|    -> [(Decimal('2700.00'),)]
[  2.21s] Session A| UPDATE ticket_type SET price = price + 50 WHERE ticket_type_id = 68
[  2.21s] Session A|    -> UPDATE 1
[  2.21s] Session B| UPDATE ticket_type SET price = price + 100 WHERE ticket_type_id = 68
[  3.71s] Session A| COMMIT
[  3.71s] Session A|    -> COMMIT
[  3.71s] Session B|    -> ERROR:  could not serialize access due to concurrent update
[  3.71s] Session B| ROLLBACK
[  3.71s] Session B|    -> ROLLBACK
[  3.71s] Session B|    (application retries the whole transaction with fresh data)
[  3.71s] check    | SELECT price FROM ticket_type WHERE ticket_type_id = 68  -- only A's +50 applied, no lost update
[  3.71s] check    |    -> [(Decimal('2750.00'),)]
[  3.71s] restore  | UPDATE ticket_type SET price = price - 50 WHERE ticket_type_id = 68
[  3.72s] restore  |    -> UPDATE 1

==============================================================================
CC4 - Deadlock between two ticket agents
==============================================================================
[  3.72s] setup    | SHOW deadlock_timeout
[  3.72s] setup    |    -> [('1s',)]
[  3.80s] Session A| BEGIN
[  3.80s] Session A|    -> BEGIN
[  3.80s] Session B| BEGIN
[  3.80s] Session B|    -> BEGIN
[  3.80s] Session A| UPDATE ticket_type SET quota = quota - 1 WHERE ticket_type_id = 67  -- locks row 67
[  3.81s] Session A|    -> UPDATE 1
[  3.81s] Session B| UPDATE ticket_type SET quota = quota - 1 WHERE ticket_type_id = 68  -- locks row 68
[  3.81s] Session B|    -> UPDATE 1
[  3.81s] Session A| UPDATE ticket_type SET quota = quota + 1 WHERE ticket_type_id = 68  -- waits for B
[  4.31s] Session B| UPDATE ticket_type SET quota = quota + 1 WHERE ticket_type_id = 67  -- waits for A -> cycle
[  4.82s] Session A|    -> ERROR:  deadlock detected
[  4.82s] Session A| ROLLBACK
[  4.82s] Session B|    -> UPDATE 1
[  4.82s] Session A|    -> ROLLBACK
[  4.82s] Session B|    (PostgreSQL aborted the other transaction; Session B can finish)
[  4.82s] Session B| COMMIT
[  4.83s] Session B|    -> COMMIT
[  4.83s] check    | SELECT ticket_type_id, quota FROM ticket_type WHERE ticket_type_id IN (67, 68) ORDER BY 1
[  4.83s] check    |    -> [(67, 1871), (68, 329)]

*/
