-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 07: Aggregation (COUNT, SUM, AVG, MIN, MAX, GROUP BY, HAVING)
--          and Common Table Expressions (incl. a recursive CTE)
-- Queries Q12 - Q20
-- =====================================================================

SET client_encoding = 'UTF8';

-- ---------------------------------------------------------------------
-- Q12. Aggregation by event type (COUNT, SUM, AVG, MIN, MAX)
-- Business question: How do conferences, seminars and concerts compare
-- in tickets sold and ticket prices?
-- ---------------------------------------------------------------------
SELECT e.event_type,
       COUNT(DISTINCT e.event_id)        AS events,
       COUNT(t.ticket_id)                AS tickets_sold,
       SUM(t.purchase_price)             AS gross_ticket_sales,
       ROUND(AVG(t.purchase_price), 2)   AS avg_ticket_price,
       MIN(t.purchase_price)             AS cheapest_ticket,
       MAX(t.purchase_price)             AS most_expensive_ticket
FROM   event e
JOIN   ticket_type tt ON tt.event_id = e.event_id
JOIN   ticket t       ON t.ticket_type_id = tt.ticket_type_id
WHERE  t.status IN ('ACTIVE', 'USED')
GROUP  BY e.event_type
ORDER  BY gross_ticket_sales DESC;

-- ---------------------------------------------------------------------
-- Q13. GROUP BY + HAVING
-- Business question: Which months had more than 15 000 TRY of completed
-- ticket payments?
-- ---------------------------------------------------------------------
SELECT TO_CHAR(DATE_TRUNC('month', payment_date), 'YYYY-MM') AS sales_month,
       COUNT(*)                     AS payments,
       SUM(amount)                  AS revenue,
       ROUND(AVG(amount), 2)        AS avg_basket
FROM   payment
WHERE  payment_status = 'COMPLETED'
GROUP  BY DATE_TRUNC('month', payment_date)
HAVING SUM(amount) > 15000
ORDER  BY sales_month;

-- ---------------------------------------------------------------------
-- Q14. GROUP BY + HAVING on organizers
-- Business question: Which organizers ran at least 2 non-cancelled events
-- and what is their attendance rate?
-- ---------------------------------------------------------------------
SELECT o.organizer_name,
       COUNT(DISTINCT e.event_id)                                       AS events,
       COUNT(r.registration_id)                                         AS registrations,
       COUNT(*) FILTER (WHERE r.status = 'ATTENDED')                    AS attended,
       ROUND(100.0 * COUNT(*) FILTER (WHERE r.status = 'ATTENDED')
             / NULLIF(COUNT(*) FILTER (WHERE r.status IN ('ATTENDED','NO_SHOW')), 0), 1)
                                                                        AS attendance_rate_pct
FROM   organizer o
JOIN   event e        ON e.organizer_id = o.organizer_id AND e.status <> 'CANCELLED'
LEFT JOIN registration r ON r.event_id = e.event_id
GROUP  BY o.organizer_id
HAVING COUNT(DISTINCT e.event_id) >= 2
ORDER  BY registrations DESC;

-- ---------------------------------------------------------------------
-- Q15. Ticket type performance
-- Business question: Which ticket categories sell best overall?
-- ---------------------------------------------------------------------
SELECT tt.type_name,
       COUNT(DISTINCT tt.event_id)          AS events_offering,
       SUM(tt.sold_count)                   AS sold,
       SUM(tt.quota)                        AS quota,
       ROUND(AVG(tt.price), 2)              AS avg_list_price
FROM   ticket_type tt
GROUP  BY tt.type_name
HAVING SUM(tt.sold_count) > 0
ORDER  BY sold DESC;

-- ---------------------------------------------------------------------
-- Q16. Feedback statistics with HAVING
-- Business question: Which completed events have at least 3 reviews and
-- what is their average rating?
-- ---------------------------------------------------------------------
SELECT e.title,
       COUNT(f.feedback_id)        AS reviews,
       ROUND(AVG(f.rating), 2)     AS avg_rating,
       MIN(f.rating)               AS worst,
       MAX(f.rating)               AS best
FROM   event e
JOIN   registration r ON r.event_id = e.event_id
JOIN   feedback f     ON f.registration_id = r.registration_id
GROUP  BY e.event_id
HAVING COUNT(f.feedback_id) >= 3
ORDER  BY avg_rating DESC, reviews DESC;

-- ---------------------------------------------------------------------
-- Q17. CTE + window function
-- Business question: Who are the top 10 customers by total spending and
-- what is their rank?
-- ---------------------------------------------------------------------
WITH participant_spending AS (
    SELECT r.participant_id,
           SUM(p.amount)                 AS total_spent,
           COUNT(DISTINCT r.event_id)    AS events_paid
    FROM   registration r
    JOIN   payment p ON p.registration_id = r.registration_id
    WHERE  p.payment_status = 'COMPLETED'
    GROUP  BY r.participant_id
)
SELECT RANK() OVER (ORDER BY ps.total_spent DESC) AS spending_rank,
       pa.first_name || ' ' || pa.last_name        AS participant,
       ps.events_paid,
       ps.total_spent
FROM   participant_spending ps
JOIN   participant pa ON pa.participant_id = ps.participant_id
ORDER  BY spending_rank
LIMIT  10;

-- ---------------------------------------------------------------------
-- Q18. Multiple CTEs
-- Business question: What is the financial result of each completed
-- event: ticket revenue + sponsorship - speaker fees?
-- ---------------------------------------------------------------------
WITH ticket_income AS (
    SELECT r.event_id, SUM(p.amount) AS ticket_revenue
    FROM   payment p JOIN registration r ON r.registration_id = p.registration_id
    WHERE  p.payment_status = 'COMPLETED'
    GROUP  BY r.event_id
), sponsor_income AS (
    SELECT event_id, SUM(amount) AS sponsor_revenue
    FROM   event_sponsor
    GROUP  BY event_id
), speaker_cost AS (
    SELECT ss.event_id, SUM(sp.speaker_fee) AS speaker_fees
    FROM   session_speaker ss JOIN speaker sp ON sp.speaker_id = ss.speaker_id
    GROUP  BY ss.event_id
)
SELECT e.title,
       e.event_type,
       COALESCE(ti.ticket_revenue, 0)  AS ticket_revenue,
       COALESCE(si.sponsor_revenue, 0) AS sponsor_revenue,
       COALESCE(sc.speaker_fees, 0)    AS speaker_fees,
       COALESCE(ti.ticket_revenue, 0) + COALESCE(si.sponsor_revenue, 0)
         - COALESCE(sc.speaker_fees, 0) AS net_result
FROM   event e
LEFT JOIN ticket_income  ti ON ti.event_id = e.event_id
LEFT JOIN sponsor_income si ON si.event_id = e.event_id
LEFT JOIN speaker_cost   sc ON sc.event_id = e.event_id
WHERE  e.status = 'COMPLETED'
ORDER  BY net_result DESC;

-- ---------------------------------------------------------------------
-- Q19. Recursive CTE
-- Business question: Show the complete reporting hierarchy of staff,
-- with the level and the management chain.
-- ---------------------------------------------------------------------
WITH RECURSIVE hierarchy AS (
    SELECT staff_id, organizer_id, first_name || ' ' || last_name AS name,
           job_title, manager_id, 1 AS level,
           (first_name || ' ' || last_name)::text AS chain
    FROM   staff
    WHERE  manager_id IS NULL
    UNION ALL
    SELECT s.staff_id, s.organizer_id, s.first_name || ' ' || s.last_name,
           s.job_title, s.manager_id, h.level + 1,
           h.chain || ' > ' || s.first_name || ' ' || s.last_name
    FROM   staff s
    JOIN   hierarchy h ON s.manager_id = h.staff_id
)
SELECT o.organizer_name, h.level, h.name, h.job_title, h.chain
FROM   hierarchy h JOIN organizer o ON o.organizer_id = h.organizer_id
WHERE  o.organizer_id IN (SELECT organizer_id FROM staff GROUP BY organizer_id HAVING COUNT(*) > 1)
ORDER  BY o.organizer_name, h.level, h.name;

-- ---------------------------------------------------------------------
-- Q20. CTE for occupancy analysis of upcoming events
-- Business question: Which upcoming events are selling slowly
-- (occupancy below 1 %) and need marketing support?
-- ---------------------------------------------------------------------
WITH upcoming AS (
    SELECT e.event_id, e.title, e.start_datetime, e.max_capacity,
           SUM(tt.sold_count) AS sold
    FROM   event e JOIN ticket_type tt ON tt.event_id = e.event_id
    WHERE  e.start_datetime > DATE '2026-12-12'
      AND  e.status IN ('OPEN', 'SOLD_OUT')
    GROUP  BY e.event_id
)
SELECT title,
       start_datetime::date                          AS event_date,
       (start_datetime::date - DATE '2026-12-12')    AS days_left,
       sold,
       max_capacity,
       ROUND(100.0 * sold / max_capacity, 2)         AS occupancy_pct,
       CASE WHEN sold = max_capacity THEN 'SOLD OUT'
            WHEN 100.0 * sold / max_capacity < 1 THEN 'NEEDS MARKETING'
            ELSE 'ON TRACK' END                      AS sales_status
FROM   upcoming
ORDER  BY occupancy_pct;
