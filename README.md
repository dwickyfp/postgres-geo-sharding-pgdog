# PostgreSQL Geo-Sharding + HA Failover with PgDog

**Multi-Region Data Residency · High Availability · Read Scaling**

A production-ready reference implementation of **PostgreSQL geo-sharding** using [PgDog](https://github.com/pgdogdev/pgdog) as an intelligent proxy layer. Data is automatically routed to and stored in the correct geographic region (e.g. Indonesia or Singapore), satisfying data sovereignty laws such as Indonesia's **PDP Law** and the EU's **GDPR**.

Each region operates its own independent HA cluster: **1 primary (writes) + 2 hot standbys (reads)** with physical streaming replication — all wired up with a single Docker Compose command.

---

## Table of Contents

- [Features](#features)
- [Architecture](#architecture)
- [Port Map](#port-map)
- [Project Structure](#project-structure)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Usage](#usage)
  - [Connect via PgDog](#1-connect-via-pgdog)
  - [Route Queries by Region](#2-route-queries-by-region)
  - [Automatic Routing via WHERE](#3-automatic-routing-via-where-clause)
- [HA Failover Testing](#ha-failover-testing)
- [Adding More Regions](#adding-more-regions)
- [How PgDog Routing Works](#how-pgdog-routing-works)
- [Tech Stack](#tech-stack)
- [Why This Setup](#why-this-setup)

---

## Features

| Feature | Detail |
|---|---|
| Geo-sharding by `region` column | Data never leaves its assigned region |
| Strict read/write splitting | Writes go to primary, reads load-balanced across replicas |
| High Availability per region | 1 primary + 2 hot standbys (streaming replication) |
| Automatic failover-ready | Manual promotion with PgDog detection, no config reload needed |
| Zero app code changes | Only change the connection string to point at PgDog |
| Data residency compliance | Satisfies PDP Law (Indonesia), GDPR, and similar regulations |
| Local dev & CI-ready | Fully self-contained via Docker Compose |

---

## Architecture

```
Application / DBeaver / psql
          │
          ▼
   ┌─────────────┐
   │  PgDog      │  ← Transaction-mode pooler + shard router (port 6432)
   │  port 6432  │    Parses SQL, inspects sharding key, load-balances reads
   └──────┬──────┘
          │
   ┌──────┴──────────────────────────────────┐
   │                                         │
   ▼                                         ▼
┌──────────────────────┐        ┌──────────────────────┐
│  Indonesia  (Shard 0)│        │  Singapore  (Shard 1)│
├──────────────────────┤        ├──────────────────────┤
│ postgres-id-primary  │        │ postgres-sg-primary  │
│   (port 9871)        │        │   (port 9874)        │
│ ← writes only        │        │ ← writes only        │
├──────────────────────┤        ├──────────────────────┤
│ postgres-id-replica1 │        │ postgres-sg-replica1 │
│   (port 9872)        │        │   (port 9875)        │
│ postgres-id-replica2 │        │ postgres-sg-replica2 │
│   (port 9873)        │        │   (port 9876)        │
│ ← reads, load-bal.  │        │ ← reads, load-bal.  │
└──────────────────────┘        └──────────────────────┘
        ▲  streaming replication         ▲  streaming replication
        └── primary → replica1/2        └── primary → replica1/2
```

Sharding key: the `region` column (`VARCHAR(2)`).  
PgDog maps `region = 'ID'` → Shard 0, `region = 'SG'` → Shard 1.

---

## Port Map

| Container | Role | Host Port |
|---|---|---|
| `postgres-id-primary` | Indonesia primary (writes) | `9871` |
| `postgres-id-replica1` | Indonesia replica 1 (reads) | `9872` |
| `postgres-id-replica2` | Indonesia replica 2 (reads) | `9873` |
| `postgres-sg-primary` | Singapore primary (writes) | `9874` |
| `postgres-sg-replica1` | Singapore replica 1 (reads) | `9875` |
| `postgres-sg-replica2` | Singapore replica 2 (reads) | `9876` |
| `pgdog` | Proxy / router | `6432` |

---

## Project Structure

```
geo-pg-horizontal/
├── docker-compose.yml        # 6 PostgreSQL nodes + PgDog service definitions
├── pgdog.toml                # PgDog: shard routing, pool config, DB roles
├── users.toml                # PgDog: user authentication config
├── pg_hba.conf               # PostgreSQL: replication authentication rules
├── replica-entrypoint.sh     # Entrypoint script: pg_basebackup + start replica
├── replication-init.sql      # SQL run on primaries: replicator role setup
├── query.sql                 # Sample queries: schema creation + routing tests
└── README.md
```

### Key files explained

**`pgdog.toml`** — Central routing config. Defines the sharding column (`region`), maps values to shards, and assigns each PostgreSQL node a `role = "primary"` or `role = "replica"`. PgDog uses this to know where to send every query.

**`replica-entrypoint.sh`** — On startup, each replica container wipes its data directory and runs `pg_basebackup` against its primary. This guarantees a clean physical copy before streaming replication begins.

**`pg_hba.conf`** — Mounted into each primary container. Permits `replication` connections from `all` hosts (appropriate for a Docker network; restrict in production).

---

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/) and Docker Compose v2
- `psql` CLI or [DBeaver](https://dbeaver.io/) for running queries
- Basic familiarity with PostgreSQL

---

## Quick Start

```bash
git clone <your-repo>
cd geo-pg-horizontal

# Start all 6 PostgreSQL nodes + PgDog
docker compose up -d --force-recreate
```

Wait **60–90 seconds** for the replicas to complete `pg_basebackup` and establish streaming replication before running queries.

You can verify replication is active by checking replica lag:

```bash
# Check replication status on Indonesia primary
psql -h localhost -p 9871 -U postgres -d prod \
  -c "SELECT client_addr, state, sent_lsn, write_lsn, replay_lsn FROM pg_stat_replication;"
```

---

## Usage

### 1. Connect via PgDog

All application traffic should go through PgDog on port `6432`. PgDog handles shard routing transparently.

```bash
psql -h localhost -p 6432 -U postgres -d prod
```

You can also connect directly to individual nodes for debugging (see [Port Map](#port-map)).

### 2. Create the Schema

Run this once through PgDog — it will broadcast DDL to all shards:

```sql
CREATE TABLE IF NOT EXISTS orders (
    id          SERIAL PRIMARY KEY,
    region      VARCHAR(2) NOT NULL,
    customer_id BIGINT,
    amount      NUMERIC(10, 2),
    created_at  TIMESTAMPTZ DEFAULT NOW()
);
```

### 3. Route Queries by Region

Use `SET LOCAL pgdog.sharding_key` inside a transaction to pin all queries in that transaction to the correct shard:

```sql
-- Insert into Indonesia shard
BEGIN;
SET LOCAL pgdog.sharding_key = 'ID';
INSERT INTO orders (region, customer_id, amount) VALUES ('ID', 101, 49.99);
INSERT INTO orders (region, customer_id, amount) VALUES ('ID', 102, 199.00);
SELECT * FROM orders;   -- returns only ID rows (shard 0)
COMMIT;

-- Insert into Singapore shard
BEGIN;
SET LOCAL pgdog.sharding_key = 'SG';
INSERT INTO orders (region, customer_id, amount) VALUES ('SG', 201, 299.99);
SELECT * FROM orders;   -- returns only SG rows (shard 1)
COMMIT;
```

PgDog automatically:
- Sends `INSERT`/`UPDATE`/`DELETE` to the **primary** of that shard
- Load-balances `SELECT` across the **two replicas** of that shard

### 4. Automatic Routing via WHERE Clause

PgDog parses SQL and can infer the shard from a `WHERE region = '...'` predicate without requiring a `SET`:

```sql
-- PgDog routes this to shard 0 automatically
SELECT * FROM orders WHERE region = 'ID';

-- PgDog routes this to shard 1 automatically
SELECT * FROM orders WHERE region = 'SG';
```

---

## HA Failover Testing

Each region is independent — a primary failure in one region does not affect the other.

### Simulate a Primary Failure (Indonesia)

```bash
# 1. Kill the Indonesia primary
docker stop postgres-id-primary

# 2. Promote replica 1 to new primary
psql -h localhost -p 9872 -U postgres -d prod -c "SELECT pg_promote();"

# 3. Verify writes still work through PgDog
psql -h localhost -p 6432 -U postgres -d prod <<EOF
BEGIN;
SET LOCAL pgdog.sharding_key = 'ID';
INSERT INTO orders (region, customer_id, amount) VALUES ('ID', 999, 999.99);
COMMIT;
EOF
```

PgDog detects the topology change and routes to the promoted replica without a config reload or restart.

### Fail Back (Restore Old Primary)

```bash
# Restart the old primary container (it starts as a standalone node)
docker start postgres-id-primary

# At this point you can either:
# a) Re-join it as a replica by re-running pg_basebackup against the new primary
# b) Promote it back if you want to restore the original layout
```

> **Note:** In a real production environment, pair this setup with Patroni or repmgr for fully automated failover. PgDog handles routing; it does not manage promotion.

---

## Adding More Regions

To add a new region (e.g. Malaysia `MY`):

**1. Add nodes in `docker-compose.yml`:**

```yaml
postgres-my-primary:
  image: postgres:16
  container_name: postgres-my-primary
  environment:
    POSTGRES_DB: prod
    POSTGRES_USER: postgres
    POSTGRES_PASSWORD: postgres
  volumes:
    - postgres-my-primary-data:/var/lib/postgresql/data
    - ./pg_hba.conf:/var/lib/postgresql/data/pg_hba.conf
  ports:
    - "9877:5432"
  command: postgres -c wal_level=replica -c max_wal_senders=10 -c max_replication_slots=10 -c hot_standby=on -c listen_addresses='*'

postgres-my-replica1:
  image: postgres:16
  container_name: postgres-my-replica1
  environment:
    PRIMARY_HOST: postgres-my-primary
    POSTGRES_USER: postgres
    POSTGRES_PASSWORD: postgres
  volumes:
    - postgres-my-replica1-data:/var/lib/postgresql/data
    - ./replica-entrypoint.sh:/docker-entrypoint.sh
  ports:
    - "9878:5432"
  command: bash /docker-entrypoint.sh
  depends_on:
    postgres-my-primary:
      condition: service_healthy
```

**2. Add shard mapping in `pgdog.toml`:**

```toml
[[sharded_mappings]]
database = "prod"
column = "region"
kind = "list"
values = ["MY"]
shard = 2

[[databases]]
name = "prod"
host = "postgres-my-primary"
port = 5432
shard = 2
role = "primary"

[[databases]]
name = "prod"
host = "postgres-my-replica1"
port = 5432
shard = 2
role = "replica"
```

**3. Recreate the stack:**

```bash
docker compose up -d --force-recreate
```

---

## How PgDog Routing Works

PgDog operates in **transaction pooling mode** and intercepts every query before it reaches PostgreSQL.

1. **Shard resolution** — PgDog inspects the sharding column (`region`) in:
   - `SET LOCAL pgdog.sharding_key = '...'` (explicit override)
   - `WHERE region = '...'` predicates (automatic SQL parse)
2. **Role selection** — For write statements (`INSERT`, `UPDATE`, `DELETE`, `BEGIN` with writes), PgDog picks the shard's `role = "primary"` node. For read-only queries, it round-robins across `role = "replica"` nodes.
3. **Connection pooling** — `default_pool_size = 20` server connections per database/user pair are maintained. The minimum idle size is `min_pool_size = 2`.
4. **Cross-shard queries** — `cross_shard_disabled = false` in `pgdog.toml` means queries without a resolvable shard key are broadcast to all shards and results merged. Set to `true` in strict compliance environments.

---

## Tech Stack

| Component | Version | Role |
|---|---|---|
| PostgreSQL | 16 | Database engine, streaming replication |
| PgDog | latest (`ghcr.io/pgdogdev/pgdog:main`) | Shard-aware proxy, connection pooler |
| Docker Compose | v2 | Local orchestration |

---

## Why This Setup

| Goal | How it's addressed |
|---|---|
| **Data residency compliance** | `region` column determines which shard (country) stores the row — data never crosses borders |
| **Read scalability** | Each region has 2 read replicas; PgDog load-balances reads automatically |
| **Write availability** | Dedicated primary per region; failover via `pg_promote()` on a standby |
| **Operational simplicity** | One connection string (`localhost:6432`), no application changes needed |
| **Developer ergonomics** | Entire multi-region cluster runs locally with `docker compose up` |
