-- Загруженность сервисов. 
--Для каждого сервисного центра показать загруженность по дням недели за последний месяц (количество заказ-нарядов в каждый день).

CREATE OR REPLACE VIEW autoservice.v_service_center_weekly_load AS
SELECT
    sc.service_center_id,
    sc.name                                 AS service_center_name,
    EXTRACT(ISODOW FROM wo.started_at)::INT AS day_of_week_num,
    TO_CHAR(wo.started_at, 'FMDay')         AS day_of_week,
    COUNT(wo.work_order_id)                 AS work_orders_count
FROM autoservice.service_centers AS sc
JOIN autoservice.work_orders AS wo
    ON wo.service_center_id = sc.service_center_id
WHERE wo.started_at >= NOW() - INTERVAL '1 month'
  AND wo.started_at <= NOW()
GROUP BY
    sc.service_center_id,
    sc.name,
    day_of_week_num,
    day_of_week
ORDER BY
    sc.service_center_id,
    day_of_week_num;


-- Эффективность мастеров. 
-- Найти наиболее эффективных мастеров (по соотношению количества выполненных нормо-часов к фактически отработанным часам)
-- для каждого сервиса. Вывести имя мастера, сервис и коэффициент эффективности.

WITH mechanic_efficiency AS (
    SELECT
        sc.name                                                 AS service_center_name,
        m.first_name || ' ' || m.last_name                      AS mechanic_name,
        ROUND(SUM(s.standard_hours) / SUM(wos.actual_hours), 2) AS efficiency_ratio,
        RANK() OVER (
            PARTITION BY sc.service_center_id
            ORDER BY SUM(s.standard_hours) / SUM(wos.actual_hours) DESC
        ) AS rnk
    FROM autoservice.mechanics AS m
    JOIN autoservice.service_centers AS sc
        ON sc.service_center_id = m.service_center_id
    JOIN autoservice.work_order_services AS wos
        ON wos.mechanic_id = m.mechanic_id
    JOIN autoservice.services AS s
        ON s.service_id = wos.service_id
    WHERE wos.completed_at IS NOT NULL
      AND wos.actual_hours IS NOT NULL
    GROUP BY
        sc.service_center_id,
        sc.name,
        m.mechanic_id,
        m.first_name,
        m.last_name
)
SELECT
    mechanic_name,
    service_center_name,
    efficiency_ratio
FROM mechanic_efficiency
WHERE rnk = 1
ORDER BY service_center_name, efficiency_ratio DESC;

-- Определить "оптимальное время" для записи в каждый сервис: 
-- день недели и время, когда сервис наименее загружен, но при этом доступны мастера нужной специализации. 
-- Учесть среднее время выполнения каждого типа услуг.

WITH category_specs (service_category, specialization) AS (
    -- Соответствие 6 категорий услуг 4 специализациям мастеров
    VALUES
        ('scheduled_maintenance'::autoservice.service_category, 'engine_specialist'::autoservice.mechanic_specialization),
        ('scheduled_maintenance'::autoservice.service_category, 'diagnostician'::autoservice.mechanic_specialization),
        ('engine_repair'::autoservice.service_category,         'engine_specialist'::autoservice.mechanic_specialization),
        ('chassis_repair'::autoservice.service_category,        'engine_specialist'::autoservice.mechanic_specialization),
        ('chassis_repair'::autoservice.service_category,        'diagnostician'::autoservice.mechanic_specialization),
        ('body_repair'::autoservice.service_category,           'body_specialist'::autoservice.mechanic_specialization),
        ('diagnostics'::autoservice.service_category,           'diagnostician'::autoservice.mechanic_specialization),
        ('diagnostics'::autoservice.service_category,           'electrician'::autoservice.mechanic_specialization),
        ('tire_service'::autoservice.service_category,          'engine_specialist'::autoservice.mechanic_specialization),
        ('tire_service'::autoservice.service_category,          'body_specialist'::autoservice.mechanic_specialization)
),
service_durations AS (
    -- Среднее время выполнения каждого типа услуг (факт, при отсутствии — нормо-часы)
    SELECT
        s.category                                                                     AS service_category,
        ROUND(COALESCE(AVG(wos.actual_hours), AVG(s.standard_hours)), 2)               AS avg_hours,
        GREATEST(1, CEIL(COALESCE(AVG(wos.actual_hours), AVG(s.standard_hours)))::INT) AS slot_hours
    FROM autoservice.services AS s
    LEFT JOIN autoservice.work_order_services AS wos
        ON wos.service_id = s.service_id
       AND wos.actual_hours IS NOT NULL
    GROUP BY s.category
),
center_availability AS (
    -- Филиалы, в которых есть активные мастера нужной специализации
    SELECT
        sc.service_center_id,
        sc.name                       AS service_center_name,
        cs.service_category,
        COUNT(DISTINCT m.mechanic_id) AS available_mechanics
    FROM autoservice.service_centers AS sc
    JOIN autoservice.mechanics AS m
        ON m.service_center_id = sc.service_center_id
       AND m.is_active = TRUE
    JOIN category_specs AS cs
        ON cs.specialization = m.specialization
    GROUP BY
        sc.service_center_id,
        sc.name,
        cs.service_category
),
order_durations AS (
    -- Длительность каждого заказа-наряда для распределения нагрузки по часам
    SELECT
        wo.work_order_id,
        wo.service_center_id,
        EXTRACT(ISODOW FROM wo.started_at)::INT AS iso_dow,
        EXTRACT(HOUR FROM wo.started_at)::INT   AS start_hour,
        LEAST(
            8,
            GREATEST(1, CEIL(COALESCE(SUM(COALESCE(wos.actual_hours, s.standard_hours)), 1))::INT)
        ) AS busy_hours
    FROM autoservice.work_orders AS wo
    LEFT JOIN autoservice.work_order_services AS wos
        ON wos.work_order_id = wo.work_order_id
    LEFT JOIN autoservice.services AS s
        ON s.service_id = wos.service_id
    GROUP BY
        wo.work_order_id,
        wo.service_center_id,
        wo.started_at
),
hourly_load AS (
    -- Почасовая загруженность каждого филиала (рабочий день 09:00–20:00)
    SELECT
        od.service_center_id,
        od.iso_dow,
        gs.h     AS hour_of_day,
        COUNT(*) AS orders_in_hour
    FROM order_durations AS od
    CROSS JOIN LATERAL generate_series(od.start_hour, od.start_hour + od.busy_hours - 1) AS gs(h)
    WHERE gs.h BETWEEN 9 AND 19
    GROUP BY
        od.service_center_id,
        od.iso_dow,
        gs.h
),
slot_scores AS (
    -- Оценка суммарной загрузки за всё окно выполнения услуги [start_hour, start_hour + slot_hours)
    SELECT
        ca.service_center_id,
        ca.service_center_name,
        ca.service_category,
        ca.available_mechanics,
        sd.avg_hours,
        sd.slot_hours,
        d.iso_dow,
        h.start_hour,
        COALESCE(SUM(hl.orders_in_hour), 0) AS window_load
    FROM center_availability AS ca
    JOIN service_durations AS sd
        ON sd.service_category = ca.service_category
    CROSS JOIN generate_series(1, 7) AS d(iso_dow)
    CROSS JOIN generate_series(9, 19) AS h(start_hour)
    LEFT JOIN hourly_load AS hl
        ON hl.service_center_id = ca.service_center_id
       AND hl.iso_dow = d.iso_dow
       AND hl.hour_of_day >= h.start_hour
       AND hl.hour_of_day <  h.start_hour + LEAST(sd.slot_hours, 11)
    WHERE h.start_hour + LEAST(sd.slot_hours, 11) <= 20
    GROUP BY
        ca.service_center_id,
        ca.service_center_name,
        ca.service_category,
        ca.available_mechanics,
        sd.avg_hours,
        sd.slot_hours,
        d.iso_dow,
        h.start_hour
),
ranked_slots AS (
    SELECT
        *,
        ROW_NUMBER() OVER (
            PARTITION BY service_center_id, service_category
            ORDER BY window_load ASC, iso_dow ASC, start_hour ASC
        ) AS rn
    FROM slot_scores
)
SELECT
    service_center_name,
    service_category,
    (ARRAY['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'])[iso_dow]        AS optimal_day,
    LPAD(start_hour::TEXT, 2, '0') || ':00'                           AS optimal_start_time,
    LPAD((start_hour + LEAST(slot_hours, 11))::TEXT, 2, '0') || ':00' AS estimated_end_time,
    avg_hours                                                         AS avg_service_hours,
    available_mechanics,
    window_load                                                       AS historical_window_load
FROM ranked_slots
WHERE rn = 1
ORDER BY service_center_name, service_category;