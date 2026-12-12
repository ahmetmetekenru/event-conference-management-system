-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 16: Database security - roles, users, GRANT / REVOKE, tests
-- Run as superuser (postgres) connected to event_mgmt.
--
--  Group role (NOLOGIN)   Responsibility                         Login user
--  role_event_admin       full control of the database           u_admin
--  role_event_manager     plans events, sessions, sponsors       u_manager
--  role_ticket_agent      sells / cancels tickets, check-in      u_agent
--  role_analyst           read-only reporting, no personal data  u_analyst
--
-- The passwords below are DEMO values for the course project only.
-- =====================================================================

SET client_encoding = 'UTF8';

-- ---------------------------------------------------------------------
-- 0. Clean re-run: drop existing users / roles (roles are cluster-wide)
-- ---------------------------------------------------------------------
DO $$
DECLARE r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['u_admin','u_manager','u_agent','u_analyst',
                             'role_event_admin','role_event_manager','role_ticket_agent','role_analyst']
    LOOP
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('DROP OWNED BY %I', r);
            EXECUTE format('DROP ROLE %I', r);
        END IF;
    END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- 1. Remove default privileges of PUBLIC (every user) - least privilege
-- ---------------------------------------------------------------------
REVOKE ALL     ON DATABASE event_mgmt FROM PUBLIC;
REVOKE CREATE  ON SCHEMA public       FROM PUBLIC;
REVOKE ALL     ON ALL TABLES    IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL PROCEDURES IN SCHEMA public FROM PUBLIC;
DROP SCHEMA IF EXISTS normalization_demo CASCADE;   -- demo schema from file 08 not needed in production

-- Trigger functions that must write to protected tables run with the
-- rights of their owner (SECURITY DEFINER): a ticket agent can sell a
-- ticket (the trigger then updates sold_count / audit_log), but cannot
-- modify sold_count or audit_log directly.
ALTER FUNCTION trgfn_ticket_sold_count()   SECURITY DEFINER SET search_path = public;
ALTER FUNCTION trgfn_event_auto_sold_out() SECURITY DEFINER SET search_path = public;
ALTER FUNCTION trgfn_audit()               SECURITY DEFINER SET search_path = public;

-- The business procedures are the controlled "API" of the database:
-- they validate everything and lock rows (SELECT ... FOR UPDATE), so they
-- also run as their owner. Users only receive EXECUTE on them and never
-- need UPDATE rights on sensitive columns such as ticket_type.sold_count.
ALTER PROCEDURE sp_register_participant SECURITY DEFINER SET search_path = public;
ALTER PROCEDURE sp_purchase_ticket      SECURITY DEFINER SET search_path = public;
ALTER PROCEDURE sp_cancel_registration  SECURITY DEFINER SET search_path = public;
ALTER PROCEDURE sp_check_in             SECURITY DEFINER SET search_path = public;
ALTER PROCEDURE sp_create_event         SECURITY DEFINER SET search_path = public;
ALTER PROCEDURE sp_add_sponsor_to_event SECURITY DEFINER SET search_path = public;

-- ---------------------------------------------------------------------
-- 2. Group roles
-- ---------------------------------------------------------------------
CREATE ROLE role_event_admin   NOLOGIN;
CREATE ROLE role_event_manager NOLOGIN;
CREATE ROLE role_ticket_agent  NOLOGIN;
CREATE ROLE role_analyst       NOLOGIN;

GRANT CONNECT ON DATABASE event_mgmt
      TO role_event_admin, role_event_manager, role_ticket_agent, role_analyst;
GRANT USAGE ON SCHEMA public
      TO role_event_admin, role_event_manager, role_ticket_agent, role_analyst;

-- 2a. ADMIN: everything (but is not a superuser)
GRANT CREATE ON SCHEMA public TO role_event_admin;
GRANT ALL PRIVILEGES ON ALL TABLES    IN SCHEMA public TO role_event_admin;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO role_event_admin;
GRANT EXECUTE ON ALL FUNCTIONS  IN SCHEMA public TO role_event_admin;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA public TO role_event_admin;

-- 2b. EVENT MANAGER: reads the catalogue, maintains events and their
--     programme, but has no access to payments or personal data.
GRANT SELECT ON city, venue, organizer, staff, event, conference, seminar, concert,
                event_session, speaker, session_speaker, sponsor, event_sponsor,
                ticket_type, registration
      TO role_event_manager;
GRANT INSERT, UPDATE ON event, conference, seminar, concert, event_session,
                        speaker, session_speaker, sponsor, event_sponsor, ticket_type, venue
      TO role_event_manager;
GRANT DELETE ON event_session, session_speaker TO role_event_manager;
GRANT USAGE ON SEQUENCE event_event_id_seq, speaker_speaker_id_seq, sponsor_sponsor_id_seq,
                        ticket_type_ticket_type_id_seq, venue_venue_id_seq
      TO role_event_manager;
GRANT SELECT ON vw_event_overview, vw_session_schedule, vw_ticket_availability,
                vw_sponsor_portfolio, vw_event_financials, vw_event_feedback_summary
      TO role_event_manager;
GRANT EXECUTE ON PROCEDURE sp_create_event, sp_add_sponsor_to_event TO role_event_manager;
GRANT EXECUTE ON FUNCTION fn_available_seats, fn_event_revenue, fn_event_avg_rating,
                          fn_events_by_city TO role_event_manager;

-- 2c. TICKET AGENT: customer-facing operations. Can create and change
--     participants, registrations, tickets and payments, but cannot
--     DELETE financial records or change events / prices.
GRANT SELECT ON city, venue, event, conference, seminar, concert, event_session,
                ticket_type, participant, registration, ticket, payment
      TO role_ticket_agent;
GRANT INSERT, UPDATE ON participant, registration, ticket, payment TO role_ticket_agent;
GRANT USAGE ON SEQUENCE participant_participant_id_seq, registration_registration_id_seq,
                        ticket_ticket_id_seq, payment_payment_id_seq
      TO role_ticket_agent;
GRANT SELECT ON vw_ticket_availability, vw_participant_summary TO role_ticket_agent;
GRANT EXECUTE ON PROCEDURE sp_register_participant, sp_purchase_ticket,
                           sp_cancel_registration, sp_check_in TO role_ticket_agent;
GRANT EXECUTE ON FUNCTION fn_discounted_price, fn_available_seats,
                          fn_participant_total_spent, fn_events_by_city TO role_ticket_agent;

-- 2d. ANALYST: read-only, aggregated data only. Views run with the
--     owner's rights, so the analyst needs no access to base tables.
--     Column-level privilege: participant without name / e-mail / phone.
GRANT SELECT ON vw_event_overview, vw_event_financials, vw_session_schedule,
                vw_ticket_availability, vw_sponsor_portfolio, vw_event_feedback_summary
      TO role_analyst;
GRANT SELECT (participant_id, city_id, created_at) ON participant TO role_analyst;
GRANT SELECT ON event, city, venue TO role_analyst;
GRANT EXECUTE ON FUNCTION fn_event_revenue, fn_event_avg_rating, fn_available_seats TO role_analyst;

-- Objects created later by the admin automatically get the same rights
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO role_event_admin;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO role_analyst;

-- ---------------------------------------------------------------------
-- 3. Login users and role assignment
-- ---------------------------------------------------------------------
CREATE USER u_admin   WITH PASSWORD 'Admin#2026!'   CONNECTION LIMIT 3;
CREATE USER u_manager WITH PASSWORD 'Manager#2026!' CONNECTION LIMIT 5;
CREATE USER u_agent   WITH PASSWORD 'Agent#2026!'   CONNECTION LIMIT 10;
CREATE USER u_analyst WITH PASSWORD 'Analyst#2026!' CONNECTION LIMIT 5
                      VALID UNTIL '2027-12-31';

GRANT role_event_admin   TO u_admin;
GRANT role_event_manager TO u_manager;
GRANT role_ticket_agent  TO u_agent;
GRANT role_analyst       TO u_analyst;

-- Role membership overview
SELECT m.rolname AS login_user, r.rolname AS member_of, m.rolconnlimit AS conn_limit, m.rolvaliduntil
FROM   pg_auth_members am
JOIN   pg_roles r ON r.oid = am.roleid
JOIN   pg_roles m ON m.oid = am.member
WHERE  m.rolname LIKE 'u\_%'
ORDER  BY m.rolname;

-- Privilege matrix (Y = allowed)
SELECT t.table_name,
       CASE WHEN has_table_privilege('u_manager', t.table_name, 'SELECT') THEN 'Y' ELSE '-' END AS mgr_select,
       CASE WHEN has_table_privilege('u_manager', t.table_name, 'UPDATE') THEN 'Y' ELSE '-' END AS mgr_update,
       CASE WHEN has_table_privilege('u_agent',   t.table_name, 'SELECT') THEN 'Y' ELSE '-' END AS agent_select,
       CASE WHEN has_table_privilege('u_agent',   t.table_name, 'INSERT') THEN 'Y' ELSE '-' END AS agent_insert,
       CASE WHEN has_table_privilege('u_agent',   t.table_name, 'DELETE') THEN 'Y' ELSE '-' END AS agent_delete,
       CASE WHEN has_table_privilege('u_analyst', t.table_name, 'SELECT') THEN 'Y' ELSE '-' END AS analyst_select
FROM   information_schema.tables t
WHERE  t.table_schema = 'public'
ORDER  BY t.table_type, t.table_name;

-- =====================================================================
-- 4. TESTS - authorized and unauthorized access (SET ROLE = act as user)
-- =====================================================================

-- ---------- ANALYST ---------------------------------------------------
SET ROLE u_analyst;
SELECT current_user;
-- allowed: aggregated report
SELECT title, status, tickets_sold, occupancy_pct FROM vw_event_overview ORDER BY event_id LIMIT 5;
-- allowed: non-personal columns of participant
SELECT city_id, COUNT(*) AS participants FROM participant GROUP BY city_id ORDER BY city_id;
-- DENIED: personal data (EXPECTED ERROR: permission denied for table participant)
SELECT first_name, last_name, email FROM participant LIMIT 3;
-- DENIED: payment table (EXPECTED ERROR)
SELECT * FROM payment LIMIT 3;
-- DENIED: any modification (EXPECTED ERROR)
UPDATE event SET title = 'hacked' WHERE event_id = 1;
RESET ROLE;

-- ---------- TICKET AGENT ----------------------------------------------
SET ROLE u_agent;
SELECT current_user;
-- allowed: register a new customer and sell a ticket via the procedures
DO $$
DECLARE v_pid INT; v_tt INT; v_reg INT;
BEGIN
    SELECT participant_id INTO v_pid FROM participant WHERE email = 'can.ozer@example.com';
    IF v_pid IS NULL THEN      -- (skip on a re-run of this file)
        CALL sp_register_participant('Can', 'Ozer', 'can.ozer@example.com', '+90 536 777 88 99',
                                     '1998-02-02', 'Ankara', v_pid);
    END IF;
    SELECT ticket_type_id INTO v_tt FROM ticket_type WHERE event_id = 28 AND type_name = 'General Admission';
    CALL sp_purchase_ticket(v_pid, v_tt, 1, 'DEBIT_CARD', v_reg);
END $$;
SELECT full_name, registrations, total_spent FROM vw_participant_summary WHERE email = 'can.ozer@example.com';
-- DENIED: deleting financial records (EXPECTED ERROR)
DELETE FROM payment WHERE payment_id = 1;
-- DENIED: changing prices (EXPECTED ERROR)
UPDATE ticket_type SET price = 1 WHERE ticket_type_id = 1;
-- DENIED: reading / tampering with the audit trail (EXPECTED ERROR)
SELECT * FROM audit_log LIMIT 1;
-- DENIED: sponsorship contracts are confidential (EXPECTED ERROR)
SELECT * FROM event_sponsor LIMIT 1;
RESET ROLE;

-- ---------- EVENT MANAGER ---------------------------------------------
SET ROLE u_manager;
SELECT current_user;
-- allowed: update the programme of an upcoming event
UPDATE event_session SET room = 'Main Hall B' WHERE event_id = 8 AND session_no = 2
RETURNING event_id, session_no, session_title, room;
-- allowed: financial summary through the view
SELECT title, ticket_income, sponsorship_income FROM vw_event_financials WHERE event_id = 8;
-- DENIED: individual payments (EXPECTED ERROR)
SELECT amount, payment_method FROM payment LIMIT 3;
-- DENIED: personal data of participants (EXPECTED ERROR)
SELECT email FROM participant LIMIT 3;
-- DENIED: deleting an event (EXPECTED ERROR)
DELETE FROM event WHERE event_id = 29;
RESET ROLE;

-- ---------- ADMIN -----------------------------------------------------
SET ROLE u_admin;
SELECT current_user, COUNT(*) AS audit_rows FROM audit_log;
RESET ROLE;

-- ---------------------------------------------------------------------
-- 5. REVOKE demonstration
-- The company decides that event managers may no longer change venues.
-- ---------------------------------------------------------------------
SET ROLE u_manager;
UPDATE venue SET contact_phone = '+90 312 555 0144' WHERE venue_id = 4 RETURNING venue_id, contact_phone;
RESET ROLE;

REVOKE INSERT, UPDATE ON venue FROM role_event_manager;

SET ROLE u_manager;
-- EXPECTED ERROR: permission denied for table venue
UPDATE venue SET contact_phone = '+90 312 555 0145' WHERE venue_id = 4;
RESET ROLE;

-- The analyst's access can also be withdrawn temporarily (e.g. audit period)
REVOKE role_analyst FROM u_analyst;
SET ROLE u_analyst;
-- EXPECTED ERROR: permission denied for view vw_event_overview
SELECT COUNT(*) FROM vw_event_overview;
RESET ROLE;
GRANT role_analyst TO u_analyst;    -- restored

SELECT current_user AS back_to;
