-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 11: Stored procedures (6 procedures + test executions)
-- Every procedure validates its input and raises a clear error message.
-- Because a CALL runs inside one transaction, any error rolls back all
-- changes made by the procedure (atomic business operation).
-- Note: ticket_type.sold_count is maintained by a trigger (file 12);
-- the procedures check availability against the ticket table itself,
-- so they are correct whether or not the trigger exists yet.
-- =====================================================================

SET client_encoding = 'UTF8';

-- ---------------------------------------------------------------------
-- P1. sp_register_participant
-- Registers a new customer after validating the e-mail address.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_register_participant(
    p_first_name  VARCHAR,
    p_last_name   VARCHAR,
    p_email       VARCHAR,
    p_phone       VARCHAR,
    p_birth_date  DATE,
    p_city_name   VARCHAR,
    INOUT p_participant_id INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_city_id INT;
BEGIN
    IF COALESCE(TRIM(p_first_name), '') = '' OR COALESCE(TRIM(p_last_name), '') = '' THEN
        RAISE EXCEPTION 'First name and last name are required';
    END IF;
    IF p_email !~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$' THEN
        RAISE EXCEPTION 'Invalid e-mail address: %', p_email;
    END IF;
    IF EXISTS (SELECT 1 FROM participant WHERE lower(email) = lower(p_email)) THEN
        RAISE EXCEPTION 'A participant with e-mail % is already registered', p_email;
    END IF;
    IF p_birth_date IS NOT NULL AND p_birth_date > CURRENT_DATE - INTERVAL '12 years' THEN
        RAISE EXCEPTION 'Participants must be at least 12 years old';
    END IF;

    SELECT city_id INTO v_city_id FROM city WHERE city_name ILIKE p_city_name;  -- NULL if unknown

    INSERT INTO participant (first_name, last_name, email, phone, birth_date, city_id)
    VALUES (INITCAP(TRIM(p_first_name)), INITCAP(TRIM(p_last_name)), lower(p_email),
            p_phone, p_birth_date, v_city_id)
    RETURNING participant_id INTO p_participant_id;

    RAISE NOTICE 'Participant % registered with id %', p_email, p_participant_id;
END;
$$;

-- ---------------------------------------------------------------------
-- P2. sp_purchase_ticket
-- Complete ticket sale: registration (create or reuse) + N tickets +
-- payment, with early-bird pricing (fn_discounted_price).
-- The ticket_type row is locked (FOR UPDATE) so two concurrent buyers
-- cannot oversell the last seats.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_purchase_ticket(
    p_participant_id  INT,
    p_ticket_type_id  INT,
    p_quantity        INT,
    p_payment_method  VARCHAR,
    INOUT p_registration_id INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_event_id    INT;
    v_status      VARCHAR;
    v_quota       INT;
    v_sold        INT;
    v_unit_price  NUMERIC(10,2);
    v_reg_status  VARCHAR;
    v_ticket_id   INT;
    v_pay_status  VARCHAR;
BEGIN
    IF p_quantity IS NULL OR p_quantity NOT BETWEEN 1 AND 5 THEN
        RAISE EXCEPTION 'Quantity must be between 1 and 5 (given: %)', p_quantity;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM participant WHERE participant_id = p_participant_id) THEN
        RAISE EXCEPTION 'Participant % does not exist', p_participant_id;
    END IF;

    -- lock the ticket category for the duration of the transaction
    SELECT tt.event_id, tt.quota, e.status
    INTO   v_event_id, v_quota, v_status
    FROM   ticket_type tt JOIN event e ON e.event_id = tt.event_id
    WHERE  tt.ticket_type_id = p_ticket_type_id
    FOR UPDATE OF tt;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ticket type % does not exist', p_ticket_type_id;
    END IF;
    IF v_status <> 'OPEN' THEN
        RAISE EXCEPTION 'Tickets cannot be sold: event % is %', v_event_id, v_status;
    END IF;

    SELECT COUNT(*) INTO v_sold
    FROM   ticket WHERE ticket_type_id = p_ticket_type_id AND status IN ('ACTIVE','USED');
    IF v_sold + p_quantity > v_quota THEN
        RAISE EXCEPTION 'Only % ticket(s) left in this category', v_quota - v_sold;
    END IF;

    v_unit_price := fn_discounted_price(p_ticket_type_id, LOCALTIMESTAMP);
    v_pay_status := CASE WHEN p_payment_method = 'BANK_TRANSFER' THEN 'PENDING' ELSE 'COMPLETED' END;
    v_reg_status := CASE WHEN v_pay_status = 'PENDING' THEN 'PENDING' ELSE 'CONFIRMED' END;

    -- reuse an existing registration for the same event, otherwise create one
    SELECT registration_id INTO p_registration_id
    FROM   registration
    WHERE  participant_id = p_participant_id AND event_id = v_event_id;

    IF p_registration_id IS NULL THEN
        INSERT INTO registration (participant_id, event_id, status)
        VALUES (p_participant_id, v_event_id, v_reg_status)
        RETURNING registration_id INTO p_registration_id;
    ELSE
        UPDATE registration SET status = v_reg_status
        WHERE  registration_id = p_registration_id;
    END IF;

    FOR i IN 1 .. p_quantity LOOP
        v_ticket_id := nextval('ticket_ticket_id_seq');
        INSERT INTO ticket (ticket_id, registration_id, ticket_type_id, ticket_code, purchase_price, status)
        VALUES (v_ticket_id, p_registration_id, p_ticket_type_id,
                'EV' || LPAD(v_event_id::text, 3, '0') || '-' || LPAD(v_ticket_id::text, 5, '0'),
                v_unit_price, 'ACTIVE');
    END LOOP;

    INSERT INTO payment (registration_id, amount, payment_method, payment_status, transaction_ref)
    VALUES (p_registration_id, v_unit_price * p_quantity, p_payment_method, v_pay_status,
            'TXN' || TO_CHAR(LOCALTIMESTAMP, 'YYYYMMDDHH24MISS') || LPAD(p_registration_id::text, 5, '0')
                  || LPAD(v_ticket_id::text, 6, '0'));

    RAISE NOTICE 'Registration %: % ticket(s) x % TRY, payment %',
                 p_registration_id, p_quantity, v_unit_price, v_pay_status;
END;
$$;

-- ---------------------------------------------------------------------
-- P3. sp_cancel_registration
-- Cancels a registration: tickets -> CANCELLED, payments -> REFUNDED.
-- Not allowed for events that already took place.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_cancel_registration(p_registration_id INT, p_reason TEXT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status     VARCHAR;
    v_start      TIMESTAMP;
    v_refund     NUMERIC := 0;
BEGIN
    SELECT r.status, e.start_datetime INTO v_status, v_start
    FROM   registration r JOIN event e ON e.event_id = r.event_id
    WHERE  r.registration_id = p_registration_id
    FOR UPDATE OF r;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Registration % does not exist', p_registration_id;
    END IF;
    IF v_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Registration % is already cancelled', p_registration_id;
    END IF;
    IF v_status IN ('ATTENDED','NO_SHOW') OR v_start <= LOCALTIMESTAMP THEN
        RAISE EXCEPTION 'Registration % cannot be cancelled: the event has already started', p_registration_id;
    END IF;

    UPDATE ticket SET status = 'CANCELLED'
    WHERE  registration_id = p_registration_id AND status = 'ACTIVE';

    UPDATE payment SET payment_status = 'REFUNDED'
    WHERE  registration_id = p_registration_id AND payment_status IN ('COMPLETED','PENDING');

    SELECT COALESCE(SUM(amount), 0) INTO v_refund
    FROM   payment WHERE registration_id = p_registration_id AND payment_status = 'REFUNDED';

    UPDATE registration SET status = 'CANCELLED' WHERE registration_id = p_registration_id;

    RAISE NOTICE 'Registration % cancelled (%). Refunded amount: % TRY',
                 p_registration_id, COALESCE(p_reason, 'no reason given'), v_refund;
END;
$$;

-- ---------------------------------------------------------------------
-- P4. sp_check_in
-- Gate check-in with the ticket code: ticket -> USED, registration ->
-- ATTENDED. Only possible from 1 day before the event until its end and
-- only for paid registrations.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_check_in(p_ticket_code VARCHAR)
LANGUAGE plpgsql
AS $$
DECLARE
    v_ticket_id   INT;
    v_t_status    VARCHAR;
    v_reg_id      INT;
    v_reg_status  VARCHAR;
    v_start       TIMESTAMP;
    v_end         TIMESTAMP;
BEGIN
    SELECT t.ticket_id, t.status, r.registration_id, r.status, e.start_datetime, e.end_datetime
    INTO   v_ticket_id, v_t_status, v_reg_id, v_reg_status, v_start, v_end
    FROM   ticket t
    JOIN   registration r ON r.registration_id = t.registration_id
    JOIN   event e        ON e.event_id = r.event_id
    WHERE  t.ticket_code = p_ticket_code
    FOR UPDATE OF t;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown ticket code %', p_ticket_code;
    END IF;
    IF v_t_status = 'USED' THEN
        RAISE EXCEPTION 'Ticket % has already been used', p_ticket_code;
    ELSIF v_t_status = 'CANCELLED' THEN
        RAISE EXCEPTION 'Ticket % is cancelled', p_ticket_code;
    END IF;
    IF v_reg_status = 'PENDING' THEN
        RAISE EXCEPTION 'Payment for ticket % has not been completed', p_ticket_code;
    END IF;
    IF LOCALTIMESTAMP NOT BETWEEN v_start - INTERVAL '1 day' AND v_end THEN
        RAISE EXCEPTION 'Check-in for ticket % is only possible between % and %',
                        p_ticket_code, v_start - INTERVAL '1 day', v_end;
    END IF;

    UPDATE ticket SET status = 'USED' WHERE ticket_id = v_ticket_id;
    UPDATE registration SET status = 'ATTENDED' WHERE registration_id = v_reg_id;

    RAISE NOTICE 'Ticket % checked in at %', p_ticket_code, LOCALTIMESTAMP(0);
END;
$$;

-- ---------------------------------------------------------------------
-- P5. sp_create_event
-- Creates an event, its subtype row (EER specialization) and two default
-- ticket categories in one atomic operation.
--   CONFERENCE: p_detail_1 = topic area
--   SEMINAR   : p_detail_1 = skill level (BEGINNER/INTERMEDIATE/ADVANCED)
--   CONCERT   : p_detail_1 = performer, p_detail_2 = genre
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_create_event(
    p_organizer_id   INT,
    p_venue_id       INT,
    p_title          VARCHAR,
    p_event_type     VARCHAR,
    p_start          TIMESTAMP,
    p_end            TIMESTAMP,
    p_capacity       INT,
    p_base_price     NUMERIC,
    p_detail_1       VARCHAR,
    p_detail_2       VARCHAR DEFAULT NULL,
    INOUT p_event_id INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_venue_capacity INT;
    v_coordinator    INT;
    v_type           VARCHAR := UPPER(p_event_type);
BEGIN
    IF v_type NOT IN ('CONFERENCE','SEMINAR','CONCERT') THEN
        RAISE EXCEPTION 'Unknown event type %', p_event_type;
    END IF;
    IF p_end <= p_start THEN
        RAISE EXCEPTION 'Event end must be after its start';
    END IF;
    IF p_base_price IS NULL OR p_base_price < 0 THEN
        RAISE EXCEPTION 'Base price must be zero or positive';
    END IF;

    SELECT capacity INTO v_venue_capacity FROM venue WHERE venue_id = p_venue_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Venue % does not exist', p_venue_id;
    END IF;
    IF p_capacity > v_venue_capacity THEN
        RAISE EXCEPTION 'Capacity % exceeds venue capacity %', p_capacity, v_venue_capacity;
    END IF;

    -- the organizer's first coordinator-type employee becomes coordinator
    SELECT staff_id INTO v_coordinator FROM staff
    WHERE  organizer_id = p_organizer_id
    ORDER  BY (manager_id IS NULL), staff_id LIMIT 1;

    INSERT INTO event (organizer_id, venue_id, coordinator_id, title, event_type,
                       start_datetime, end_datetime, max_capacity, status)
    VALUES (p_organizer_id, p_venue_id, v_coordinator, p_title, v_type,
            p_start, p_end, p_capacity, 'OPEN')
    RETURNING event_id INTO p_event_id;

    IF v_type = 'CONFERENCE' THEN
        INSERT INTO conference (event_id, topic_area, has_proceedings) VALUES (p_event_id, p_detail_1, FALSE);
        INSERT INTO ticket_type (event_id, type_name, price, quota) VALUES
            (p_event_id, 'Standard', p_base_price, p_capacity - p_capacity / 4),
            (p_event_id, 'Student',  ROUND(p_base_price * 0.4, -1), p_capacity / 4);
    ELSIF v_type = 'SEMINAR' THEN
        INSERT INTO seminar (event_id, skill_level, certificate_provided, duration_hours)
        VALUES (p_event_id, UPPER(p_detail_1), TRUE,
                ROUND(EXTRACT(EPOCH FROM (p_end - p_start)) / 3600.0, 1));
        INSERT INTO ticket_type (event_id, type_name, price, quota) VALUES
            (p_event_id, 'Standard', p_base_price, p_capacity - p_capacity / 3),
            (p_event_id, 'Student',  ROUND(p_base_price * 0.5, -1), p_capacity / 3);
    ELSE
        INSERT INTO concert (event_id, performer_name, genre) VALUES (p_event_id, p_detail_1, COALESCE(p_detail_2, 'Various'));
        INSERT INTO ticket_type (event_id, type_name, price, quota) VALUES
            (p_event_id, 'General Admission', p_base_price, p_capacity - p_capacity / 10),
            (p_event_id, 'VIP', p_base_price * 3, p_capacity / 10);
    END IF;

    RAISE NOTICE '% "%" created with id %', INITCAP(v_type), p_title, p_event_id;
END;
$$;

-- ---------------------------------------------------------------------
-- P6. sp_add_sponsor_to_event
-- Adds a sponsorship contract or upgrades an existing one (UPSERT).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_add_sponsor_to_event(
    p_event_id   INT,
    p_sponsor_id INT,
    p_level      VARCHAR,
    p_amount     NUMERIC)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status VARCHAR;
BEGIN
    SELECT status INTO v_status FROM event WHERE event_id = p_event_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event % does not exist', p_event_id;
    END IF;
    IF v_status IN ('COMPLETED','CANCELLED') THEN
        RAISE EXCEPTION 'Sponsors cannot be added to a % event', v_status;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM sponsor WHERE sponsor_id = p_sponsor_id) THEN
        RAISE EXCEPTION 'Sponsor % does not exist', p_sponsor_id;
    END IF;

    INSERT INTO event_sponsor (event_id, sponsor_id, sponsorship_level, amount, signed_date)
    VALUES (p_event_id, p_sponsor_id, UPPER(p_level), p_amount, CURRENT_DATE)
    ON CONFLICT (event_id, sponsor_id) DO UPDATE
        SET sponsorship_level = EXCLUDED.sponsorship_level,
            amount            = EXCLUDED.amount,
            signed_date       = EXCLUDED.signed_date;

    RAISE NOTICE 'Sponsor % linked to event % as % (% TRY)', p_sponsor_id, p_event_id, UPPER(p_level), p_amount;
END;
$$;

-- =====================================================================
-- TEST EXECUTIONS
-- =====================================================================

-- P1: register a new participant (success) ...
CALL sp_register_participant('elif', 'yaman', 'Elif.Yaman@example.com', '+90 535 444 55 66', '2001-06-15', 'Izmir');
SELECT participant_id, first_name, last_name, email, city_id FROM participant WHERE email = 'elif.yaman@example.com';
-- ... and the validation errors (EXPECTED ERRORS)
CALL sp_register_participant('Test', 'User', 'not-an-email', NULL, NULL, 'Ankara');
CALL sp_register_participant('Elif', 'Yaman', 'elif.yaman@example.com', NULL, NULL, 'Izmir');

-- P5: create a seminar happening today (used later for the check-in demo)
--     and a concert in 2027
CALL sp_create_event(3, 9, 'Database Systems Demo Day', 'SEMINAR',
                     (CURRENT_DATE + TIME '00:05')::timestamp, (CURRENT_DATE + TIME '23:55')::timestamp,
                     60, 250, 'INTERMEDIATE');
CALL sp_create_event(5, 6, 'Aegean Summer Rock Fest 2027', 'CONCERT',
                     TIMESTAMP '2027-07-10 19:00', TIMESTAMP '2027-07-10 23:59',
                     6000, 800, 'Kuzey Ruzgari', 'Rock');
SELECT e.event_id, e.title, e.event_type, e.status, s.skill_level, s.duration_hours,
       c.performer_name, c.genre
FROM   event e
LEFT JOIN seminar s ON s.event_id = e.event_id
LEFT JOIN concert c ON c.event_id = e.event_id
WHERE  e.title IN ('Database Systems Demo Day', 'Aegean Summer Rock Fest 2027');
SELECT tt.* FROM ticket_type tt JOIN event e USING (event_id)
WHERE  e.title IN ('Database Systems Demo Day', 'Aegean Summer Rock Fest 2027') ORDER BY ticket_type_id;
-- capacity larger than the venue (EXPECTED ERROR)
CALL sp_create_event(1, 11, 'Too Big Seminar', 'SEMINAR', TIMESTAMP '2027-09-01 10:00',
                     TIMESTAMP '2027-09-01 16:00', 900, 300, 'BEGINNER');

-- (CALL does not accept sub-queries as arguments, therefore the tests
--  look the ids up inside a DO block and pass variables.)

-- P2: the new participant buys 2 Standard tickets for the demo seminar
--     and 1 early-bird General Admission ticket for the 2027 concert
DO $$
DECLARE
    v_pid INT;
    v_tt1 INT;
    v_tt2 INT;
    v_reg INT;
BEGIN
    SELECT participant_id INTO v_pid FROM participant WHERE email = 'elif.yaman@example.com';
    SELECT tt.ticket_type_id INTO v_tt1 FROM ticket_type tt JOIN event e USING (event_id)
    WHERE  e.title = 'Database Systems Demo Day' AND tt.type_name = 'Standard';
    SELECT tt.ticket_type_id INTO v_tt2 FROM ticket_type tt JOIN event e USING (event_id)
    WHERE  e.title = 'Aegean Summer Rock Fest 2027' AND tt.type_name = 'General Admission';

    CALL sp_purchase_ticket(v_pid, v_tt1, 2, 'CREDIT_CARD', v_reg);
    RAISE NOTICE 'Demo day registration id: %', v_reg;
    v_reg := NULL;
    CALL sp_purchase_ticket(v_pid, v_tt2, 1, 'MOBILE_WALLET', v_reg);
    RAISE NOTICE 'Concert registration id: %', v_reg;
END $$;

SELECT r.registration_id, e.title, r.status, t.ticket_code, t.purchase_price, t.status AS ticket_status,
       p.amount, p.payment_status
FROM   registration r
JOIN   event e   ON e.event_id = r.event_id
JOIN   ticket t  ON t.registration_id = r.registration_id
JOIN   payment p ON p.registration_id = r.registration_id
WHERE  r.participant_id = (SELECT participant_id FROM participant WHERE email = 'elif.yaman@example.com')
ORDER  BY t.ticket_id;

-- buying for the SOLD_OUT Kubernetes seminar (EXPECTED ERROR)
DO $$
DECLARE v_tt INT; v_reg INT;
BEGIN
    SELECT ticket_type_id INTO v_tt FROM ticket_type WHERE event_id = 17 AND type_name = 'Standard';
    CALL sp_purchase_ticket(5, v_tt, 1, 'CREDIT_CARD', v_reg);
END $$;

-- invalid quantity (EXPECTED ERROR)
DO $$
DECLARE v_tt INT; v_reg INT;
BEGIN
    SELECT ticket_type_id INTO v_tt FROM ticket_type WHERE event_id = 8 AND type_name = 'Standard';
    CALL sp_purchase_ticket(5, v_tt, 9, 'CREDIT_CARD', v_reg);
END $$;

-- P4: check-in at the gate for the first demo-day ticket (success)
DO $$
DECLARE v_code VARCHAR;
BEGIN
    SELECT MIN(t.ticket_code) INTO v_code FROM ticket t JOIN ticket_type tt USING (ticket_type_id)
    JOIN event e ON e.event_id = tt.event_id WHERE e.title = 'Database Systems Demo Day';
    CALL sp_check_in(v_code);
END $$;

-- the same ticket again (EXPECTED ERROR: already used)
DO $$
DECLARE v_code VARCHAR;
BEGIN
    SELECT MIN(t.ticket_code) INTO v_code FROM ticket t JOIN ticket_type tt USING (ticket_type_id)
    JOIN event e ON e.event_id = tt.event_id WHERE e.title = 'Database Systems Demo Day';
    CALL sp_check_in(v_code);
END $$;

-- a ticket for a concert in 2027 (EXPECTED ERROR: too early)
DO $$
DECLARE v_code VARCHAR;
BEGIN
    SELECT MIN(t.ticket_code) INTO v_code FROM ticket t JOIN ticket_type tt USING (ticket_type_id)
    JOIN event e ON e.event_id = tt.event_id WHERE e.title = 'Aegean Summer Rock Fest 2027';
    CALL sp_check_in(v_code);
END $$;

SELECT t.ticket_code, t.status AS ticket_status, r.status AS registration_status
FROM   ticket t JOIN registration r USING (registration_id) JOIN event e USING (event_id)
WHERE  e.title = 'Database Systems Demo Day' ORDER BY t.ticket_id;

-- P3: cancel the first confirmed registration of Cloud Native Turkiye 2027
SELECT registration_id, participant_id, event_id, status
FROM   registration WHERE event_id = 8 AND status = 'CONFIRMED' ORDER BY registration_id LIMIT 1;
DO $$
DECLARE v_reg INT;
BEGIN
    SELECT registration_id INTO v_reg FROM registration
    WHERE  event_id = 8 AND status = 'CONFIRMED' ORDER BY registration_id LIMIT 1;
    CALL sp_cancel_registration(v_reg, 'Participant cannot travel');
END $$;
SELECT r.registration_id, r.status, t.ticket_code, t.status AS ticket_status, p.amount, p.payment_status
FROM   registration r JOIN ticket t USING (registration_id) JOIN payment p USING (registration_id)
WHERE  r.event_id = 8 AND r.status = 'CANCELLED' ORDER BY r.updated_at DESC LIMIT 2;

-- cancelling a registration of a completed event (EXPECTED ERROR)
DO $$
DECLARE v_reg INT;
BEGIN
    SELECT MIN(registration_id) INTO v_reg FROM registration WHERE status = 'ATTENDED';
    CALL sp_cancel_registration(v_reg);
END $$;

-- P6: add a new sponsor and upgrade an existing contract
DO $$
DECLARE v_sp INT;
BEGIN
    SELECT sponsor_id INTO v_sp FROM sponsor WHERE company_name = 'Guven Insurance';
    CALL sp_add_sponsor_to_event(8, v_sp, 'silver', 60000);
END $$;
CALL sp_add_sponsor_to_event(8, 12, 'platinum', 300000);
SELECT es.event_id, s.company_name, es.sponsorship_level, es.amount, es.signed_date
FROM   event_sponsor es JOIN sponsor s USING (sponsor_id) WHERE es.event_id = 8 ORDER BY es.amount DESC;

-- sponsor for a completed event (EXPECTED ERROR)
CALL sp_add_sponsor_to_event(1, 5, 'GOLD', 100000);
