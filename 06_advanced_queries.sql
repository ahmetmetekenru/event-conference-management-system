-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 06: Advanced SQL queries (joins, subqueries, EXISTS, set operators)
-- Queries Q1 - Q11. Aggregation / CTE queries Q12 - Q20 are in file 07.
-- =====================================================================

SET client_encoding = 'UTF8';

-- ---------------------------------------------------------------------
-- Q1. INNER JOIN (5 tables)
-- Business question: For every upcoming event, where is it held, who
-- organizes it and which staff member coordinates it?
-- ---------------------------------------------------------------------
SELECT e.title,
       e.event_type,
       e.start_datetime::date               AS event_date,
       v.venue_name,
       c.city_name,
       o.organizer_name,
       s.first_name || ' ' || s.last_name   AS coordinator
FROM   event e
INNER JOIN venue     v ON v.venue_id     = e.venue_id
INNER JOIN city      c ON c.city_id      = v.city_id
INNER JOIN organizer o ON o.organizer_id = e.organizer_id
INNER JOIN staff     s ON s.staff_id     = e.coordinator_id
WHERE  e.start_datetime > DATE '2026-12-12'
ORDER  BY e.start_datetime;

-- ---------------------------------------------------------------------
-- Q2. LEFT JOIN
-- Business question: How many sessions has each speaker been booked
-- for (including speakers with no sessions at all)?
-- ---------------------------------------------------------------------
SELECT sp.speaker_id,
       sp.first_name || ' ' || sp.last_name AS speaker,
       sp.expertise,
       COUNT(ss.session_no)                 AS session_count
FROM   speaker sp
LEFT JOIN session_speaker ss ON ss.speaker_id = sp.speaker_id
GROUP  BY sp.speaker_id
ORDER  BY session_count DESC, speaker;

-- ---------------------------------------------------------------------
-- Q3. RIGHT JOIN
-- Business question: List every sponsor with the events it supports;
-- sponsors without any contract must also appear (sales follow-up).
-- ---------------------------------------------------------------------
SELECT sp.company_name,
       sp.industry,
       e.title               AS sponsored_event,
       es.sponsorship_level,
       es.amount
FROM   event e
JOIN   event_sponsor es ON es.event_id = e.event_id
RIGHT JOIN sponsor sp   ON sp.sponsor_id = es.sponsor_id
ORDER  BY sp.company_name, es.amount DESC NULLS LAST;

-- ---------------------------------------------------------------------
-- Q4. FULL OUTER JOIN
-- Business question: Compare, per city, the number of venues we work
-- with and the number of registered participants living there. Cities
-- that have participants but no venue (or the opposite) show market gaps.
-- ---------------------------------------------------------------------
SELECT COALESCE(v.city_name, p.city_name) AS city,
       COALESCE(v.venue_count, 0)         AS venues,
       COALESCE(p.participant_count, 0)   AS participants
FROM  (SELECT c.city_name, COUNT(*) AS venue_count
       FROM venue JOIN city c USING (city_id) GROUP BY c.city_name) v
FULL OUTER JOIN
      (SELECT c.city_name, COUNT(*) AS participant_count
       FROM participant JOIN city c USING (city_id) GROUP BY c.city_name) p
  ON  v.city_name = p.city_name
ORDER BY participants DESC, venues DESC;

-- ---------------------------------------------------------------------
-- Q5. SELF JOIN (recursive relationship staff.manager_id)
-- Business question: Who reports to whom inside each organizer?
-- ---------------------------------------------------------------------
SELECT o.organizer_name,
       emp.first_name || ' ' || emp.last_name AS employee,
       emp.job_title,
       COALESCE(mgr.first_name || ' ' || mgr.last_name, '- (top level)') AS manager
FROM   staff emp
LEFT JOIN staff mgr ON mgr.staff_id = emp.manager_id
JOIN   organizer o  ON o.organizer_id = emp.organizer_id
ORDER  BY o.organizer_name, mgr.staff_id NULLS FIRST, emp.staff_id;

-- ---------------------------------------------------------------------
-- Q6. SELF JOIN on registration
-- Business question: Which pairs of participants attended at least two
-- of the same events? (networking / group-ticket campaign targets)
-- ---------------------------------------------------------------------
SELECT p1.first_name || ' ' || p1.last_name AS participant_1,
       p2.first_name || ' ' || p2.last_name AS participant_2,
       COUNT(*)                              AS common_events
FROM   registration r1
JOIN   registration r2 ON r1.event_id = r2.event_id
                      AND r1.participant_id < r2.participant_id
JOIN   participant p1 ON p1.participant_id = r1.participant_id
JOIN   participant p2 ON p2.participant_id = r2.participant_id
WHERE  r1.status = 'ATTENDED' AND r2.status = 'ATTENDED'
GROUP  BY p1.participant_id, p2.participant_id
HAVING COUNT(*) >= 2
ORDER  BY common_events DESC, participant_1
LIMIT  10;

-- ---------------------------------------------------------------------
-- Q7. Subquery (non-correlated) in WHERE
-- Business question: Which events earned more ticket revenue than the
-- average event?
-- ---------------------------------------------------------------------
SELECT e.title, e.event_type, SUM(p.amount) AS ticket_revenue
FROM   event e
JOIN   registration r ON r.event_id = e.event_id
JOIN   payment p      ON p.registration_id = r.registration_id
WHERE  p.payment_status = 'COMPLETED'
GROUP  BY e.event_id
HAVING SUM(p.amount) > (SELECT AVG(event_total)
                        FROM (SELECT SUM(p2.amount) AS event_total
                              FROM payment p2
                              JOIN registration r2 ON r2.registration_id = p2.registration_id
                              WHERE p2.payment_status = 'COMPLETED'
                              GROUP BY r2.event_id) t)
ORDER  BY ticket_revenue DESC;

-- ---------------------------------------------------------------------
-- Q8. Correlated subquery
-- Business question: For each event, which ticket type is the best
-- seller? (the inner query is evaluated per outer row)
-- ---------------------------------------------------------------------
SELECT e.title, tt.type_name, tt.sold_count, tt.quota
FROM   ticket_type tt
JOIN   event e ON e.event_id = tt.event_id
WHERE  tt.sold_count > 0
  AND  tt.sold_count = (SELECT MAX(tt2.sold_count)
                        FROM   ticket_type tt2
                        WHERE  tt2.event_id = tt.event_id)
ORDER  BY e.event_id;

-- ---------------------------------------------------------------------
-- Q9. Correlated subquery in SELECT list + scalar subquery
-- Business question: How does each participant's spending compare to the
-- average spending of participants from the same city?
-- ---------------------------------------------------------------------
SELECT p.first_name || ' ' || p.last_name AS participant,
       c.city_name,
       (SELECT COALESCE(SUM(pay.amount), 0)
        FROM payment pay JOIN registration r ON r.registration_id = pay.registration_id
        WHERE r.participant_id = p.participant_id AND pay.payment_status = 'COMPLETED') AS total_spent,
       ROUND((SELECT AVG(city_total) FROM (
                SELECT COALESCE(SUM(pay.amount), 0) AS city_total
                FROM participant p2
                LEFT JOIN registration r ON r.participant_id = p2.participant_id
                LEFT JOIN payment pay ON pay.registration_id = r.registration_id
                                     AND pay.payment_status = 'COMPLETED'
                WHERE p2.city_id = p.city_id
                GROUP BY p2.participant_id) x), 2) AS city_average
FROM   participant p
JOIN   city c ON c.city_id = p.city_id
ORDER  BY total_spent DESC
LIMIT  10;

-- ---------------------------------------------------------------------
-- Q10. EXISTS and NOT EXISTS
-- a) Participants who attended an event but never left feedback
--    (target for a feedback reminder e-mail)
-- ---------------------------------------------------------------------
SELECT p.participant_id, p.first_name, p.last_name, p.email
FROM   participant p
WHERE  EXISTS (SELECT 1 FROM registration r
               WHERE r.participant_id = p.participant_id AND r.status = 'ATTENDED')
  AND  NOT EXISTS (SELECT 1 FROM registration r
                   JOIN feedback f ON f.registration_id = r.registration_id
                   WHERE r.participant_id = p.participant_id)
ORDER  BY p.last_name;

-- b) Venues that have NO upcoming event (available for new bookings)
SELECT v.venue_name, c.city_name, v.capacity
FROM   venue v JOIN city c ON c.city_id = v.city_id
WHERE  NOT EXISTS (SELECT 1 FROM event e
                   WHERE e.venue_id = v.venue_id
                     AND e.start_datetime > DATE '2026-12-12'
                     AND e.status <> 'CANCELLED')
ORDER  BY v.capacity DESC;

-- ---------------------------------------------------------------------
-- Q11. Set operators: UNION, INTERSECT, EXCEPT
-- a) UNION: one contact list of all speakers and staff (newsletter)
-- ---------------------------------------------------------------------
SELECT first_name, last_name, email, 'SPEAKER' AS contact_type FROM speaker
UNION
SELECT first_name, last_name, email, 'STAFF'   FROM staff
ORDER  BY contact_type, last_name;

-- b) INTERSECT: participants who attended BOTH a conference and a concert
SELECT p.first_name, p.last_name
FROM   participant p JOIN registration r USING (participant_id)
JOIN   event e USING (event_id)
WHERE  e.event_type = 'CONFERENCE' AND r.status = 'ATTENDED'
INTERSECT
SELECT p.first_name, p.last_name
FROM   participant p JOIN registration r USING (participant_id)
JOIN   event e USING (event_id)
WHERE  e.event_type = 'CONCERT' AND r.status = 'ATTENDED'
ORDER  BY last_name;

-- c) EXCEPT: participants active in 2026 who have NOT registered for any
--    2027 event yet (retention campaign)
SELECT p.participant_id, p.first_name, p.last_name
FROM   participant p JOIN registration r USING (participant_id)
JOIN   event e USING (event_id)
WHERE  EXTRACT(YEAR FROM e.start_datetime) = 2026
EXCEPT
SELECT p.participant_id, p.first_name, p.last_name
FROM   participant p JOIN registration r USING (participant_id)
JOIN   event e USING (event_id)
WHERE  EXTRACT(YEAR FROM e.start_datetime) = 2027
ORDER  BY participant_id
LIMIT  15;
