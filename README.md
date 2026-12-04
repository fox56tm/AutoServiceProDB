# AutoServiceProDB
Project for db course 

## 1. Run

```bash
sudo docker compose --profile tools up -d
```
### Check

```bash
sudo docker compose ps
```

## 2. Create schema and insert data

```bash
sudo docker compose exec -T postgres psql -U autoservice -d autoservice_db < src/01_schema.sql
sudo docker compose exec -T postgres psql -U autoservice -d autoservice_db < src/02_generate_data.sql
```

## 3. Stop db

```bash
sudo docker compose --profile tools stop
```

## 4. Delete db with all data

```bash
sudo docker compose --profile tools down -v
```

## 5. Accesses

pgAdmin: http://localhost:5050

- Login: `admin@example.com`
- Password: `admin`

Connect server to pgAdmin (after `down -v`):

- Host: `postgres`
- Port: `5432`
- Database: `autoservice_db`
- User: `autoservice`
- Password: `autoservice_pass`

Connect from host:

```bash
psql -h localhost -p 5432 -U autoservice -d autoservice_db
```
