-- Emerald Sync Worker D1 Schema
-- Migration: 0001_init.sql

CREATE TABLE IF NOT EXISTS sync_entities (
  kind TEXT NOT NULL CHECK (kind IN ('settings', 'conversation', 'scheduled_task', 'scheduled_run')),
  id TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
  device_id TEXT NOT NULL,
  payload TEXT NOT NULL,
  encrypted INTEGER NOT NULL DEFAULT 0 CHECK (encrypted IN (0, 1)),
  created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  server_updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
  PRIMARY KEY (kind, id)
);

-- Supports delta pull queries: WHERE updated_at > ? ORDER BY updated_at ASC
CREATE INDEX IF NOT EXISTS idx_sync_entities_updated_at
  ON sync_entities (updated_at ASC, kind, id);

-- Explicit composite lookup index on (kind, id)
CREATE INDEX IF NOT EXISTS idx_sync_entities_kind_id
  ON sync_entities (kind, id);

-- Supports active entity count aggregation in GET /v1/sync/status
CREATE INDEX IF NOT EXISTS idx_sync_entities_kind_deleted
  ON sync_entities (kind, deleted);

CREATE TABLE IF NOT EXISTS devices (
  device_id TEXT PRIMARY KEY,
  first_seen TEXT NOT NULL,
  last_seen TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_devices_last_seen
  ON devices (last_seen DESC);
