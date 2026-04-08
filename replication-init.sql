-- Only runs on primaries
CREATE ROLE replicator WITH REPLICATION PASSWORD 'postgres' LOGIN;

-- Allow the default postgres user to replicate too (easier for demo)
ALTER USER postgres WITH PASSWORD 'postgres';