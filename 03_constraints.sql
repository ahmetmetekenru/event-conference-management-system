-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 03: Constraints added with ALTER TABLE
--   FOREIGN KEY, UNIQUE, CHECK, DEFAULT (+ an ADD COLUMN example)
-- =====================================================================

SET client_encoding = 'UTF8';

-- ============================ CITY ===================================
ALTER TABLE city
    ALTER COLUMN country SET DEFAULT 'Turkiye',
    ADD CONSTRAINT uq_city_name_country UNIQUE (city_name, country);

-- ============================ VENUE ==================================
ALTER TABLE venue
    ADD CONSTRAINT fk_venue_city FOREIGN KEY (city_id)
        REFERENCES city (city_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    ADD CONSTRAINT uq_venue_name_city UNIQUE (venue_name, city_id),
    ADD CONSTRAINT ck_venue_capacity CHECK (capacity > 0),
    ADD CONSTRAINT ck_venue_type CHECK (venue_type IN
        ('CONVENTION_CENTER','HOTEL','ARENA','THEATER','UNIVERSITY','OPEN_AIR'));

-- ============================ ORGANIZER ==============================
ALTER TABLE organizer
    ADD CONSTRAINT uq_organizer_email UNIQUE (email),
    ADD CONSTRAINT uq_organizer_name  UNIQUE (organizer_name),
    ADD CONSTRAINT ck_organizer_email CHECK (email LIKE '%_@_%._%');

-- ============================ STAFF ==================================
ALTER TABLE staff
    ADD CONSTRAINT fk_staff_organizer FOREIGN KEY (organizer_id)
        REFERENCES organizer (organizer_id) ON DELETE CASCADE,
    ADD CONSTRAINT fk_staff_manager FOREIGN KEY (manager_id)       -- recursive (unary) relationship
        REFERENCES staff (staff_id) ON DELETE SET NULL,
    ADD CONSTRAINT uq_staff_email UNIQUE (email),
    ADD CONSTRAINT ck_staff_not_own_manager CHECK (manager_id IS NULL OR manager_id <> staff_id),
    ALTER COLUMN hire_date SET DEFAULT CURRENT_DATE;

-- ============================ EVENT ==================================
ALTER TABLE event
    ADD CONSTRAINT fk_event_organizer FOREIGN KEY (organizer_id)
        REFERENCES organizer (organizer_id) ON DELETE RESTRICT,
    ADD CONSTRAINT fk_event_venue FOREIGN KEY (venue_id)
        REFERENCES venue (venue_id) ON DELETE RESTRICT,
    ADD CONSTRAINT fk_event_coordinator FOREIGN KEY (coordinator_id)
        REFERENCES staff (staff_id) ON DELETE SET NULL,
    ADD CONSTRAINT ck_event_type CHECK (event_type IN ('CONFERENCE','SEMINAR','CONCERT')),
    ADD CONSTRAINT ck_event_dates CHECK (end_datetime > start_datetime),
    ADD CONSTRAINT ck_event_capacity CHECK (max_capacity > 0),
    ADD CONSTRAINT ck_event_status CHECK (status IN
        ('PLANNED','OPEN','SOLD_OUT','COMPLETED','CANCELLED')),
    ALTER COLUMN status     SET DEFAULT 'PLANNED',
    ALTER COLUMN created_at SET DEFAULT CURRENT_TIMESTAMP,
    -- (event_id, event_type) is a candidate key: lets subtype tables
    -- reference the discriminator and enforce a DISJOINT specialization
    ADD CONSTRAINT uq_event_id_type UNIQUE (event_id, event_type);

-- ===================== SUBTYPES (EER specialization) =================
-- Each subtype row stores its fixed type; the composite FK guarantees
-- a CONCERT event can never also appear in CONFERENCE (disjointness).
ALTER TABLE conference
    ADD COLUMN event_type VARCHAR(12) NOT NULL DEFAULT 'CONFERENCE'
        CHECK (event_type = 'CONFERENCE'),
    ADD CONSTRAINT fk_conference_event FOREIGN KEY (event_id, event_type)
        REFERENCES event (event_id, event_type) ON DELETE CASCADE,
    ADD CONSTRAINT ck_conf_papers CHECK (accepted_papers IS NULL OR accepted_papers >= 0);

ALTER TABLE seminar
    ADD COLUMN event_type VARCHAR(12) NOT NULL DEFAULT 'SEMINAR'
        CHECK (event_type = 'SEMINAR'),
    ADD CONSTRAINT fk_seminar_event FOREIGN KEY (event_id, event_type)
        REFERENCES event (event_id, event_type) ON DELETE CASCADE,
    ADD CONSTRAINT ck_seminar_level CHECK (skill_level IN ('BEGINNER','INTERMEDIATE','ADVANCED')),
    ADD CONSTRAINT ck_seminar_duration CHECK (duration_hours > 0),
    ALTER COLUMN certificate_provided SET DEFAULT TRUE;

ALTER TABLE concert
    ADD COLUMN event_type VARCHAR(12) NOT NULL DEFAULT 'CONCERT'
        CHECK (event_type = 'CONCERT'),
    ADD CONSTRAINT fk_concert_event FOREIGN KEY (event_id, event_type)
        REFERENCES event (event_id, event_type) ON DELETE CASCADE,
    ADD CONSTRAINT ck_concert_age CHECK (min_age BETWEEN 0 AND 21),
    ALTER COLUMN min_age    SET DEFAULT 0,
    ALTER COLUMN is_outdoor SET DEFAULT FALSE;

-- ============================ EVENT_SESSION (weak) ===================
ALTER TABLE event_session
    ADD CONSTRAINT fk_session_event FOREIGN KEY (event_id)
        REFERENCES event (event_id) ON DELETE CASCADE,     -- identifying relationship
    ADD CONSTRAINT ck_session_times CHECK (end_time > start_time),
    ADD CONSTRAINT ck_session_no CHECK (session_no > 0);

-- ============================ SPEAKER ================================
ALTER TABLE speaker
    ADD CONSTRAINT uq_speaker_email UNIQUE (email),
    ADD CONSTRAINT ck_speaker_fee CHECK (speaker_fee >= 0),
    ALTER COLUMN speaker_fee SET DEFAULT 0;

ALTER TABLE session_speaker
    ADD CONSTRAINT fk_ss_session FOREIGN KEY (event_id, session_no)
        REFERENCES event_session (event_id, session_no) ON DELETE CASCADE,
    ADD CONSTRAINT fk_ss_speaker FOREIGN KEY (speaker_id)
        REFERENCES speaker (speaker_id) ON DELETE RESTRICT,
    ADD CONSTRAINT ck_ss_role CHECK (speaker_role IN ('KEYNOTE','PRESENTER','PANELIST','MODERATOR','INSTRUCTOR')),
    ALTER COLUMN speaker_role SET DEFAULT 'PRESENTER';

-- ============================ SPONSOR ================================
ALTER TABLE sponsor
    ADD CONSTRAINT uq_sponsor_company UNIQUE (company_name),
    ADD CONSTRAINT ck_sponsor_email CHECK (contact_email LIKE '%_@_%._%');

ALTER TABLE event_sponsor
    ADD CONSTRAINT fk_es_event FOREIGN KEY (event_id)
        REFERENCES event (event_id) ON DELETE CASCADE,
    ADD CONSTRAINT fk_es_sponsor FOREIGN KEY (sponsor_id)
        REFERENCES sponsor (sponsor_id) ON DELETE RESTRICT,
    ADD CONSTRAINT ck_es_level CHECK (sponsorship_level IN ('PLATINUM','GOLD','SILVER','BRONZE')),
    ADD CONSTRAINT ck_es_amount CHECK (amount > 0),
    ALTER COLUMN signed_date SET DEFAULT CURRENT_DATE;

-- ============================ PARTICIPANT ============================
ALTER TABLE participant
    ADD CONSTRAINT uq_participant_email UNIQUE (email),
    ADD CONSTRAINT fk_participant_city FOREIGN KEY (city_id)
        REFERENCES city (city_id) ON DELETE SET NULL,
    ADD CONSTRAINT ck_participant_email CHECK (email ~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'),
    ADD CONSTRAINT ck_participant_birth CHECK (birth_date IS NULL OR birth_date > DATE '1900-01-01'),
    ALTER COLUMN created_at SET DEFAULT CURRENT_TIMESTAMP;

-- ============================ TICKET_TYPE ============================
ALTER TABLE ticket_type
    ADD CONSTRAINT fk_tt_event FOREIGN KEY (event_id)
        REFERENCES event (event_id) ON DELETE CASCADE,
    ADD CONSTRAINT uq_tt_event_name UNIQUE (event_id, type_name),
    ADD CONSTRAINT ck_tt_price CHECK (price >= 0),
    ADD CONSTRAINT ck_tt_quota CHECK (quota > 0),
    ADD CONSTRAINT ck_tt_sold CHECK (sold_count BETWEEN 0 AND quota),
    ALTER COLUMN sold_count SET DEFAULT 0;

-- ============================ REGISTRATION ===========================
ALTER TABLE registration
    ADD CONSTRAINT fk_reg_participant FOREIGN KEY (participant_id)
        REFERENCES participant (participant_id) ON DELETE RESTRICT,
    ADD CONSTRAINT fk_reg_event FOREIGN KEY (event_id)
        REFERENCES event (event_id) ON DELETE RESTRICT,
    ADD CONSTRAINT uq_reg_participant_event UNIQUE (participant_id, event_id),
    ADD CONSTRAINT ck_reg_status CHECK (status IN
        ('PENDING','CONFIRMED','CANCELLED','ATTENDED','NO_SHOW')),
    ALTER COLUMN status            SET DEFAULT 'PENDING',
    ALTER COLUMN registration_date SET DEFAULT CURRENT_TIMESTAMP,
    ALTER COLUMN updated_at        SET DEFAULT CURRENT_TIMESTAMP;

-- ============================ TICKET =================================
ALTER TABLE ticket
    ADD CONSTRAINT fk_ticket_registration FOREIGN KEY (registration_id)
        REFERENCES registration (registration_id) ON DELETE CASCADE,
    ADD CONSTRAINT fk_ticket_type FOREIGN KEY (ticket_type_id)
        REFERENCES ticket_type (ticket_type_id) ON DELETE RESTRICT,
    ADD CONSTRAINT uq_ticket_code UNIQUE (ticket_code),
    ADD CONSTRAINT ck_ticket_price CHECK (purchase_price >= 0),
    ADD CONSTRAINT ck_ticket_status CHECK (status IN ('ACTIVE','USED','CANCELLED')),
    ALTER COLUMN status    SET DEFAULT 'ACTIVE',
    ALTER COLUMN issued_at SET DEFAULT CURRENT_TIMESTAMP;

-- ============================ PAYMENT ================================
ALTER TABLE payment
    ADD CONSTRAINT fk_payment_registration FOREIGN KEY (registration_id)
        REFERENCES registration (registration_id) ON DELETE RESTRICT,
    ADD CONSTRAINT uq_payment_txref UNIQUE (transaction_ref),
    ADD CONSTRAINT ck_payment_amount CHECK (amount > 0),
    ADD CONSTRAINT ck_payment_method CHECK (payment_method IN
        ('CREDIT_CARD','DEBIT_CARD','BANK_TRANSFER','MOBILE_WALLET','CASH')),
    ADD CONSTRAINT ck_payment_status CHECK (payment_status IN
        ('PENDING','COMPLETED','FAILED','REFUNDED')),
    ALTER COLUMN payment_status SET DEFAULT 'PENDING',
    ALTER COLUMN payment_date   SET DEFAULT CURRENT_TIMESTAMP;

-- ============================ FEEDBACK (1:1) =========================
ALTER TABLE feedback
    ADD CONSTRAINT fk_feedback_registration FOREIGN KEY (registration_id)
        REFERENCES registration (registration_id) ON DELETE CASCADE,
    ADD CONSTRAINT uq_feedback_registration UNIQUE (registration_id),   -- enforces 1:1
    ADD CONSTRAINT ck_feedback_rating CHECK (rating BETWEEN 1 AND 5),
    ALTER COLUMN submitted_at SET DEFAULT CURRENT_TIMESTAMP;

-- ============================ AUDIT_LOG ==============================
ALTER TABLE audit_log
    ADD CONSTRAINT ck_audit_op CHECK (operation IN ('INSERT','UPDATE','DELETE')),
    ALTER COLUMN changed_by SET DEFAULT CURRENT_USER,
    ALTER COLUMN changed_at SET DEFAULT CURRENT_TIMESTAMP;

-- ---------------------------------------------------------------------
-- ALTER TABLE examples: add / rename / drop a column
-- ---------------------------------------------------------------------
ALTER TABLE venue ADD COLUMN has_parking BOOLEAN NOT NULL DEFAULT TRUE;
ALTER TABLE venue ADD COLUMN temp_note VARCHAR(50);
ALTER TABLE venue RENAME COLUMN temp_note TO internal_note;
ALTER TABLE venue DROP COLUMN internal_note;

-- Table documentation
COMMENT ON TABLE event         IS 'Supertype of conference, seminar and concert (disjoint, total)';
COMMENT ON TABLE event_session IS 'Weak entity identified by (event_id, session_no)';
COMMENT ON TABLE registration  IS 'Associative entity: participant registers for an event';
COMMENT ON TABLE feedback      IS 'One optional feedback per registration (1:1)';

-- Verify: list all constraints of the schema
SELECT conrelid::regclass AS table_name, conname, contype
FROM   pg_constraint
WHERE  connamespace = 'public'::regnamespace
ORDER  BY conrelid::regclass::text, contype, conname;
