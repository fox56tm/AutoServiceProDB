SET search_path TO autoservice, public;


--Проверка перед созданием заказа-наряда. Перед принятием автомобиля в работу проверить:
--   - есть ли свободные подъёмники в сервисе на указанное время;
--   - доступны ли мастера нужной специализации;
--   - есть ли необходимые запчасти на складе (если указаны в заказе);
--   - не превышает ли количество заказов мастера в день лимит (8 заказов).
--   
--   Напишите хранимую процедуру, которая будет принимать параметрами 
--   ID сервиса, тип услуги, дату и время, и будет печатать ответ "можно принять" или "нельзя"
--   с указанием причины отказа. На основании процедуры сделайте триггер, который будет блокировать
--   создание заказа-наряда, если вердикт "нельзя".

CREATE OR REPLACE PROCEDURE autoservice.check_work_order_acceptance(
    p_service_center_id BIGINT,                        -- ID сервисного центра
    p_service_category  autoservice.service_category,  -- категория услуги
    p_visit_time        TIMESTAMPTZ,                   -- дата и время приёма автомобиля
    p_part_ids          BIGINT[] DEFAULT NULL,         -- опционально: массив ID запчастей
    INOUT p_verdict     TEXT     DEFAULT NULL          -- "можно принять" / "нельзя: ..."
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_total_lifts     SMALLINT;
    v_busy_lifts      INTEGER;
    v_total_mechanics INTEGER;
    v_free_mechanics  INTEGER := 0;
    v_mechanic_id     BIGINT;
    v_orders_today    INTEGER;
    v_part_id         BIGINT;
    v_part_qty        INTEGER;
BEGIN
    --существование сервиса и число подъёмников
    SELECT lifts_count
    INTO v_total_lifts
    FROM autoservice.service_centers
    WHERE service_center_id = p_service_center_id;

    IF NOT FOUND THEN
        p_verdict := 'нельзя: нет центра с таким ID';
        RAISE NOTICE '%', p_verdict;
        RETURN;
    END IF;

    -- свободные подъёмники в указанное время
    SELECT COUNT(*)
    INTO v_busy_lifts
    FROM autoservice.work_orders
    WHERE service_center_id = p_service_center_id
      AND status IN ('accepted', 'in_progress')
      AND started_at <= p_visit_time
      AND (completed_at IS NULL OR completed_at > p_visit_time);

    IF v_busy_lifts >= v_total_lifts THEN
        p_verdict := 'нельзя: нет свободных подъёмников на указанное время';
        RAISE NOTICE '%', p_verdict;
        RETURN;
    END IF;

    -- наличие активных мастеров нужной специализации
    SELECT COUNT(*)
    INTO v_total_mechanics
    FROM autoservice.mechanics m
    JOIN autoservice.category_specializations cs
      ON cs.mechanic_specialization = m.specialization
    WHERE m.service_center_id = p_service_center_id
      AND m.is_active = TRUE
      AND cs.service_category = p_service_category;

    IF v_total_mechanics = 0 THEN
        p_verdict := 'нельзя: нет активных мастеров нужной специализации';
        RAISE NOTICE '%', p_verdict;
        RETURN;
    END IF;

    -- дневной лимит заказов (меньше 8 на p_visit_time)
    FOR v_mechanic_id IN
        SELECT m.mechanic_id
        FROM autoservice.mechanics m
        JOIN autoservice.category_specializations cs
          ON cs.mechanic_specialization = m.specialization
        WHERE m.service_center_id = p_service_center_id
          AND m.is_active = TRUE
          AND cs.service_category = p_service_category
    LOOP
        SELECT COUNT(DISTINCT wos.work_order_id)
        INTO v_orders_today
        FROM autoservice.work_order_services wos
        JOIN autoservice.work_orders wo ON wo.work_order_id = wos.work_order_id
        WHERE wos.mechanic_id = v_mechanic_id
          AND wo.started_at::DATE = p_visit_time::DATE;

        IF v_orders_today < 8 THEN
            v_free_mechanics := v_free_mechanics + 1;
        END IF;
    END LOOP;

    IF v_free_mechanics = 0 THEN
        p_verdict := 'нельзя: все подходящие мастера достигли лимита в 8 заказов на этот день';
        RAISE NOTICE '%', p_verdict;
        RETURN;
    END IF;

    -- наличие запчастей на складе
    IF p_part_ids IS NOT NULL THEN
        FOREACH v_part_id IN ARRAY p_part_ids
        LOOP
            SELECT quantity
            INTO v_part_qty
            FROM autoservice.service_center_inventory
            WHERE service_center_id = p_service_center_id
              AND part_id = v_part_id;

            IF NOT FOUND OR v_part_qty < 1 THEN
                p_verdict := 'нельзя: на складе нет запчасти (part_id = ' || v_part_id || ')';
                RAISE NOTICE '%', p_verdict;
                RETURN;
            END IF;
        END LOOP;
    END IF;

    p_verdict := 'можно принять';
    RAISE NOTICE '%', p_verdict;
END;
$$;

CREATE OR REPLACE FUNCTION autoservice.trg_fn_check_work_order()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_service_category autoservice.service_category;
    v_verdict          TEXT;
BEGIN
    SELECT service_category
    INTO v_service_category
    FROM autoservice.appointments
    WHERE appointment_id = NEW.appointment_id;

    CALL autoservice.check_work_order_acceptance(
        NEW.service_center_id,
        v_service_category,
        NEW.started_at,
        NULL,
        v_verdict
    );

    IF v_verdict LIKE 'нельзя%' THEN
        RAISE EXCEPTION 'Создание заказа-наряда отклонено — %', v_verdict;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_check_work_order ON autoservice.work_orders;
CREATE TRIGGER trg_check_work_order
BEFORE INSERT ON autoservice.work_orders
FOR EACH ROW
EXECUTE FUNCTION autoservice.trg_fn_check_work_order();

-- примеры вызова процедуры check_work_order_acceptance:
-- 1) базовый вызов без проверки запчастей
-- CALL autoservice.check_work_order_acceptance(1, 'scheduled_maintenance', '2026-12-15 10:00+03');
--
-- 2) вызов с проверкой наличия запчастей на складе
-- CALL autoservice.check_work_order_acceptance(1, 'engine_repair', '2026-12-15 14:00+03', ARRAY[1, 2, 3]::BIGINT[]);
--
-- 3) получение вердикта в переменную (PL/pgSQL)
-- DO $$
-- DECLARE
--     v_verdict TEXT;
-- BEGIN
--     CALL autoservice.check_work_order_acceptance(1, 'diagnostics', NOW() + INTERVAL '1 day', NULL, v_verdict);
--     RAISE NOTICE 'Результат проверки: %', v_verdict;
-- END;
-- $$;
--
-- 4) пример отказа (несуществующий центр)
-- CALL autoservice.check_work_order_acceptance(999999, 'tire_service', NOW());

-- примеры для триггера trg_check_work_order:
-- 1) попытка создания заказа-наряда (при провале проверки выбросит EXCEPTION)
-- INSERT INTO autoservice.work_orders (service_center_id, appointment_id, client_id, vehicle_id, mileage_at_visit, started_at, status)
-- VALUES (6, 475, 1, 1, 50000, '2026-12-15 10:00+02', 'accepted');
--
-- 2) пример гарантированного срабатывания блокировки триггером (несуществующий центр / занятые подъёмники)
-- INSERT INTO autoservice.work_orders (service_center_id, appointment_id, client_id, vehicle_id, mileage_at_visit, started_at, status)
-- VALUES (999999, 475, 1, 1, 50000, '2026-12-15 10:00+03', 'accepted');

-- Процедура "Автоматическое напоминание о ТО". Процедура проверяет все автомобили клиентов и анализирует:
--    - пробег с последнего ТО (если прошло более 10 000 км);
--    - время с последнего ТО (если прошло более 6 месяцев);
--    - наличие активных гарантийных работ, срок которых истекает в ближайшие 30 дней.
   
--    Процедура автоматически отправляет клиентам уведомления о необходимости планового ТО или контрольного осмотра по гарантии. 
--    Вывести список клиентов и автомобилей, для которых отправлены напоминания.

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
