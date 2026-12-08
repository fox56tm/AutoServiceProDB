-- Процедура "Автоматическое напоминание о ТО". Процедура проверяет все автомобили клиентов и анализирует:
--    - пробег с последнего ТО (если прошло более 10 000 км);
--    - время с последнего ТО (если прошло более 6 месяцев);
--    - наличие активных гарантийных работ, срок которых истекает в ближайшие 30 дней.
   
--    Процедура автоматически отправляет клиентам уведомления о необходимости планового ТО или контрольного осмотра по гарантии. 
--    Вывести список клиентов и автомобилей, для которых отправлены напоминания.

-- Идемпотентное создание типа уведомлений
DO $$
BEGIN
    CREATE TYPE autoservice.notification_type AS ENUM (
        'maintenance_reminder', -- напоминание о плановом ТО
        'warranty_inspection'   -- контрольный осмотр по гарантии
    );
EXCEPTION
    WHEN duplicate_object THEN NULL;
END;
$$;

-- Таблица отправленных уведомлений и индексы
CREATE TABLE IF NOT EXISTS autoservice.client_notifications (
    notification_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    client_id         BIGINT                        NOT NULL REFERENCES autoservice.clients (client_id) ON DELETE CASCADE,
    vehicle_id        BIGINT                        NOT NULL REFERENCES autoservice.vehicles (vehicle_id) ON DELETE CASCADE,
    notification_type autoservice.notification_type NOT NULL,
    message           TEXT                          NOT NULL,
    sent_at           TIMESTAMPTZ                   NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_notifications_client_sent
    ON autoservice.client_notifications (client_id, sent_at DESC);

CREATE INDEX IF NOT EXISTS idx_notifications_vehicle_type_sent
    ON autoservice.client_notifications (vehicle_id, notification_type, sent_at DESC);

-- Функция автоматического напоминания о ТО и гарантийном осмотре
CREATE OR REPLACE FUNCTION autoservice.send_maintenance_reminders(
    p_cooldown_days INT DEFAULT 30
)
RETURNS TABLE (
    notification_id   BIGINT,
    client_id         BIGINT,
    client_name       TEXT,
    phone             VARCHAR(20),
    email             VARCHAR(255),
    vehicle_id        BIGINT,
    vehicle_info      TEXT,
    vin               CHAR(17),
    notification_type autoservice.notification_type,
    message           TEXT
)
LANGUAGE sql
AS $$
    WITH last_maintenance AS (
        -- Последнее завершённое плановое ТО для каждого автомобиля
        SELECT DISTINCT ON (wo.vehicle_id)
            wo.vehicle_id,
            COALESCE(wo.completed_at, wo.started_at) AS last_to_at,
            wo.mileage_at_visit                      AS last_to_mileage
        FROM autoservice.work_orders AS wo
        JOIN autoservice.work_order_services AS wos
            ON wos.work_order_id = wo.work_order_id
        JOIN autoservice.services AS s
            ON s.service_id = wos.service_id
        WHERE s.category = 'scheduled_maintenance'
          AND wo.status IN ('ready', 'delivered')
        ORDER BY
            wo.vehicle_id,
            COALESCE(wo.completed_at, wo.started_at) DESC,
            wo.mileage_at_visit DESC
    ),
    expiring_warranties AS (
        -- Активные гарантии, срок которых истекает в ближайшие 30 дней
        SELECT
            wo.vehicle_id,
            STRING_AGG(
                DISTINCT FORMAT('%s (до %s)', s.name, TO_CHAR(w.expires_at, 'DD.MM.YYYY')),
                ', '
                ORDER BY FORMAT('%s (до %s)', s.name, TO_CHAR(w.expires_at, 'DD.MM.YYYY'))
            ) AS warranty_details
        FROM autoservice.warranties AS w
        JOIN autoservice.work_order_services AS wos
            ON wos.work_order_service_id = w.work_order_service_id
        JOIN autoservice.work_orders AS wo
            ON wo.work_order_id = wos.work_order_id
        JOIN autoservice.vehicles AS v
            ON v.vehicle_id = wo.vehicle_id
        JOIN autoservice.services AS s
            ON s.service_id = wos.service_id
        WHERE w.expires_at BETWEEN CURRENT_DATE AND (CURRENT_DATE + 30)
          AND (w.expires_at_mileage_km IS NULL OR v.mileage_km < w.expires_at_mileage_km)
        GROUP BY wo.vehicle_id
    ),
    to_reminders AS (
        -- 1. Напоминания о плановом ТО (> 10 000 км или > 6 месяцев с последнего ТО)
        SELECT
            v.client_id,
            v.vehicle_id,
            'maintenance_reminder'::autoservice.notification_type AS n_type,
            FORMAT(
                'Необходимо плановое ТО для %s %s (VIN %s): %s.',
                v.make,
                v.model,
                v.vin,
                CONCAT_WS(
                    ' и ',
                    CASE
                        WHEN (v.mileage_km - lm.last_to_mileage) > 10000
                        THEN FORMAT('пройдено %s км с последнего ТО', v.mileage_km - lm.last_to_mileage)
                    END,
                    CASE
                        WHEN lm.last_to_at < NOW() - INTERVAL '6 months'
                        THEN FORMAT('последнее ТО было %s', TO_CHAR(lm.last_to_at, 'DD.MM.YYYY'))
                    END
                )
            ) AS n_message
        FROM autoservice.vehicles AS v
        JOIN last_maintenance AS lm
            ON lm.vehicle_id = v.vehicle_id
        WHERE (v.mileage_km - lm.last_to_mileage) > 10000
           OR lm.last_to_at < NOW() - INTERVAL '6 months'
    ),
    warranty_reminders AS (
        -- 2. Напоминания о контрольном осмотре по истекающей гарантии
        SELECT
            v.client_id,
            v.vehicle_id,
            'warranty_inspection'::autoservice.notification_type AS n_type,
            FORMAT(
                'Приглашаем на контрольный осмотр %s %s (VIN %s): истекает гарантия на работы — %s.',
                v.make,
                v.model,
                v.vin,
                ew.warranty_details
            ) AS n_message
        FROM autoservice.vehicles AS v
        JOIN expiring_warranties AS ew
            ON ew.vehicle_id = v.vehicle_id
    ),
    all_reminders AS (
        SELECT * FROM to_reminders
        UNION ALL
        SELECT * FROM warranty_reminders
    ),
    inserted AS (
        INSERT INTO autoservice.client_notifications AS cn (
            client_id,
            vehicle_id,
            notification_type,
            message
        )
        SELECT
            ar.client_id,
            ar.vehicle_id,
            ar.n_type,
            ar.n_message
        FROM all_reminders AS ar
        WHERE NOT EXISTS (
            SELECT 1
            FROM autoservice.client_notifications AS existing
            WHERE p_cooldown_days > 0
              AND existing.vehicle_id = ar.vehicle_id
              AND existing.notification_type = ar.n_type
              AND existing.sent_at >= NOW() - make_interval(days => p_cooldown_days)
        )
        RETURNING
            cn.notification_id,
            cn.client_id,
            cn.vehicle_id,
            cn.notification_type,
            cn.message
    )
    SELECT
        ins.notification_id,
        c.client_id,
        (c.first_name || ' ' || c.last_name)::TEXT                           AS client_name,
        c.phone,
        c.email,
        v.vehicle_id,
        (v.make || ' ' || v.model || ' (' || v.manufacture_year || ')')::TEXT AS vehicle_info,
        v.vin,
        ins.notification_type,
        ins.message
    FROM inserted AS ins
    JOIN autoservice.clients AS c
        ON c.client_id = ins.client_id
    JOIN autoservice.vehicles AS v
        ON v.vehicle_id = ins.vehicle_id
    ORDER BY c.client_id, v.vehicle_id, ins.notification_type;
$$;


SELECT * FROM autoservice.send_maintenance_reminders();
