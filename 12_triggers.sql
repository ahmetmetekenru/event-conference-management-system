-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 12: Triggers (9 triggers using 8 trigger functions + tests)
--
--  #  Trigger                       Table        Timing / Event
--  1  trg_ticket_sold_count         ticket       AFTER INSERT/UPDATE OF status/DELETE
--  2  trg_ticket_before_insert      ticket       BEFORE INSERT
--  3  trg_event_auto_sold_out       ticket_type  AFTER UPDATE OF sold_count
--  4  trg_event_status_transition   event        BEFORE UPDATE OF status
--  5  trg_event_venue_check         event        BEFORE INSERT/UPDATE
--  6  trg_audit_payment / _event    payment, event  AFTER INSERT/UPDATE/DELETE
--  7  trg_registration_touch        registration BEFORE UPDATE
--  8  trg_feedback_validate         feedback     BEFORE INSERT
-- =====================================================================

SET client_encoding = 'UTF8';

-- One-time synchronisation: rows inserted before the triggers existed
-- (sample data and file 11 tests) get correct counters.
UPDATE ticket_type tt
SET    sold_count = (SELECT COUNT(*) FROM ticket t
                     WHERE t.ticket_type_id = tt.ticket_type_id AND t.status IN ('ACTIVE','USED'));

-- ---------------------------------------------------------------------
-- T1. Keep ticket_type.sold_count up to date ("inventory after a sale")
-- Event : AFTER INSERT OR UPDATE OF status OR DELETE ON ticket
-- Effect: +1 when an ACTIVE/USED ticket appears, -1 when it is cancelled
--         or deleted. Updates the related TICKET_TYPE row.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_ticket_sold_count()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_old_counts BOOLEAN := (TG_OP <> 'INSERT') AND OLD.status IN ('ACTIVE','USED');
    v_new_counts BOOLEAN := (TG_OP <> 'DELETE') AND NEW.status IN ('ACTIVE','USED');
BEGIN
    IF v_new_counts AND NOT v_old_counts THEN
        UPDATE ticket_type SET sold_count = sold_count + 1 WHERE ticket_type_id = NEW.ticket_type_id;
    ELSIF v_old_counts AND NOT v_new_counts THEN
        UPDATE ticket_type SET sold_count = sold_count - 1 WHERE ticket_type_id = OLD.ticket_type_id;
    END IF;
    RETURN NULL;   -- AFTER trigger: return value ignored
END;
$$;

DROP TRIGGER IF EXISTS trg_ticket_sold_count ON ticket;
CREATE TRIGGER trg_ticket_sold_count
AFTER INSERT OR UPDATE OF status OR DELETE ON ticket
FOR EACH ROW EXECUTE FUNCTION trgfn_ticket_sold_count();

-- ---------------------------------------------------------------------
-- T2. Validate a new ticket and fill defaults
-- Event : BEFORE INSERT ON ticket
-- Condition: event must be OPEN, category must not be sold out
-- Effect: rejects invalid sales; sets purchase_price (early-bird price)
--         and ticket_code when they are not supplied.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_ticket_before_insert()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_event_id INT;
    v_status   VARCHAR;
    v_quota    INT;
    v_sold     INT;
BEGIN
    SELECT tt.event_id, e.status, tt.quota, tt.sold_count
    INTO   v_event_id, v_status, v_quota, v_sold
    FROM   ticket_type tt JOIN event e ON e.event_id = tt.event_id
    WHERE  tt.ticket_type_id = NEW.ticket_type_id;

    IF v_status <> 'OPEN' THEN
        RAISE EXCEPTION 'Trigger: cannot issue a ticket for an event with status %', v_status;
    END IF;
    IF NEW.status IN ('ACTIVE','USED') AND v_sold >= v_quota THEN
        RAISE EXCEPTION 'Trigger: ticket category % is sold out (% / %)', NEW.ticket_type_id, v_sold, v_quota;
    END IF;

    IF NEW.purchase_price IS NULL THEN
        NEW.purchase_price := fn_discounted_price(NEW.ticket_type_id, LOCALTIMESTAMP);
    END IF;
    IF NEW.ticket_code IS NULL THEN
        NEW.ticket_code := 'EV' || LPAD(v_event_id::text, 3, '0') || '-' || LPAD(NEW.ticket_id::text, 5, '0');
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_ticket_before_insert ON ticket;
CREATE TRIGGER trg_ticket_before_insert
BEFORE INSERT ON ticket
FOR EACH ROW EXECUTE FUNCTION trgfn_ticket_before_insert();

-- ---------------------------------------------------------------------
-- T3. Automatic SOLD_OUT / re-OPEN of an event
-- Event : AFTER UPDATE OF sold_count ON ticket_type
-- Effect: when every category of an OPEN event is full -> SOLD_OUT;
--         when a SOLD_OUT event gets a free seat again -> OPEN.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_event_auto_sold_out()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_free INT;
BEGIN
    SELECT SUM(quota - sold_count) INTO v_free FROM ticket_type WHERE event_id = NEW.event_id;

    IF v_free = 0 THEN
        UPDATE event SET status = 'SOLD_OUT' WHERE event_id = NEW.event_id AND status = 'OPEN';
    ELSIF v_free > 0 THEN
        UPDATE event SET status = 'OPEN' WHERE event_id = NEW.event_id AND status = 'SOLD_OUT';
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_event_auto_sold_out ON ticket_type;
CREATE TRIGGER trg_event_auto_sold_out
AFTER UPDATE OF sold_count ON ticket_type
FOR EACH ROW WHEN (OLD.sold_count IS DISTINCT FROM NEW.sold_count)
EXECUTE FUNCTION trgfn_event_auto_sold_out();

-- ---------------------------------------------------------------------
-- T4. Prevent invalid event status transitions (state machine)
-- Event : BEFORE UPDATE OF status ON event
--   PLANNED  -> OPEN, CANCELLED
--   OPEN     -> SOLD_OUT, COMPLETED, CANCELLED
--   SOLD_OUT -> OPEN, COMPLETED, CANCELLED
--   COMPLETED, CANCELLED -> (final states)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_event_status_transition()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.status = OLD.status THEN
        RETURN NEW;
    END IF;
    IF NOT (
        (OLD.status = 'PLANNED'  AND NEW.status IN ('OPEN','CANCELLED')) OR
        (OLD.status = 'OPEN'     AND NEW.status IN ('SOLD_OUT','COMPLETED','CANCELLED')) OR
        (OLD.status = 'SOLD_OUT' AND NEW.status IN ('OPEN','COMPLETED','CANCELLED'))
    ) THEN
        RAISE EXCEPTION 'Trigger: invalid status change % -> % for event %', OLD.status, NEW.status, OLD.event_id;
    END IF;
    IF NEW.status = 'COMPLETED' AND OLD.end_datetime > LOCALTIMESTAMP THEN
        RAISE EXCEPTION 'Trigger: event % cannot be completed before it ends (%)', OLD.event_id, OLD.end_datetime;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_event_status_transition ON event;
CREATE TRIGGER trg_event_status_transition
BEFORE UPDATE OF status ON event
FOR EACH ROW EXECUTE FUNCTION trgfn_event_status_transition();

-- ---------------------------------------------------------------------
-- T5. Venue rules: capacity and double-booking
-- Event : BEFORE INSERT OR UPDATE OF venue_id, start_datetime,
--         end_datetime, max_capacity ON event
-- Effect: rejects an event bigger than the venue or overlapping another
--         non-cancelled event at the same venue.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_event_venue_check()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_capacity INT;
    v_conflict VARCHAR;
BEGIN
    SELECT capacity INTO v_capacity FROM venue WHERE venue_id = NEW.venue_id;
    IF NEW.max_capacity > v_capacity THEN
        RAISE EXCEPTION 'Trigger: event capacity % exceeds venue capacity %', NEW.max_capacity, v_capacity;
    END IF;

    SELECT title INTO v_conflict
    FROM   event
    WHERE  venue_id = NEW.venue_id
      AND  event_id <> COALESCE(NEW.event_id, -1)
      AND  status <> 'CANCELLED'
      AND  NEW.status <> 'CANCELLED'
      AND  tsrange(start_datetime, end_datetime) && tsrange(NEW.start_datetime, NEW.end_datetime)
    LIMIT 1;

    IF v_conflict IS NOT NULL THEN
        RAISE EXCEPTION 'Trigger: venue is already booked for "%" at that time', v_conflict;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_event_venue_check ON event;
CREATE TRIGGER trg_event_venue_check
BEFORE INSERT OR UPDATE OF venue_id, start_datetime, end_datetime, max_capacity ON event
FOR EACH ROW EXECUTE FUNCTION trgfn_event_venue_check();

-- ---------------------------------------------------------------------
-- T6. Audit trail of important business records
-- Event : AFTER INSERT OR UPDATE OR DELETE ON payment / ON event (status)
-- Effect: writes old and new row (JSONB), user and time into audit_log.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_audit()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_id INT;
BEGIN
    IF TG_OP = 'DELETE' THEN
        v_id := (to_jsonb(OLD) ->> TG_ARGV[0])::int;
        INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data)
        VALUES (TG_TABLE_NAME, TG_OP, v_id, to_jsonb(OLD), NULL);
        RETURN OLD;
    END IF;

    v_id := (to_jsonb(NEW) ->> TG_ARGV[0])::int;
    INSERT INTO audit_log (table_name, operation, record_id, old_data, new_data)
    VALUES (TG_TABLE_NAME, TG_OP, v_id,
            CASE WHEN TG_OP = 'UPDATE' THEN to_jsonb(OLD) END, to_jsonb(NEW));
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_audit_payment ON payment;
CREATE TRIGGER trg_audit_payment
AFTER INSERT OR UPDATE OR DELETE ON payment
FOR EACH ROW EXECUTE FUNCTION trgfn_audit('payment_id');

DROP TRIGGER IF EXISTS trg_audit_event_status ON event;
CREATE TRIGGER trg_audit_event_status
AFTER UPDATE OF status ON event
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION trgfn_audit('event_id');

-- ---------------------------------------------------------------------
-- T7. Record the time of the last change of a registration
-- Event : BEFORE UPDATE ON registration
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_registration_touch()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    NEW.updated_at := LOCALTIMESTAMP;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_registration_touch ON registration;
CREATE TRIGGER trg_registration_touch
BEFORE UPDATE ON registration
FOR EACH ROW EXECUTE FUNCTION trgfn_registration_touch();

-- ---------------------------------------------------------------------
-- T8. Only participants who attended may leave feedback
-- Event : BEFORE INSERT ON feedback
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trgfn_feedback_validate()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_status VARCHAR;
BEGIN
    SELECT status INTO v_status FROM registration WHERE registration_id = NEW.registration_id;
    IF v_status IS DISTINCT FROM 'ATTENDED' THEN
        RAISE EXCEPTION 'Trigger: feedback is only allowed after attending (registration status: %)',
                        COALESCE(v_status, 'not found');
    END IF;
    NEW.comment := NULLIF(TRIM(NEW.comment), '');
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_feedback_validate ON feedback;
CREATE TRIGGER trg_feedback_validate
BEFORE INSERT ON feedback
FOR EACH ROW EXECUTE FUNCTION trgfn_feedback_validate();

-- List the triggers that were created
SELECT event_object_table AS table_name, trigger_name, action_timing, event_manipulation
FROM   information_schema.triggers
WHERE  trigger_schema = 'public'
ORDER  BY event_object_table, trigger_name, event_manipulation;

-- =====================================================================
-- TESTS
-- =====================================================================

-- T1 + T2: sell one Winter Acoustic Sessions VIP ticket without price
--          and code -> trigger fills them and increases sold_count
SELECT ticket_type_id, type_name, sold_count FROM ticket_type WHERE event_id = 28 AND type_name = 'VIP';
INSERT INTO ticket (registration_id, ticket_type_id, ticket_code, purchase_price)
VALUES ((SELECT MIN(registration_id) FROM registration WHERE event_id = 28 AND status = 'CONFIRMED'),
        (SELECT ticket_type_id FROM ticket_type WHERE event_id = 28 AND type_name = 'VIP'), NULL, NULL)
RETURNING ticket_id, ticket_code, purchase_price, status;
SELECT ticket_type_id, type_name, sold_count FROM ticket_type WHERE event_id = 28 AND type_name = 'VIP';
-- the extra ticket is paid -> payment row (audited by T6)
INSERT INTO payment (registration_id, amount, payment_method, payment_status, transaction_ref)
SELECT t.registration_id, t.purchase_price, 'CREDIT_CARD', 'COMPLETED', 'TXN-TRG-' || t.ticket_id
FROM   ticket t WHERE t.ticket_id = (SELECT MAX(ticket_id) FROM ticket)
RETURNING payment_id, registration_id, amount, payment_status;

-- T2: ticket for a COMPLETED event is rejected (EXPECTED ERROR)
INSERT INTO ticket (registration_id, ticket_type_id, ticket_code, purchase_price)
VALUES (1, (SELECT ticket_type_id FROM ticket_type WHERE event_id = 1 LIMIT 1), 'TEST-0001', 100);

-- T1 + T3 + T4 + T6: cancelling one ticket of the SOLD_OUT Kubernetes
-- seminar frees a seat -> event goes back to OPEN (audited).
-- The seat is freed through sp_cancel_registration, so the registration
-- becomes CANCELLED and its payment REFUNDED together with the ticket
-- (no confirmed registration is left without a valid ticket).
SELECT event_id, title, status FROM event WHERE event_id = 17;
DO $$
DECLARE v_reg INT;
BEGIN
    SELECT r.registration_id INTO v_reg
    FROM   registration r JOIN ticket t USING (registration_id)
    WHERE  r.event_id = 17 AND r.status = 'CONFIRMED' AND t.status = 'ACTIVE'
    GROUP  BY r.registration_id
    HAVING COUNT(*) = 1
    ORDER  BY r.registration_id DESC
    LIMIT  1;
    CALL sp_cancel_registration(v_reg, 'Seat released for trigger demo');
END $$;
SELECT r.registration_id, r.status, t.status AS ticket_status, p.amount, p.payment_status
FROM   registration r JOIN ticket t USING (registration_id) JOIN payment p USING (registration_id)
WHERE  r.event_id = 17 AND r.status = 'CANCELLED'
ORDER  BY r.updated_at DESC LIMIT 1;
SELECT event_id, title, status FROM event WHERE event_id = 17;
-- buying the freed seat makes it SOLD_OUT again
DO $$
DECLARE v_tt INT; v_reg INT;
BEGIN
    SELECT ticket_type_id INTO v_tt FROM ticket_type WHERE event_id = 17 AND sold_count < quota LIMIT 1;
    CALL sp_purchase_ticket(5, v_tt, 1, 'CREDIT_CARD', v_reg);
END $$;
SELECT e.event_id, e.title, e.status, SUM(tt.sold_count) AS sold, SUM(tt.quota) AS quota
FROM   event e JOIN ticket_type tt USING (event_id) WHERE e.event_id = 17 GROUP BY e.event_id;

-- T4: invalid transition COMPLETED -> OPEN (EXPECTED ERROR)
UPDATE event SET status = 'OPEN' WHERE event_id = 1;
-- T4: valid transition PLANNED -> OPEN
UPDATE event SET status = 'OPEN' WHERE event_id = 10 RETURNING event_id, title, status;

-- T5: double booking of the Bosphorus Convention Center during
--     Cloud Native Turkiye 2027 (EXPECTED ERROR)
INSERT INTO event (organizer_id, venue_id, title, event_type, start_datetime, end_datetime, max_capacity, status)
VALUES (2, 1, 'Overlapping Event', 'CONCERT', '2027-02-18 20:00', '2027-02-18 23:00', 1000, 'PLANNED');
-- T5: capacity larger than the venue (EXPECTED ERROR)
UPDATE event SET max_capacity = 5000 WHERE event_id = 11;

-- T6: audit log content (payments from file 11 are not audited because
--     the trigger did not exist yet; payments from now on are)
UPDATE payment SET payment_status = 'COMPLETED'
WHERE  payment_id = (SELECT MIN(payment_id) FROM payment WHERE payment_status = 'PENDING');
SELECT log_id, table_name, operation, record_id,
       old_data ->> 'status'          AS old_event_status,
       new_data ->> 'status'          AS new_event_status,
       old_data ->> 'payment_status'  AS old_pay_status,
       new_data ->> 'payment_status'  AS new_pay_status,
       changed_by, changed_at
FROM   audit_log ORDER BY log_id;

-- T7: updated_at is refreshed automatically
SELECT registration_id, status, updated_at FROM registration
WHERE  registration_id = (SELECT MIN(registration_id) FROM registration WHERE status = 'PENDING');
UPDATE registration SET status = 'CONFIRMED'
WHERE  registration_id = (SELECT MIN(registration_id) FROM registration WHERE status = 'PENDING')
RETURNING registration_id, status, updated_at;

-- T8: feedback from a participant who did not attend (EXPECTED ERROR) ...
INSERT INTO feedback (registration_id, rating, comment)
VALUES ((SELECT MIN(registration_id) FROM registration WHERE status = 'NO_SHOW'), 5, 'Great!');
-- ... and valid feedback from the demo-day attendee (checked in in file 11)
INSERT INTO feedback (registration_id, rating, comment)
VALUES ((SELECT r.registration_id FROM registration r JOIN event e USING (event_id)
         WHERE e.title = 'Database Systems Demo Day' AND r.status = 'ATTENDED' LIMIT 1),
        5, '   Very practical demo day!   ')
RETURNING feedback_id, registration_id, rating, comment;
