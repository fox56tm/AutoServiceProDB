-- 1.Найти сервисные центры, где средняя стоимость заказа-наряда превышает 50 000 рублей. Вывести название сервиса, город и среднюю стоимость.
select name, city, round(avg(total_cost),2) from service_centers
join work_orders on work_orders.service_center_id = service_centers.service_center_id
group by service_centers.name, city
having avg(total_cost) > 50000;
--2. Найти мастеров, которые выполнили более 30 заказов-нарядов за последний месяц с рейтингом выше 4.7. Вывести имя мастера, специализацию и количество выполненных заказов.
select first_name || ' ' || last_name,
specialization, count(distinct wo.work_order_id)
from mechanics m
join work_order_services wos on wos.mechanic_id = m.mechanic_id
join work_orders wo on wos.work_order_id = wo.work_order_id  
where m.rating > 4.7
and wos.completed_at >= NOW() - interval '1 month'
and wo.status in ('ready', 'delivered')
group by m.mechanic_id
having count(distinct wo.work_order_id) > 30;
--3. Найти запчасти, которые заканчиваются на складе (остаток ниже минимального) хотя бы в одном сервисе. Вывести название запчасти, сервис и текущий остаток.
select
p.name as part_name,
s.name as service_center_name,
sci.quantity
from parts p
join service_center_inventory sci on sci.part_id = p.part_id
join service_centers s on s.service_center_id = sci.service_center_id
where sci.quantity < sci.min_stock_level;
--4. Найти автомобили клиентов, которые не обслуживались более года. Вывести VIN, марку, модель и имя владельца.
select
v.vin,
v.make,
v.model,
c.first_name || ' ' || c.last_name as owner_name
from vehicles v
join clients c on c.client_id = v.client_id
left join work_orders wo on wo.vehicle_id = v.vehicle_id
group by v.vehicle_id, c.client_id
having max(wo.started_at) < now() - interval '1 year'
or max(wo.started_at) is null;
