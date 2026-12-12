-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 09: Views (7 views + test queries)
-- =====================================================================

SET client_encoding = 'UTF8';

-- ---------------------------------------------------------------------
-- V1. vw_event_overview
-- Purpose: one-line summary of every event for the operations dashboard
-- (location, organizer, capacity, tickets sold, occupancy).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_event_overview AS
SELECT e.event_id,
       e.title,
       e.event_type,
       e.status,
       e.start_datetime,
       e.end_datetime,
       v.venue_name,
       c.city_name,
       o.organizer_name,
       e.max_capacity,
       COALESCE(SUM(tt.sold_count), 0)                         AS tickets_sold,
       e.max_capacity - COALESCE(SUM(tt.sold_count), 0)        AS seats_left,
       ROUND(100.0 * COALESCE(SUM(tt.sold_count), 0) / e.max_capacity, 2) AS occupancy_pct
FROM   event e
JOIN   venue v      ON v.venue_id = e.venue_id
JOIN   city c       ON c.city_id = v.city_id
JOIN   organizer o  ON o.organizer_id = e.organizer_id
LEFT JOIN ticket_type tt ON tt.event_id = e.event_id
GROUP  BY e.event_id, v.venue_name, c.city_name, o.organizer_name;

COMMENT ON VIEW vw_event_overview IS 'Operational summary of each event with occupancy';

-- ---------------------------------------------------------------------
-- V2. vw_participant_summary
-- Purpose: customer profile - activity and spending of each participant
-- (CRM / loyalty programme).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_participant_summary AS
SELECT p.participant_id,
       p.first_name || ' ' || p.last_name                          AS full_name,
       p.email,
       c.city_name,
       COUNT(r.registration_id)                                    AS registrations,
       COUNT(r.registration_id) FILTER (WHERE r.status = 'ATTENDED') AS events_attended,
       COUNT(r.registration_id) FILTER (WHERE r.status = 'CANCELLED') AS cancellations,
       COALESCE(SUM(pay.amount) FILTER (WHERE pay.payment_status = 'COMPLETED'), 0) AS total_spent,
       MAX(r.registration_date)                                    AS last_registration
FROM   participant p
LEFT JOIN city c          ON c.city_id = p.city_id
LEFT JOIN registration r  ON r.participant_id = p.participant_id
LEFT JOIN payment pay     ON pay.registration_id = r.registration_id
GROUP  BY p.participant_id, c.city_name;

-- ---------------------------------------------------------------------
-- V3. vw_event_financials
-- Purpose: financial summary per event (ticket income, refunds,
-- pending payments, sponsorship income).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_event_financials AS
WITH pay AS (
    SELECT r.event_id,
           SUM(p.amount) FILTER (WHERE p.payment_status = 'COMPLETED') AS ticket_income,
           SUM(p.amount) FILTER (WHERE p.payment_status = 'REFUNDED')  AS refunded,
           SUM(p.amount) FILTER (WHERE p.payment_status = 'PENDING')   AS pending
    FROM   payment p JOIN registration r ON r.registration_id = p.registration_id
    GROUP  BY r.event_id
), spons AS (
    SELECT event_id, SUM(amount) AS sponsorship, COUNT(*) AS sponsors
    FROM   event_sponsor GROUP BY event_id
)
SELECT e.event_id,
       e.title,
       e.event_type,
       e.status,
       COALESCE(pay.ticket_income, 0) AS ticket_income,
       COALESCE(pay.refunded, 0)      AS refunded,
       COALESCE(pay.pending, 0)       AS pending_payments,
       COALESCE(spons.sponsors, 0)    AS sponsor_count,
       COALESCE(spons.sponsorship, 0) AS sponsorship_income,
       COALESCE(pay.ticket_income, 0) + COALESCE(spons.sponsorship, 0) AS total_income
FROM   event e
LEFT JOIN pay   ON pay.event_id = e.event_id
LEFT JOIN spons ON spons.event_id = e.event_id;

-- ---------------------------------------------------------------------
-- V4. vw_session_schedule
-- Purpose: printable programme - sessions with their speakers.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_session_schedule AS
SELECT e.event_id,
       e.title                       AS event_title,
       s.session_no,
       s.session_title,
       s.room,
       s.start_time,
       s.end_time,
       STRING_AGG(sp.first_name || ' ' || sp.last_name || ' (' || ss.speaker_role || ')',
                  ', ' ORDER BY ss.speaker_role, sp.last_name) AS speakers
FROM   event_session s
JOIN   event e               ON e.event_id = s.event_id
LEFT JOIN session_speaker ss ON ss.event_id = s.event_id AND ss.session_no = s.session_no
LEFT JOIN speaker sp         ON sp.speaker_id = ss.speaker_id
GROUP  BY e.event_id, s.event_id, s.session_no;

-- ---------------------------------------------------------------------
-- V5. vw_ticket_availability
-- Purpose: live availability per ticket category for events on sale.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_ticket_availability AS
SELECT e.event_id,
       e.title,
       e.start_datetime,
       tt.ticket_type_id,
       tt.type_name,
       tt.price,
       tt.quota,
       tt.sold_count,
       tt.quota - tt.sold_count AS remaining,
       CASE WHEN tt.sold_count >= tt.quota THEN 'SOLD OUT'
            WHEN tt.sold_count >= 0.9 * tt.quota THEN 'LAST TICKETS'
            ELSE 'AVAILABLE' END AS availability
FROM   ticket_type tt
JOIN   event e ON e.event_id = tt.event_id
WHERE  e.status IN ('OPEN', 'SOLD_OUT');

-- ---------------------------------------------------------------------
-- V6. vw_sponsor_portfolio
-- Purpose: sponsor relationship report for the sales team.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_sponsor_portfolio AS
SELECT sp.sponsor_id,
       sp.company_name,
       sp.industry,
       COUNT(es.event_id)                                        AS events_sponsored,
       COALESCE(SUM(es.amount), 0)                               AS total_contribution,
       COUNT(*) FILTER (WHERE es.sponsorship_level = 'PLATINUM') AS platinum_deals,
       MAX(es.signed_date)                                       AS last_contract
FROM   sponsor sp
LEFT JOIN event_sponsor es ON es.sponsor_id = sp.sponsor_id
GROUP  BY sp.sponsor_id;

-- ---------------------------------------------------------------------
-- V7. vw_event_feedback_summary
-- Purpose: quality report - rating distribution per completed event.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vw_event_feedback_summary AS
SELECT e.event_id,
       e.title,
       e.event_type,
       COUNT(f.feedback_id)                              AS reviews,
       ROUND(AVG(f.rating), 2)                           AS avg_rating,
       COUNT(*) FILTER (WHERE f.rating >= 4)             AS positive,
       COUNT(*) FILTER (WHERE f.rating <= 2)             AS negative,
       ROUND(100.0 * COUNT(f.feedback_id)
             / NULLIF(COUNT(r.registration_id) FILTER (WHERE r.status = 'ATTENDED'), 0), 1)
                                                         AS response_rate_pct
FROM   event e
JOIN   registration r   ON r.event_id = e.event_id
LEFT JOIN feedback f    ON f.registration_id = r.registration_id
WHERE  e.status = 'COMPLETED'
GROUP  BY e.event_id;

-- =====================================================================
-- TESTS - example output of each view
-- =====================================================================
SELECT title, event_type, status, city_name, tickets_sold, seats_left, occupancy_pct
FROM   vw_event_overview
WHERE  status IN ('OPEN','SOLD_OUT')
ORDER  BY start_datetime;

SELECT full_name, city_name, registrations, events_attended, cancellations, total_spent
FROM   vw_participant_summary
ORDER  BY total_spent DESC
LIMIT  10;

SELECT title, event_type, ticket_income, refunded, pending_payments, sponsorship_income, total_income
FROM   vw_event_financials
ORDER  BY total_income DESC
LIMIT  10;

SELECT event_title, session_no, session_title, room, start_time, speakers
FROM   vw_session_schedule
WHERE  event_id = 1
ORDER  BY session_no;

SELECT title, type_name, price, quota, sold_count, remaining, availability
FROM   vw_ticket_availability
ORDER  BY start_datetime, ticket_type_id;

SELECT company_name, industry, events_sponsored, total_contribution, platinum_deals
FROM   vw_sponsor_portfolio
ORDER  BY total_contribution DESC;

SELECT title, event_type, reviews, avg_rating, positive, negative, response_rate_pct
FROM   vw_event_feedback_summary
ORDER  BY avg_rating DESC NULLS LAST;
