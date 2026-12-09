CREATE SCHEMA IF NOT EXISTS autoservice;
SET search_path TO autoservice, public;

CREATE TYPE center_specialization AS ENUM (
    'universal',      -- универсальный
    'german_only',    -- только немецкие авто
    'japanese_only',  -- только японские авто
    'ev_only'         -- только электромобили
);

CREATE TYPE engine_type AS ENUM (
    'petrol',
    'diesel',
    'hybrid',
    'electric',
    'lpg'
);

CREATE TYPE service_category AS ENUM (
    'scheduled_maintenance', -- плановое ТО
    'engine_repair',         -- ремонт двигателя
    'chassis_repair',        -- ремонт ходовой части
    'body_repair',           -- кузовной ремонт
    'diagnostics',           -- диагностика
    'tire_service'           -- шиномонтаж
);

CREATE TYPE mechanic_specialization AS ENUM (
    'engine_specialist', -- моторист
    'electrician',       -- электрик
    'body_specialist',   -- кузовщик
    'diagnostician'      -- диагност
);

CREATE TYPE appointment_status AS ENUM (
    'scheduled',  -- запланирована
    'confirmed',  -- подтверждена
    'cancelled',  -- отменена
    'completed'   -- выполнена
);

CREATE TYPE work_order_status AS ENUM (
    'accepted',       -- принят
    'in_progress',    -- в работе
    'awaiting_parts', -- ожидает запчасти
    'ready',          -- готов
    'delivered'       -- выдан
);

CREATE TABLE service_centers (
    service_center_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name              VARCHAR(150)          NOT NULL,
    city              VARCHAR(100)          NOT NULL,
    address           VARCHAR(255)          NOT NULL,
    lifts_count       SMALLINT              NOT NULL CHECK (lifts_count > 0),
    specialization    center_specialization NOT NULL DEFAULT 'universal',
    UNIQUE (city, address)
);

CREATE TABLE clients (
    client_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    first_name VARCHAR(100) NOT NULL,
    last_name  VARCHAR(100) NOT NULL,
    phone      VARCHAR(20)  NOT NULL UNIQUE,
    email      VARCHAR(255) UNIQUE CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    created_at TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE vehicles (
    vehicle_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    client_id        BIGINT       NOT NULL REFERENCES clients (client_id) ON DELETE RESTRICT,
    vin              CHAR(17)     NOT NULL UNIQUE CHECK (vin ~ '^[A-HJ-NPR-Z0-9]{17}$'),
    make             VARCHAR(60)  NOT NULL,
    model            VARCHAR(80)  NOT NULL,
    manufacture_year SMALLINT     NOT NULL CHECK (manufacture_year BETWEEN 1900 AND 2100),
    mileage_km       INTEGER      NOT NULL CHECK (mileage_km >= 0),
    engine_type      engine_type  NOT NULL
);

CREATE TABLE services (
    service_id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    category                service_category NOT NULL,
    name                    VARCHAR(200)     NOT NULL,
    description             TEXT,
    base_price              NUMERIC(10, 2)   NOT NULL CHECK (base_price >= 0),
    standard_hours          NUMERIC(5, 2)    NOT NULL CHECK (standard_hours > 0),
    default_warranty_months SMALLINT         CHECK (default_warranty_months > 0),
    default_warranty_km     INTEGER          CHECK (default_warranty_km > 0),
    UNIQUE (category, name)
);

CREATE TABLE mechanics (
    mechanic_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id BIGINT                  NOT NULL REFERENCES service_centers (service_center_id) ON DELETE RESTRICT,
    first_name        VARCHAR(100)            NOT NULL,
    last_name         VARCHAR(100)            NOT NULL,
    specialization    mechanic_specialization NOT NULL,
    grade             SMALLINT                NOT NULL CHECK (grade BETWEEN 3 AND 6),
    hourly_rate       NUMERIC(10, 2)          NOT NULL CHECK (hourly_rate > 0),
    rating            NUMERIC(3, 2)           NOT NULL DEFAULT 0.00 CHECK (rating BETWEEN 0.00 AND 5.00),
    is_active         BOOLEAN                 NOT NULL DEFAULT TRUE
);

CREATE TABLE parts (
    part_id      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sku          VARCHAR(64)    NOT NULL UNIQUE,
    name         VARCHAR(200)   NOT NULL,
    manufacturer VARCHAR(120)   NOT NULL,
    unit_price   NUMERIC(10, 2) NOT NULL CHECK (unit_price >= 0)
);

CREATE TABLE service_center_inventory (
    service_center_id BIGINT      NOT NULL REFERENCES service_centers (service_center_id) ON DELETE CASCADE,
    part_id           BIGINT      NOT NULL REFERENCES parts (part_id) ON DELETE RESTRICT,
    quantity          INTEGER     NOT NULL DEFAULT 0 CHECK (quantity >= 0),
    min_stock_level   INTEGER     NOT NULL DEFAULT 0 CHECK (min_stock_level >= 0),
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (service_center_id, part_id)
);

CREATE TABLE appointments (
    appointment_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id BIGINT             NOT NULL REFERENCES service_centers (service_center_id) ON DELETE RESTRICT,
    client_id         BIGINT             NOT NULL REFERENCES clients (client_id) ON DELETE RESTRICT,
    vehicle_id        BIGINT             NOT NULL REFERENCES vehicles (vehicle_id) ON DELETE RESTRICT,
    service_category  service_category   NOT NULL,
    service_id        BIGINT             REFERENCES services (service_id) ON DELETE RESTRICT,
    scheduled_at      TIMESTAMPTZ        NOT NULL,
    status            appointment_status NOT NULL DEFAULT 'scheduled',
    notes             TEXT,
    created_at        TIMESTAMPTZ        NOT NULL DEFAULT NOW()
);

CREATE TABLE work_orders (
    work_order_id     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    service_center_id BIGINT            NOT NULL REFERENCES service_centers (service_center_id) ON DELETE RESTRICT,
    client_id         BIGINT            NOT NULL REFERENCES clients (client_id) ON DELETE RESTRICT,
    vehicle_id        BIGINT            NOT NULL REFERENCES vehicles (vehicle_id) ON DELETE RESTRICT,
    appointment_id    BIGINT            NOT NULL UNIQUE REFERENCES appointments (appointment_id) ON DELETE RESTRICT,
    mileage_at_visit  INTEGER           NOT NULL CHECK (mileage_at_visit >= 0),
    started_at        TIMESTAMPTZ       NOT NULL DEFAULT NOW(),
    completed_at      TIMESTAMPTZ       CHECK (completed_at IS NULL OR completed_at >= started_at),
    status            work_order_status NOT NULL DEFAULT 'accepted',
    total_cost        NUMERIC(12, 2)    NOT NULL DEFAULT 0.00 CHECK (total_cost >= 0)
);

CREATE TABLE work_order_services (
    work_order_service_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    work_order_id         BIGINT         NOT NULL REFERENCES work_orders (work_order_id) ON DELETE CASCADE,
    service_id            BIGINT         NOT NULL REFERENCES services (service_id) ON DELETE RESTRICT,
    mechanic_id           BIGINT         REFERENCES mechanics (mechanic_id) ON DELETE RESTRICT,
    agreed_price          NUMERIC(10, 2) NOT NULL CHECK (agreed_price >= 0),
    actual_hours          NUMERIC(5, 2)  CHECK (actual_hours > 0),
    completed_at          TIMESTAMPTZ
);

CREATE TABLE warranties (
    warranty_id           BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    work_order_service_id BIGINT  NOT NULL UNIQUE REFERENCES work_order_services (work_order_service_id) ON DELETE CASCADE,
    start_date            DATE    NOT NULL,
    warranty_months       SMALLINT CHECK (warranty_months > 0),
    expires_at            DATE     CHECK (expires_at IS NULL OR expires_at >= start_date),
    start_mileage_km      INTEGER NOT NULL CHECK (start_mileage_km >= 0),
    warranty_mileage_km   INTEGER CHECK (warranty_mileage_km > 0),
    expires_at_mileage_km INTEGER GENERATED ALWAYS AS (start_mileage_km + warranty_mileage_km) STORED,
    CHECK (warranty_months IS NOT NULL OR warranty_mileage_km IS NOT NULL)
);

CREATE TABLE work_order_parts (
    work_order_id     BIGINT         NOT NULL REFERENCES work_orders (work_order_id) ON DELETE CASCADE,
    part_id           BIGINT         NOT NULL REFERENCES parts (part_id) ON DELETE RESTRICT,
    quantity          INTEGER        NOT NULL CHECK (quantity > 0),
    unit_price_at_use NUMERIC(10, 2) NOT NULL CHECK (unit_price_at_use >= 0),
    PRIMARY KEY (work_order_id, part_id)
);

CREATE TABLE mechanic_reviews (
    review_id     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    work_order_id BIGINT      NOT NULL REFERENCES work_orders (work_order_id) ON DELETE CASCADE,
    mechanic_id   BIGINT      NOT NULL REFERENCES mechanics (mechanic_id) ON DELETE RESTRICT,
    client_id     BIGINT      NOT NULL REFERENCES clients (client_id) ON DELETE RESTRICT,
    score         SMALLINT    NOT NULL CHECK (score BETWEEN 1 AND 5),
    comment       TEXT,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (work_order_id, mechanic_id)
);

-- связь категорий услуг и специализаций мастеров.
CREATE TABLE category_specializations (
    service_category        service_category        NOT NULL,
    mechanic_specialization mechanic_specialization NOT NULL,
    PRIMARY KEY (service_category, mechanic_specialization)
);

-- заполнение соответствий сразу при создании схемы
INSERT INTO category_specializations (service_category, mechanic_specialization) VALUES
    ('scheduled_maintenance', 'engine_specialist'),
    ('scheduled_maintenance', 'diagnostician'),
    ('engine_repair',         'engine_specialist'),
    ('chassis_repair',        'engine_specialist'),
    ('chassis_repair',        'diagnostician'),
    ('body_repair',           'body_specialist'),
    ('diagnostics',           'diagnostician'),
    ('diagnostics',           'electrician'),
    ('tire_service',          'engine_specialist'),
    ('tire_service',          'body_specialist');

-- тип и таблица уведомлений (для процедуры ТО)
CREATE TYPE notification_type AS ENUM (
    'maintenance_reminder', -- напоминание о ТО
    'warranty_inspection'   -- контрольный осмотр по гарантии
);

-- журнал отправленных клиентам уведомлений (для процедуры о ТО)
CREATE TABLE client_notifications (
    notification_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    client_id         BIGINT            NOT NULL REFERENCES clients (client_id) ON DELETE CASCADE,
    vehicle_id        BIGINT            NOT NULL REFERENCES vehicles (vehicle_id) ON DELETE CASCADE,
    notification_type notification_type NOT NULL,
    message           TEXT              NOT NULL,
    sent_at           TIMESTAMPTZ       NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_notifications_client_sent
    ON client_notifications (client_id, sent_at DESC);

CREATE INDEX idx_notifications_vehicle_type_sent
    ON client_notifications (vehicle_id, notification_type, sent_at DESC);
CREATE INDEX idx_vehicles_client_id            ON vehicles (client_id);
CREATE INDEX idx_mechanics_center_id           ON mechanics (service_center_id);
CREATE INDEX idx_inventory_part_id             ON service_center_inventory (part_id);
CREATE INDEX idx_inventory_center_id           ON service_center_inventory (service_center_id);
CREATE INDEX idx_inventory_low_stock           ON service_center_inventory (service_center_id)
    WHERE quantity <= min_stock_level;

CREATE INDEX idx_appointments_center_time      ON appointments (service_center_id, scheduled_at);
CREATE INDEX idx_appointments_client_id        ON appointments (client_id);

CREATE INDEX idx_work_orders_vehicle_history   ON work_orders (vehicle_id, started_at DESC);
CREATE INDEX idx_work_orders_center_status     ON work_orders (service_center_id, status);
CREATE INDEX idx_work_orders_client_id         ON work_orders (client_id);

CREATE INDEX idx_wo_services_order_id          ON work_order_services (work_order_id);
CREATE INDEX idx_wo_services_mechanic_id       ON work_order_services (mechanic_id);
CREATE INDEX idx_wo_parts_part_id              ON work_order_parts (part_id);
CREATE INDEX idx_reviews_mechanic_id           ON mechanic_reviews (mechanic_id);
