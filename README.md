# PostgreSQL Geo-Sharding + HA Failover with PgDog

**Multi-Region Data Residency + High Availability + Read Scaling**

A production-ready example of **PostgreSQL geo-sharding** using **PgDog** as intelligent proxy.  
Data is automatically routed and stored in the correct geographic region (e.g. Indonesia or Singapore) to satisfy data sovereignty laws (PDP Law, GDPR, etc.).

Each region runs its own HA cluster: **1 primary (writes) + 2 replicas (reads only)** with real streaming replication.

---

## Features

- **Geo-sharding by `region` column** (data never leaves its region)
- **Strict read/write splitting** per region
- **High Availability** with 1 primary + 2 replicas per region
- **Streaming replication** (automatic schema + data sync)
- **Automatic failover ready** (manual promotion with PgDog detection)
- **Zero application code changes** – only change connection string to PgDog
- **Docker Compose** ready for local development & testing
- Compliant with data residency requirements

---

## Architecture
Application / DBeaver
↓
PgDog (port 6432)
↓
┌─────────────────────┐     ┌─────────────────────┐
│   Indonesia (ID)    │     │   Singapore (SG)    │
│ Shard 0             │     │ Shard 1             │
├─────────────────────┤     ├─────────────────────┤
│ Primary (writes)    │     │ Primary (writes)    │
│ Replica 1 (reads)   │     │ Replica 1 (reads)   │
│ Replica 2 (reads)   │     │ Replica 2 (reads)   │
└─────────────────────┘     └─────────────────────┘
↑                           ↑
Streaming Replication       Streaming Replication


---

## Prerequisites

- Docker & Docker Compose
- `psql` or DBeaver (optional)
- Basic knowledge of PostgreSQL

---

## Quick Start

```bash
git clone <your-repo>
cd <your-repo>

# Start everything (6 Postgres nodes + PgDog)
docker compose up -d --force-recreate
```

# Wait 60-90 seconds for replication to initialize
PgDog is now listening on localhost:6432.

# Usage
## 1. Connect through PgDog
```bash
psql -h localhost -p 6432 -U postgres -d prod
```
## 2. Route queries to a region
```sql
-- Set region for the current transaction
BEGIN;
SET LOCAL pgdog.sharding_key = 'ID';   -- or 'SG'

-- All queries below will go to the correct region
INSERT INTO orders (region, customer_id, amount) VALUES ('ID', 123, 99.99);
SELECT * FROM orders;
COMMIT;
```

PgDog automatically:

Sends writes to the primary node of that region
Load-balances reads across the two replicas

---
# Failover per Region (HA Test)
## Indonesia Example
```bash
# 1. Simulate primary crash
docker stop postgres-id-primary

# 2. Promote one replica to new primary
psql -h localhost -p 9872 -U postgres -d prod -c "SELECT pg_promote();"

# 3. Test write through PgDog (should still work)
psql -h localhost -p 6432 -U postgres -d prod <<EOF
BEGIN;
SET LOCAL pgdog.sharding_key = 'ID';
INSERT INTO orders (region, customer_id, amount) VALUES ('ID', 999, 999.99);
COMMIT;
EOF
```

PgDog continues to route correctly without config changes.
To fail back, start the old primary again and promote it when ready.

# Project Structure
```bash
├── docker-compose.yml          # 6 Postgres nodes + PgDog
├── pgdog.toml                  # sharding + HA config
├── users.toml                  # PgDog authentication
├── replica-entrypoint.sh       # streaming replication setup
├── pg_hba.conf                 # replication permissions
└── README.md
```

## Adding More Regions / Tenants

Add new services in docker-compose.yml (primary + 2 replicas)
Add new [[sharded_mappings]] block in pgdog.toml
Add corresponding [[databases]] blocks with role = "primary" / role = "replica"

Example for a new region MY:
```toml
[[sharded_mappings]]
database = "prod"
column = "region"
kind = "list"
values = ["MY"]
shard = 2
```

# Tech Stack

1. PostgreSQL 16
2. PgDog (latest) – Rust-based sharding proxy
3. Docker Compose
4. Streaming replication + hot standbys

# Why This Setup?

1. Compliance-first: Data at rest stays in the correct country/region
2. Performance: Reads are scaled horizontally per region
3. Reliability: Each region has its own HA cluster
4. Simple: One connection string for the entire global application