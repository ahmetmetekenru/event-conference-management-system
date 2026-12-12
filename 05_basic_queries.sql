-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 05: Basic DML - SELECT, INSERT, UPDATE, DELETE
-- =====================================================================

SET client_encoding = 'UTF8';

-- ---------------------------------------------------------------------
-- B1. SELECT with WHERE / ORDER BY: upcoming events open for sale
-- ---------------------------------------------------------------------
SELECT event_id, title, event_type, start_datetime, status
FROM   event
WHERE  start_datetime > DATE '2026-12-12'
  AND  status IN ('OPEN', 'SOLD_OUT')
ORDER  BY start_datetime;

-- ---------------------------------------------------------------------
-- B2. LIKE + BETWEEN: technology conferences held in spring 2026
-- ---------------------------------------------------------------------
SELECT e.title, c.topic_area, e.start_datetime::date AS event_date
FROM   event e
JOIN   conference c ON c.event_id = e.event_id
WHERE  e.start_datetime BETWEEN '2026-03-01' AND '2026-06-30'
  AND  (c.topic_area ILIKE '%intelligence%' OR c.topic_area ILIKE '%security%'
        OR c.topic_area ILIKE '%health%');

-- ---------------------------------------------------------------------
-- B3. DISTINCT + LIMIT: distinct concert genres and the 5 biggest venues
-- ---------------------------------------------------------------------
SELECT DISTINCT genre FROM concert ORDER BY genre;

SELECT venue_name, capacity, venue_type
FROM   venue
ORDER  BY capacity DESC
LIMIT  5;

-- ---------------------------------------------------------------------
-- B4. INSERT: a new participant and a new sponsor
-- ---------------------------------------------------------------------
INSERT INTO participant (first_name, last_name, email, phone, birth_date, city_id)
VALUES ('Deniz', 'Ucar', 'deniz.ucar@example.com', '+90 532 111 22 33', '1999-04-12', 1)
RETURNING participant_id, first_name, last_name, created_at;

INSERT INTO sponsor (company_name, industry, contact_name, contact_email)
VALUES ('Guven Insurance', 'Insurance', 'Kadir Er', 'sponsorship@guveninsurance.example.com')
RETURNING sponsor_id, company_name;

-- ---------------------------------------------------------------------
-- B5. UPDATE: venue changes its phone number; price update for a ticket
--     type of an event that has not started yet
-- ---------------------------------------------------------------------
UPDATE venue
SET    contact_phone = '+90 212 555 0199'
WHERE  venue_name = 'Bosphorus Convention Center'
RETURNING venue_id, venue_name, contact_phone;

UPDATE ticket_type tt
SET    price = price * 1.10                       -- 10 % price increase
FROM   event e
WHERE  tt.event_id = e.event_id
  AND  e.status = 'PLANNED'
  AND  tt.type_name = 'VIP'
RETURNING tt.ticket_type_id, e.title, tt.type_name, tt.price;

-- ---------------------------------------------------------------------
-- B6. DELETE: remove the test participant (no registrations -> allowed)
-- ---------------------------------------------------------------------
DELETE FROM participant
WHERE  email = 'deniz.ucar@example.com'
RETURNING participant_id, email;

-- DELETE that is blocked by a FOREIGN KEY (ON DELETE RESTRICT):
-- participant 1 has registrations, so the DBMS refuses the delete.
-- EXPECTED ERROR: violates foreign key constraint "fk_reg_participant"
DELETE FROM participant WHERE participant_id = 1;

-- ---------------------------------------------------------------------
-- B7. Constraint checks (each statement is EXPECTED to fail)
-- ---------------------------------------------------------------------
-- CHECK: rating must be between 1 and 5
INSERT INTO feedback (registration_id, rating, comment) VALUES (1, 7, 'invalid');
-- UNIQUE: e-mail already exists
INSERT INTO participant (first_name, last_name, email)
SELECT 'Copy', 'User', email FROM participant WHERE participant_id = 2;
-- CHECK: end before start
INSERT INTO event (organizer_id, venue_id, title, event_type, start_datetime, end_datetime, max_capacity)
VALUES (1, 1, 'Broken Event', 'SEMINAR', '2027-06-01 18:00', '2027-06-01 10:00', 50);

-- ---------------------------------------------------------------------
-- B8. Simple aggregate check: number of events per status
-- ---------------------------------------------------------------------
SELECT status, COUNT(*) AS event_count
FROM   event
GROUP  BY status
ORDER  BY event_count DESC;
