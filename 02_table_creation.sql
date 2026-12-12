-- =====================================================================
-- CMPE3111 - Group 10 - Event and Conference Management System
-- File 02: Table creation (columns, data types, primary keys, NOT NULL)
-- Foreign keys, UNIQUE, CHECK and DEFAULT constraints are added with
-- ALTER TABLE in 03_constraints.sql.
-- Run while connected to event_mgmt:  psql -U postgres -d event_mgmt -f 02_table_creation.sql
-- =====================================================================

SET client_encoding = 'UTF8';

-- Drop in reverse dependency order so the script can be re-run
DROP TABLE IF EXISTS audit_log, feedback, payment, ticket, registration,
    ticket_type, participant, event_sponsor, sponsor, session_speaker,
    speaker, event_session, concert, seminar, conference, event, staff,
    organizer, venue, city CASCADE;

-- ---------------------------------------------------------------------
-- 1. CITY : location lookup (removes the city -> region/country
--           transitive dependency from VENUE)
-- ---------------------------------------------------------------------
CREATE TABLE city (
    city_id     SERIAL       PRIMARY KEY,
    city_name   VARCHAR(60)  NOT NULL,
    region      VARCHAR(60)  NOT NULL,
    country     VARCHAR(60)  NOT NULL
);

-- ---------------------------------------------------------------------
-- 2. VENUE : physical place where events are held
-- ---------------------------------------------------------------------
CREATE TABLE venue (
    venue_id       SERIAL        PRIMARY KEY,
    venue_name     VARCHAR(120)  NOT NULL,
    address        VARCHAR(200)  NOT NULL,
    city_id        INT           NOT NULL,
    capacity       INT           NOT NULL,
    venue_type     VARCHAR(30)   NOT NULL,
    contact_phone  VARCHAR(20)
);

-- ---------------------------------------------------------------------
-- 3. ORGANIZER : company / institution that organizes events
-- ---------------------------------------------------------------------
CREATE TABLE organizer (
    organizer_id    SERIAL        PRIMARY KEY,
    organizer_name  VARCHAR(120)  NOT NULL,
    email           VARCHAR(120)  NOT NULL,
    phone           VARCHAR(20),
    website         VARCHAR(150)
);

-- ---------------------------------------------------------------------
-- 4. STAFF : organizer employees (recursive manager relationship)
-- ---------------------------------------------------------------------
CREATE TABLE staff (
    staff_id      SERIAL        PRIMARY KEY,
    organizer_id  INT           NOT NULL,
    first_name    VARCHAR(50)   NOT NULL,
    last_name     VARCHAR(50)   NOT NULL,
    email         VARCHAR(120)  NOT NULL,
    job_title     VARCHAR(60)   NOT NULL,
    manager_id    INT,                       -- self reference (staff.staff_id)
    hire_date     DATE          NOT NULL
);

-- ---------------------------------------------------------------------
-- 5. EVENT : supertype of CONFERENCE / SEMINAR / CONCERT (EER)
--    Disjoint, total specialization; discriminator = event_type
-- ---------------------------------------------------------------------
CREATE TABLE event (
    event_id        SERIAL        PRIMARY KEY,
    organizer_id    INT           NOT NULL,
    venue_id        INT           NOT NULL,
    coordinator_id  INT,                     -- staff member responsible
    title           VARCHAR(150)  NOT NULL,
    event_type      VARCHAR(12)   NOT NULL,
    description     TEXT,
    start_datetime  TIMESTAMP     NOT NULL,
    end_datetime    TIMESTAMP     NOT NULL,
    max_capacity    INT           NOT NULL,
    status          VARCHAR(12)   NOT NULL,
    created_at      TIMESTAMP     NOT NULL
);

-- 6-8. Subtypes: 1:1 with EVENT, PK is also FK to event(event_id)
CREATE TABLE conference (
    event_id            INT           PRIMARY KEY,
    topic_area          VARCHAR(80)   NOT NULL,
    paper_deadline      DATE,
    has_proceedings     BOOLEAN       NOT NULL,
    accepted_papers     INT
);

CREATE TABLE seminar (
    event_id              INT          PRIMARY KEY,
    skill_level           VARCHAR(15)  NOT NULL,
    certificate_provided  BOOLEAN      NOT NULL,
    duration_hours        NUMERIC(4,1) NOT NULL
);

CREATE TABLE concert (
    event_id          INT           PRIMARY KEY,
    performer_name    VARCHAR(120)  NOT NULL,
    genre             VARCHAR(40)   NOT NULL,
    min_age           INT           NOT NULL,
    is_outdoor        BOOLEAN       NOT NULL
);

-- ---------------------------------------------------------------------
-- 9. EVENT_SESSION : WEAK ENTITY identified by (event_id, session_no)
-- ---------------------------------------------------------------------
CREATE TABLE event_session (
    event_id       INT           NOT NULL,
    session_no     SMALLINT      NOT NULL,
    session_title  VARCHAR(150)  NOT NULL,
    room           VARCHAR(40),
    start_time     TIMESTAMP     NOT NULL,
    end_time       TIMESTAMP     NOT NULL,
    PRIMARY KEY (event_id, session_no)       -- composite key
);

-- ---------------------------------------------------------------------
-- 10. SPEAKER
-- ---------------------------------------------------------------------
CREATE TABLE speaker (
    speaker_id    SERIAL        PRIMARY KEY,
    first_name    VARCHAR(50)   NOT NULL,
    last_name     VARCHAR(50)   NOT NULL,
    email         VARCHAR(120)  NOT NULL,
    affiliation   VARCHAR(120),
    expertise     VARCHAR(80),
    speaker_fee   NUMERIC(10,2) NOT NULL
);

-- 11. SESSION_SPEAKER : associative entity (M:N session <-> speaker)
CREATE TABLE session_speaker (
    event_id      INT          NOT NULL,
    session_no    SMALLINT     NOT NULL,
    speaker_id    INT          NOT NULL,
    speaker_role  VARCHAR(20)  NOT NULL,
    PRIMARY KEY (event_id, session_no, speaker_id)
);

-- ---------------------------------------------------------------------
-- 12. SPONSOR
-- ---------------------------------------------------------------------
CREATE TABLE sponsor (
    sponsor_id     SERIAL        PRIMARY KEY,
    company_name   VARCHAR(120)  NOT NULL,
    industry       VARCHAR(60)   NOT NULL,
    contact_name   VARCHAR(100),
    contact_email  VARCHAR(120)  NOT NULL
);

-- 13. EVENT_SPONSOR : associative entity (M:N event <-> sponsor)
CREATE TABLE event_sponsor (
    event_id           INT            NOT NULL,
    sponsor_id         INT            NOT NULL,
    sponsorship_level  VARCHAR(10)    NOT NULL,
    amount             NUMERIC(12,2)  NOT NULL,
    signed_date        DATE           NOT NULL,
    PRIMARY KEY (event_id, sponsor_id)
);

-- ---------------------------------------------------------------------
-- 14. PARTICIPANT
-- ---------------------------------------------------------------------
CREATE TABLE participant (
    participant_id  SERIAL        PRIMARY KEY,
    first_name      VARCHAR(50)   NOT NULL,
    last_name       VARCHAR(50)   NOT NULL,
    email           VARCHAR(120)  NOT NULL,
    phone           VARCHAR(20),
    birth_date      DATE,
    city_id         INT,
    created_at      TIMESTAMP     NOT NULL
);

-- ---------------------------------------------------------------------
-- 15. TICKET_TYPE : price categories per event (VIP, Standard ...)
-- ---------------------------------------------------------------------
CREATE TABLE ticket_type (
    ticket_type_id  SERIAL        PRIMARY KEY,
    event_id        INT           NOT NULL,
    type_name       VARCHAR(30)   NOT NULL,
    price           NUMERIC(10,2) NOT NULL,
    quota           INT           NOT NULL,
    sold_count      INT           NOT NULL
);

-- ---------------------------------------------------------------------
-- 16. REGISTRATION : participant registers for an event
--     (resolves M:N participant <-> event)
-- ---------------------------------------------------------------------
CREATE TABLE registration (
    registration_id    SERIAL       PRIMARY KEY,
    participant_id     INT          NOT NULL,
    event_id           INT          NOT NULL,
    registration_date  TIMESTAMP    NOT NULL,
    status             VARCHAR(12)  NOT NULL,
    updated_at         TIMESTAMP    NOT NULL
);

-- ---------------------------------------------------------------------
-- 17. TICKET : individual ticket issued for a registration
-- ---------------------------------------------------------------------
CREATE TABLE ticket (
    ticket_id        SERIAL        PRIMARY KEY,
    registration_id  INT           NOT NULL,
    ticket_type_id   INT           NOT NULL,
    ticket_code      VARCHAR(20)   NOT NULL,
    seat_label       VARCHAR(10),
    purchase_price   NUMERIC(10,2) NOT NULL,
    status           VARCHAR(10)   NOT NULL,
    issued_at        TIMESTAMP     NOT NULL
);

-- ---------------------------------------------------------------------
-- 18. PAYMENT
-- ---------------------------------------------------------------------
CREATE TABLE payment (
    payment_id       SERIAL        PRIMARY KEY,
    registration_id  INT           NOT NULL,
    amount           NUMERIC(10,2) NOT NULL,
    payment_method   VARCHAR(15)   NOT NULL,
    payment_status   VARCHAR(10)   NOT NULL,
    payment_date     TIMESTAMP     NOT NULL,
    transaction_ref  VARCHAR(30)   NOT NULL
);

-- ---------------------------------------------------------------------
-- 19. FEEDBACK : 1:1 with REGISTRATION (one review per registration)
-- ---------------------------------------------------------------------
CREATE TABLE feedback (
    feedback_id      SERIAL     PRIMARY KEY,
    registration_id  INT        NOT NULL,
    rating           SMALLINT   NOT NULL,
    comment          TEXT,
    submitted_at     TIMESTAMP  NOT NULL
);

-- ---------------------------------------------------------------------
-- 20. AUDIT_LOG : filled automatically by triggers (12_triggers.sql)
-- ---------------------------------------------------------------------
CREATE TABLE audit_log (
    log_id       BIGSERIAL    PRIMARY KEY,
    table_name   VARCHAR(40)  NOT NULL,
    operation    VARCHAR(10)  NOT NULL,
    record_id    INT,
    old_data     JSONB,
    new_data     JSONB,
    changed_by   VARCHAR(60)  NOT NULL,
    changed_at   TIMESTAMP    NOT NULL
);
