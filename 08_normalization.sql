-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 08: Normalization demonstration  UNF -> 1NF -> 2NF -> 3NF
-- Everything is created in a separate schema "normalization_demo" so the
-- production tables in "public" are not affected.
-- =====================================================================

SET client_encoding = 'UTF8';
DROP SCHEMA IF EXISTS normalization_demo CASCADE;
CREATE SCHEMA normalization_demo;
SET search_path TO normalization_demo;

-- =====================================================================
-- STEP 0 - UNNORMALIZED FORM (UNF)
-- The ticket office used to keep a single spreadsheet. One row per
-- registration; the "tickets" column holds a REPEATING GROUP
-- (several ticket_type:price pairs separated by ';').
-- =====================================================================
CREATE TABLE registration_unf (
    reg_no             INT,
    participant_email  VARCHAR(120),
    participant_name   VARCHAR(100),
    participant_phone  VARCHAR(20),
    event_code         VARCHAR(10),
    event_title        VARCHAR(150),
    event_date         DATE,
    venue_name         VARCHAR(120),
    venue_city         VARCHAR(60),
    city_region        VARCHAR(60),
    tickets            TEXT            -- e.g. 'Standard:1500;VIP:3000'
);

INSERT INTO registration_unf VALUES
 (1001,'ayse.kaya@example.com','Ayse Kaya','+90 532 100 10 10','EV001','Istanbul AI and Data Summit 2026','2026-03-14','Bosphorus Convention Center','Istanbul','Marmara','Standard:1500;Student:600'),
 (1002,'mehmet.demir@example.org','Mehmet Demir','+90 533 200 20 20','EV001','Istanbul AI and Data Summit 2026','2026-03-14','Bosphorus Convention Center','Istanbul','Marmara','VIP:3000'),
 (1003,'ayse.kaya@example.com','Ayse Kaya','+90 532 100 10 10','EV021','Anatolian Rock Night','2026-04-04','Golden Horn Arena','Istanbul','Marmara','General Admission:750;General Admission:750'),
 (1004,'zeynep.celik@example.net','Zeynep Celik','+90 534 300 30 30','EV002','Ankara Cybersecurity Conference','2026-04-22','Ankara Congress Hall','Ankara','Central Anatolia','Standard:1250'),
 (1005,'mehmet.demir@example.org','Mehmet Demir','+90 533 200 20 20','EV002','Ankara Cybersecurity Conference','2026-04-22','Ankara Congress Hall','Ankara','Central Anatolia','Student:500;Standard:1250');

SELECT * FROM registration_unf ORDER BY reg_no;

-- Problems of UNF:
--  * "tickets" is not atomic (repeating group) -> cannot SUM prices or
--    count VIP tickets with plain SQL.
--  * Participant, event and venue data are repeated on every row.

-- =====================================================================
-- STEP 1 - FIRST NORMAL FORM (1NF)
-- Rule: every attribute holds a single atomic value, no repeating groups,
-- and each row is identified by a primary key.
-- The repeating group is split into one row per ticket.
-- Primary key: (reg_no, ticket_line)
-- =====================================================================
CREATE TABLE registration_1nf (
    reg_no             INT,
    ticket_line        INT,
    participant_email  VARCHAR(120),
    participant_name   VARCHAR(100),
    participant_phone  VARCHAR(20),
    event_code         VARCHAR(10),
    event_title        VARCHAR(150),
    event_date         DATE,
    venue_name         VARCHAR(120),
    venue_city         VARCHAR(60),
    city_region        VARCHAR(60),
    ticket_type        VARCHAR(30),
    ticket_price       NUMERIC(10,2),
    PRIMARY KEY (reg_no, ticket_line)
);

INSERT INTO registration_1nf
SELECT u.reg_no,
       t.ord::int                                AS ticket_line,
       u.participant_email, u.participant_name, u.participant_phone,
       u.event_code, u.event_title, u.event_date,
       u.venue_name, u.venue_city, u.city_region,
       split_part(t.item, ':', 1)                AS ticket_type,
       split_part(t.item, ':', 2)::numeric       AS ticket_price
FROM   registration_unf u
CROSS JOIN LATERAL regexp_split_to_table(u.tickets, ';') WITH ORDINALITY AS t(item, ord);

SELECT * FROM registration_1nf ORDER BY reg_no, ticket_line;

-- Functional dependencies (FD) in the 1NF table:
--  FD1 (reg_no, ticket_line) -> ticket_type, ticket_price         (full)
--  FD2 reg_no            -> participant_email, event_code         (PARTIAL: only part of the key)
--  FD3 participant_email -> participant_name, participant_phone   (TRANSITIVE via reg_no)
--  FD4 event_code        -> event_title, event_date, venue_name   (TRANSITIVE via reg_no)
--  FD5 venue_name        -> venue_city                            (TRANSITIVE)
--  FD6 venue_city        -> city_region                           (TRANSITIVE)
--
-- Anomalies still present in 1NF:
--  * UPDATE anomaly : Ayse Kaya's phone is stored on 3 rows; changing it on
--                     one row only leaves inconsistent data.
--  * INSERT anomaly : a new event cannot be stored until somebody buys a
--                     ticket (reg_no is part of the key).
--  * DELETE anomaly : deleting registration 1004 removes the only record
--                     of Zeynep Celik.
SELECT participant_email, COUNT(*) AS times_stored, COUNT(DISTINCT participant_phone) AS phones
FROM   registration_1nf GROUP BY participant_email;

-- =====================================================================
-- STEP 2 - SECOND NORMAL FORM (2NF)
-- Rule: 1NF + no PARTIAL dependency of a non-key attribute on part of a
-- composite key. Attributes that depend only on reg_no move to their own
-- table.
-- =====================================================================
CREATE TABLE registration_2nf (
    reg_no             INT PRIMARY KEY,
    participant_email  VARCHAR(120),
    participant_name   VARCHAR(100),
    participant_phone  VARCHAR(20),
    event_code         VARCHAR(10),
    event_title        VARCHAR(150),
    event_date         DATE,
    venue_name         VARCHAR(120),
    venue_city         VARCHAR(60),
    city_region        VARCHAR(60)
);
CREATE TABLE registration_ticket_2nf (
    reg_no        INT REFERENCES registration_2nf (reg_no),
    ticket_line   INT,
    ticket_type   VARCHAR(30),
    ticket_price  NUMERIC(10,2),
    PRIMARY KEY (reg_no, ticket_line)
);

INSERT INTO registration_2nf
SELECT DISTINCT reg_no, participant_email, participant_name, participant_phone,
       event_code, event_title, event_date, venue_name, venue_city, city_region
FROM   registration_1nf;

INSERT INTO registration_ticket_2nf
SELECT reg_no, ticket_line, ticket_type, ticket_price FROM registration_1nf;

SELECT * FROM registration_2nf ORDER BY reg_no;
SELECT * FROM registration_ticket_2nf ORDER BY reg_no, ticket_line;

-- registration_2nf still contains TRANSITIVE dependencies
--  reg_no -> participant_email -> participant_name, participant_phone
--  reg_no -> event_code -> event_title, event_date, venue_name -> venue_city -> city_region

-- =====================================================================
-- STEP 3 - THIRD NORMAL FORM (3NF)
-- Rule: 2NF + no TRANSITIVE dependency (non-key -> non-key).
-- Every determinant becomes the key of its own table.
-- =====================================================================
CREATE TABLE city_3nf (
    city_name  VARCHAR(60) PRIMARY KEY,
    region     VARCHAR(60) NOT NULL
);
CREATE TABLE venue_3nf (
    venue_name VARCHAR(120) PRIMARY KEY,
    city_name  VARCHAR(60) NOT NULL REFERENCES city_3nf (city_name)
);
CREATE TABLE event_3nf (
    event_code  VARCHAR(10) PRIMARY KEY,
    event_title VARCHAR(150) NOT NULL,
    event_date  DATE NOT NULL,
    venue_name  VARCHAR(120) NOT NULL REFERENCES venue_3nf (venue_name)
);
CREATE TABLE participant_3nf (
    participant_email VARCHAR(120) PRIMARY KEY,
    participant_name  VARCHAR(100) NOT NULL,
    participant_phone VARCHAR(20)
);
CREATE TABLE registration_3nf (
    reg_no            INT PRIMARY KEY,
    participant_email VARCHAR(120) NOT NULL REFERENCES participant_3nf (participant_email),
    event_code        VARCHAR(10)  NOT NULL REFERENCES event_3nf (event_code)
);
CREATE TABLE ticket_3nf (
    reg_no        INT REFERENCES registration_3nf (reg_no),
    ticket_line   INT,
    ticket_type   VARCHAR(30)   NOT NULL,
    ticket_price  NUMERIC(10,2) NOT NULL,
    PRIMARY KEY (reg_no, ticket_line)
);

INSERT INTO city_3nf        SELECT DISTINCT venue_city, city_region FROM registration_2nf;
INSERT INTO venue_3nf       SELECT DISTINCT venue_name, venue_city FROM registration_2nf;
INSERT INTO event_3nf       SELECT DISTINCT event_code, event_title, event_date, venue_name FROM registration_2nf;
INSERT INTO participant_3nf SELECT DISTINCT participant_email, participant_name, participant_phone FROM registration_2nf;
INSERT INTO registration_3nf SELECT reg_no, participant_email, event_code FROM registration_2nf;
INSERT INTO ticket_3nf      SELECT * FROM registration_ticket_2nf;

SELECT * FROM city_3nf;
SELECT * FROM venue_3nf;
SELECT * FROM event_3nf;
SELECT * FROM participant_3nf;
SELECT * FROM registration_3nf;

-- Anomalies are gone:
--  * UPDATE: the phone number is stored once
UPDATE participant_3nf SET participant_phone = '+90 532 999 99 99'
WHERE  participant_email = 'ayse.kaya@example.com';
--  * INSERT: an event can exist without registrations
INSERT INTO event_3nf VALUES ('EV008','Cloud Native Turkiye 2027','2027-02-18','Bosphorus Convention Center');
--  * DELETE: deleting a registration keeps the participant
DELETE FROM ticket_3nf       WHERE reg_no = 1004;
DELETE FROM registration_3nf WHERE reg_no = 1004;
SELECT * FROM participant_3nf WHERE participant_email = 'zeynep.celik@example.net';

-- Lossless join check: joining the 3NF tables reproduces the 1NF data
SELECT r.reg_no, t.ticket_line, p.participant_name, e.event_title, v.venue_name,
       c.city_name, c.region, t.ticket_type, t.ticket_price
FROM   registration_3nf r
JOIN   participant_3nf p USING (participant_email)
JOIN   event_3nf e       USING (event_code)
JOIN   venue_3nf v       USING (venue_name)
JOIN   city_3nf c        USING (city_name)
JOIN   ticket_3nf t      USING (reg_no)
ORDER  BY r.reg_no, t.ticket_line;

-- The production schema (public) follows exactly this decomposition:
--   city, venue, event, participant, registration, ticket (+ ticket_type)
RESET search_path;
