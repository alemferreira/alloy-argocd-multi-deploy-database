#!/usr/bin/env bash
# Generate a varied SQL workload against every monitored database so that
# Grafana Cloud Database Observability has query samples, wait events and
# schema details to display.
#
# Usage: scripts/generate-traffic.sh [rounds] [sleep-seconds-between-rounds]
set -euo pipefail

ROUNDS="${1:-10}"
PAUSE="${2:-3}"
NS=databases
KUBECTL=(kubectl --request-timeout=60s -n "$NS")

MYSQL_DBS=(mysql-1 mysql-2)
PG_DBS=(postgres-1 postgres-2)

log() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*"; }

pod_for() {
  "${KUBECTL[@]}" get pod -l "app=$1" \
    -o jsonpath='{.items[?(@.status.phase=="Running")].metadata.name}' | awk '{print $1}'
}

# ---------------------------------------------------------------- MySQL -----
mysql_exec() {
  local pod="$1" sql="$2"
  # MYSQL_PWD avoids mysql's "password on the command line is insecure" warning.
  "${KUBECTL[@]}" exec -i "$pod" -c mysql -- \
    sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot --database=app -N -B' <<<"$sql"
}

# Returns 1 when <table>.<column> exists in the app schema, 0 otherwise.
mysql_has_column() {
  mysql_exec "$1" "SELECT COUNT(*) FROM information_schema.columns
                   WHERE table_schema='app' AND table_name='$2' AND column_name='$3';"
}

mysql_seed() {
  local pod="$1"

  # Earlier ad-hoc sessions may have left tables with an incompatible shape;
  # rebuild them rather than failing on every round.
  if [[ "$(mysql_has_column "$pod" orders customer_id)" == "0" ]]; then
    mysql_exec "$pod" "DROP TABLE IF EXISTS orders;"
  fi
  if [[ "$(mysql_has_column "$pod" customers tier)" == "0" ]]; then
    mysql_exec "$pod" "DROP TABLE IF EXISTS orders; DROP TABLE IF EXISTS customers;"
  fi

  mysql_exec "$pod" "
CREATE TABLE IF NOT EXISTS customers (
  id     INT AUTO_INCREMENT PRIMARY KEY,
  name   VARCHAR(120) NOT NULL,
  region VARCHAR(40)  NOT NULL,
  tier   VARCHAR(20)  NOT NULL DEFAULT 'standard',
  KEY idx_region (region)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS orders (
  id          INT AUTO_INCREMENT PRIMARY KEY,
  customer_id INT NOT NULL,
  amount      DECIMAL(10,2) NOT NULL,
  status      VARCHAR(20)   NOT NULL,
  created_at  TIMESTAMP     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_customer (customer_id),
  KEY idx_status_created (status, created_at)
) ENGINE=InnoDB;
"

  if [[ "$(mysql_exec "$pod" 'SELECT COUNT(*) FROM customers;')" == "0" ]]; then
    mysql_exec "$pod" "
INSERT INTO customers (name, region, tier)
SELECT CONCAT('customer-', FLOOR(RAND()*100000)),
       ELT(FLOOR(1+RAND()*4), 'emea', 'apac', 'namer', 'latam'),
       ELT(FLOOR(1+RAND()*3), 'standard', 'premium', 'enterprise')
FROM information_schema.columns LIMIT 200;
"
  fi
}

mysql_workload() {
  local pod="$1"
  mysql_exec "$pod" "
-- point lookup on primary key
SELECT id, name, tier FROM customers WHERE id = FLOOR(1 + RAND() * 200);

-- indexed range scan
SELECT region, COUNT(*) AS c FROM customers WHERE region IN ('emea','apac') GROUP BY region;

-- write path
INSERT INTO orders (customer_id, amount, status)
SELECT id, ROUND(RAND()*500, 2),
       ELT(FLOOR(1+RAND()*3), 'pending', 'shipped', 'cancelled')
FROM customers ORDER BY RAND() LIMIT 50;

-- join with aggregation
SELECT c.region, c.tier, COUNT(o.id) AS orders, ROUND(SUM(o.amount), 2) AS revenue
FROM customers c JOIN orders o ON o.customer_id = c.id
GROUP BY c.region, c.tier
ORDER BY revenue DESC;

-- unindexed scan (deliberately inefficient, shows up as a slow query)
SELECT COUNT(*) FROM orders WHERE amount * 1.21 > 300;

-- correlated subquery
SELECT c.name,
       (SELECT MAX(o.amount) FROM orders o WHERE o.customer_id = c.id) AS biggest
FROM customers c ORDER BY biggest DESC LIMIT 10;

-- pattern match
SELECT COUNT(*) FROM customers WHERE name LIKE '%9%';

-- update and delete
UPDATE orders SET status = 'shipped'
WHERE status = 'pending' ORDER BY id LIMIT 10;
DELETE FROM orders WHERE status = 'cancelled' ORDER BY id LIMIT 5;

-- explicit slow statement so latency panels have signal
SELECT SLEEP(0.35);
"
}

# ------------------------------------------------------------- Postgres -----
pg_exec() {
  local pod="$1" sql="$2"
  "${KUBECTL[@]}" exec -i "$pod" -c postgres -- \
    env PGOPTIONS='-c client_min_messages=warning' \
    psql -U postgres -d app -v ON_ERROR_STOP=1 -qAt <<<"$sql"
}

pg_has_column() {
  pg_exec "$1" "SELECT count(*) FROM information_schema.columns
                WHERE table_name='$2' AND column_name='$3';" 2>/dev/null
}

pg_seed() {
  local pod="$1"

  if [[ "$(pg_has_column "$pod" orders customer_id)" == "0" ]]; then
    pg_exec "$pod" "DROP TABLE IF EXISTS orders;" >/dev/null 2>&1 || true
  fi
  if [[ "$(pg_has_column "$pod" customers tier)" == "0" ]]; then
    pg_exec "$pod" "DROP TABLE IF EXISTS orders; DROP TABLE IF EXISTS customers;" >/dev/null 2>&1 || true
  fi

  pg_exec "$pod" "
CREATE TABLE IF NOT EXISTS customers (
  id     SERIAL PRIMARY KEY,
  name   TEXT NOT NULL,
  region TEXT NOT NULL,
  tier   TEXT NOT NULL DEFAULT 'standard'
);
CREATE INDEX IF NOT EXISTS idx_customers_region ON customers (region);

CREATE TABLE IF NOT EXISTS orders (
  id          SERIAL PRIMARY KEY,
  customer_id INTEGER NOT NULL REFERENCES customers (id) ON DELETE CASCADE,
  amount      NUMERIC(10,2) NOT NULL,
  status      TEXT NOT NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_orders_customer ON orders (customer_id);
CREATE INDEX IF NOT EXISTS idx_orders_status_created ON orders (status, created_at);
"

  if [[ "$(pg_exec "$pod" 'SELECT count(*) FROM customers;' 2>/dev/null)" == "0" ]]; then
    pg_exec "$pod" "
INSERT INTO customers (name, region, tier)
SELECT 'customer-' || g,
       (ARRAY['emea','apac','namer','latam'])[1 + (random()*3)::int],
       (ARRAY['standard','premium','enterprise'])[1 + (random()*2)::int]
FROM generate_series(1, 200) AS g;
"
  fi
}

pg_workload() {
  local pod="$1"
  pg_exec "$pod" "
-- point lookup on primary key
SELECT id, name, tier FROM customers WHERE id = (1 + (random()*199)::int);

-- indexed range scan
SELECT region, count(*) FROM customers WHERE region IN ('emea','apac') GROUP BY region;

-- write path
INSERT INTO orders (customer_id, amount, status)
SELECT id, round((random()*500)::numeric, 2),
       (ARRAY['pending','shipped','cancelled'])[1 + (random()*2)::int]
FROM customers ORDER BY random() LIMIT 50;

-- join with aggregation
SELECT c.region, c.tier, count(o.id) AS orders, round(sum(o.amount), 2) AS revenue
FROM customers c JOIN orders o ON o.customer_id = c.id
GROUP BY c.region, c.tier
ORDER BY revenue DESC;

-- unindexed scan (deliberately inefficient, shows up as a slow query)
SELECT count(*) FROM orders WHERE amount * 1.21 > 300;

-- window function
SELECT customer_id, amount,
       rank() OVER (PARTITION BY customer_id ORDER BY amount DESC) AS rnk
FROM orders LIMIT 100;

-- CTE with pattern match
WITH matched AS (SELECT * FROM customers WHERE name LIKE '%9%')
SELECT count(*) FROM matched;

-- update and delete
UPDATE orders SET status = 'shipped'
WHERE id IN (SELECT id FROM orders WHERE status = 'pending' LIMIT 10);
DELETE FROM orders WHERE id IN (SELECT id FROM orders WHERE status = 'cancelled' LIMIT 5);

-- explicit slow statement so latency panels have signal
SELECT pg_sleep(0.35);

ANALYZE customers;
"
}

# ------------------------------------------------------------------ main -----
# bash 3.2 (macOS default) has no associative arrays, so pods are tracked as
# "db=pod" entries in a plain array.
RESOLVED=()
for d in "${MYSQL_DBS[@]}" "${PG_DBS[@]}"; do
  p="$(pod_for "$d" || true)"
  if [[ -z "$p" ]]; then
    log "WARN  $d has no Running pod, skipping"
  else
    RESOLVED+=("$d=$p")
    log "found $d -> $p"
  fi
done

engine_of() { case "$1" in mysql-*) echo mysql ;; *) echo postgres ;; esac; }

log "seeding schemas"
for entry in "${RESOLVED[@]}"; do
  d="${entry%%=*}"; p="${entry#*=}"
  if [[ "$(engine_of "$d")" == mysql ]]; then
    mysql_seed "$p" >/dev/null && log "seeded $d"
  else
    pg_seed "$p" >/dev/null && log "seeded $d"
  fi
done

log "running $ROUNDS rounds (pause ${PAUSE}s)"
for ((r = 1; r <= ROUNDS; r++)); do
  for entry in "${RESOLVED[@]}"; do
    d="${entry%%=*}"; p="${entry#*=}"
    if [[ "$(engine_of "$d")" == mysql ]]; then
      out="$(mysql_workload "$p" 2>&1)" && rc=0 || rc=$?
    else
      out="$(pg_workload "$p" 2>&1)" && rc=0 || rc=$?
    fi
    if ((rc == 0)); then
      log "round $r/$ROUNDS  $d ok"
    else
      log "round $r/$ROUNDS  $d FAILED (rc=$rc)"
      printf '%s\n' "$out" | grep -vi 'using a password' | sed 's/^/    | /'
    fi
  done
  ((r < ROUNDS)) && sleep "$PAUSE"
done

log "done"
