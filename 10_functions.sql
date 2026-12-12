-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 10: User-defined functions (6 functions + test executions)
-- =====================================================================

SET client_encoding = 'UTF8';

-- ---------------------------------------------------------------------
-- F1. fn_event_revenue(event_id)
-- Total COMPLETED ticket payments of an event.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_event_revenue(p_event_id INT)
RETURNS NUMERIC
LANGUAGE sql STABLE
AS $$
    SELECT COALESCE(SUM(p.amount), 0)
    FROM   payment p
    JOIN   registration r ON r.registration_id = p.registration_id
    WHERE  r.event_id = p_event_id
      AND  p.payment_status = 'COMPLETED';
$$;

-- ---------------------------------------------------------------------
-- F2. fn_available_seats(event_id)
-- Remaining seats = event capacity - sold tickets. Raises an error for
-- an unknown event.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_available_seats(p_event_id INT)
RETURNS INT
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_capacity INT;
    v_sold     INT;
BEGIN
    SELECT max_capacity INTO v_capacity FROM event WHERE event_id = p_event_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event % does not exist', p_event_id;
    END IF;

    SELECT COALESCE(SUM(sold_count), 0) INTO v_sold
    FROM   ticket_type WHERE event_id = p_event_id;

    RETURN v_capacity - v_sold;
END;
$$;

-- ---------------------------------------------------------------------
-- F3. fn_discounted_price(ticket_type_id, purchase_time)
-- Early-bird pricing rule used by the ticket office:
--   >= 60 days before the event : 20 % discount
--   >= 30 days before the event : 10 % discount
--   otherwise                   : full price
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_discounted_price(p_ticket_type_id INT,
                                               p_purchase_time TIMESTAMP DEFAULT LOCALTIMESTAMP)
RETURNS NUMERIC(10,2)
LANGUAGE plpgsql STABLE
AS $$
DECLARE
    v_price  NUMERIC(10,2);
    v_start  TIMESTAMP;
    v_days   INT;
BEGIN
    SELECT tt.price, e.start_datetime INTO v_price, v_start
    FROM   ticket_type tt JOIN event e ON e.event_id = tt.event_id
    WHERE  tt.ticket_type_id = p_ticket_type_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ticket type % does not exist', p_ticket_type_id;
    END IF;

    v_days := v_start::date - p_purchase_time::date;

    RETURN ROUND(v_price * CASE WHEN v_days >= 60 THEN 0.80
                                WHEN v_days >= 30 THEN 0.90
                                ELSE 1.00 END, 2);
END;
$$;

-- ---------------------------------------------------------------------
-- F4. fn_participant_total_spent(participant_id)
-- Net amount a participant has paid (completed payments).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_participant_total_spent(p_participant_id INT)
RETURNS NUMERIC
LANGUAGE sql STABLE
AS $$
    SELECT COALESCE(SUM(p.amount), 0)
    FROM   payment p
    JOIN   registration r ON r.registration_id = p.registration_id
    WHERE  r.participant_id = p_participant_id
      AND  p.payment_status = 'COMPLETED';
$$;

-- ---------------------------------------------------------------------
-- F5. fn_event_avg_rating(event_id)
-- Average feedback score, NULL when the event has no reviews.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_event_avg_rating(p_event_id INT)
RETURNS NUMERIC(3,2)
LANGUAGE sql STABLE
AS $$
    SELECT ROUND(AVG(f.rating), 2)
    FROM   feedback f
    JOIN   registration r ON r.registration_id = f.registration_id
    WHERE  r.event_id = p_event_id;
$$;

-- ---------------------------------------------------------------------
-- F6. fn_events_by_city(city_name, from_date)  -- table function
-- Upcoming events in a city with availability (used by the web site's
-- "events near you" page).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_events_by_city(p_city VARCHAR,
                                             p_from DATE DEFAULT CURRENT_DATE)
RETURNS TABLE (event_id INT, title VARCHAR, event_type VARCHAR,
               start_datetime TIMESTAMP, venue_name VARCHAR,
               lowest_price NUMERIC, seats_left INT)
LANGUAGE plpgsql STABLE
AS $$
BEGIN
    RETURN QUERY
    SELECT e.event_id, e.title, e.event_type, e.start_datetime, v.venue_name,
           MIN(tt.price), fn_available_seats(e.event_id)
    FROM   event e
    JOIN   venue v       ON v.venue_id = e.venue_id
    JOIN   city c        ON c.city_id = v.city_id
    JOIN   ticket_type tt ON tt.event_id = e.event_id
    WHERE  c.city_name ILIKE p_city
      AND  e.start_datetime >= p_from
      AND  e.status IN ('OPEN', 'SOLD_OUT', 'PLANNED')
    GROUP  BY e.event_id, v.venue_name
    ORDER  BY e.start_datetime;
END;
$$;

-- =====================================================================
-- TEST EXECUTIONS
-- =====================================================================
-- F1: revenue of the three largest completed events
SELECT event_id, title, fn_event_revenue(event_id) AS revenue
FROM   event WHERE status = 'COMPLETED'
ORDER  BY revenue DESC LIMIT 3;

-- F2: seats left for upcoming events
SELECT event_id, title, max_capacity, fn_available_seats(event_id) AS seats_left
FROM   event WHERE status IN ('OPEN','SOLD_OUT') ORDER BY start_datetime;

-- F2: error handling for a non-existing event (EXPECTED ERROR)
SELECT fn_available_seats(9999);

-- F3: price of the Cloud Native Turkiye 'Standard' ticket bought at
--     different moments (early bird vs. last minute)
SELECT tt.ticket_type_id, e.title, tt.type_name, tt.price AS list_price,
       fn_discounted_price(tt.ticket_type_id, TIMESTAMP '2026-11-01 12:00') AS bought_1_nov,
       fn_discounted_price(tt.ticket_type_id, TIMESTAMP '2027-01-10 12:00') AS bought_10_jan,
       fn_discounted_price(tt.ticket_type_id, TIMESTAMP '2027-02-10 12:00') AS bought_10_feb
FROM   ticket_type tt JOIN event e ON e.event_id = tt.event_id
WHERE  e.title = 'Cloud Native Turkiye 2027' AND tt.type_name = 'Standard';

-- F4: top 5 spenders
SELECT participant_id, first_name || ' ' || last_name AS participant,
       fn_participant_total_spent(participant_id) AS total_spent
FROM   participant ORDER BY total_spent DESC LIMIT 5;

-- F5: average rating of completed concerts
SELECT e.title, fn_event_avg_rating(e.event_id) AS avg_rating
FROM   event e WHERE e.event_type = 'CONCERT' AND e.status = 'COMPLETED'
ORDER  BY avg_rating DESC NULLS LAST;

-- F6: upcoming events in Istanbul and in Ankara after 12 Dec 2026
SELECT * FROM fn_events_by_city('Istanbul', DATE '2026-12-12');
SELECT * FROM fn_events_by_city('ankara',   DATE '2026-12-12');
