#!/bin/bash
set -e

echo "=== Forcing fresh replication for demo ==="
rm -rf /var/lib/postgresql/data/*

echo "Waiting for primary ($PRIMARY_HOST)..."
until pg_isready -h "$PRIMARY_HOST" -p 5432 -U postgres; do
  sleep 2
done

echo "=== Taking base backup from primary ==="
PGPASSWORD=postgres pg_basebackup \
  -h "$PRIMARY_HOST" \
  -p 5432 \
  -U postgres \
  -D /var/lib/postgresql/data \
  -Fp -Xs -P -R --wal-method=stream --no-sync

echo "=== Base backup completed ==="
echo "=== Starting replica ==="
exec docker-entrypoint.sh postgres