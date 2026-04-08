CREATE TABLE IF NOT EXISTS orders (
    id          SERIAL PRIMARY KEY,
    region      VARCHAR(2) NOT NULL,
    customer_id BIGINT,
    amount      NUMERIC(10,2),
    created_at  TIMESTAMPTZ DEFAULT NOW()
);

-- Optional: native Postgres partitioning inside each shard for extra speed
-- (PgDog doesn't require it, but it's nice)
-- ALTER TABLE orders PARTITION BY LIST (region);

# Connect to PgDog

select * from orders


# Test 1: Force routing with SET (no WHERE needed)
BEGIN;
SET LOCAL pgdog.sharding_key = 'ID';   -- or SET LOCAL pgdog.shard = 0;
INSERT INTO orders (region, customer_id, amount) VALUES ('ID', 123, 99.99);
SELECT * FROM orders;                  -- only sees ID data
COMMIT;

-- Test 2: Same with SG
BEGIN;
SET LOCAL pgdog.sharding_key = 'SG';
INSERT INTO orders (region, customer_id, amount) VALUES ('SG', 456, 199.99);
SELECT * FROM orders;
COMMIT;

-- Test 3: Automatic routing with WHERE (PgDog parses it)
SELECT * FROM orders WHERE region = 'ID';