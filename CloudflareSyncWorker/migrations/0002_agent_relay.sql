-- Emerald Sync Worker D1 Schema
-- Migration: 0002_agent_relay.sql
--
-- 1. Expands sync_entities.kind CHECK constraint to support 'memory_doc' and 'todo_item'.
-- 2. Adds relay_jobs table for the Event Inbox / Outbox Relay Queue (iPhone <-> Cloudflare D1 <-> Mac mini Host).
-- Note: Cloudflare D1 executes each migration file atomically; do not include explicit BEGIN/COMMIT statements.

CREATE TABLE sync_entities_v2 (
  kind TEXT NOT NULL CHECK (kind IN ('settings', 'conversation', 'scheduled_task', 'scheduled_run', 'memory_doc', 'todo_item')),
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

INSERT INTO sync_entities_v2 (kind, id, updated_at, deleted, device_id, payload, encrypted, created_at, server_updated_at)
SELECT kind, id, updated_at, deleted, device_id, payload, encrypted, created_at, server_updated_at
FROM sync_entities;

DROP TABLE sync_entities;
ALTER TABLE sync_entities_v2 RENAME TO sync_entities;

CREATE INDEX IF NOT EXISTS idx_sync_entities_updated_at
  ON sync_entities (updated_at ASC, kind, id);

CREATE INDEX IF NOT EXISTS idx_sync_entities_kind_id
  ON sync_entities (kind, id);

CREATE INDEX IF NOT EXISTS idx_sync_entities_kind_deleted
  ON sync_entities (kind, deleted);

-- Event Inbox / Outbox Relay Queue
CREATE TABLE IF NOT EXISTS relay_jobs (
  id TEXT PRIMARY KEY,
  conversation_id TEXT NOT NULL,
  bot_id TEXT NOT NULL,
  source_device_id TEXT NOT NULL,
  host_device_id TEXT,
  status TEXT NOT NULL CHECK (status IN ('queued', 'claimed', 'running', 'completed', 'failed', 'cancelled')),
  prompt TEXT NOT NULL,
  encrypted INTEGER NOT NULL DEFAULT 0 CHECK (encrypted IN (0, 1)),
  progress_text TEXT NOT NULL DEFAULT '',
  response_text TEXT,
  error_message TEXT,
  model_used TEXT,
  tool_call_count INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  claimed_at TEXT,
  lease_expires_at TEXT,
  completed_at TEXT
);

-- Supports FIFO claiming of queued jobs
CREATE INDEX IF NOT EXISTS idx_relay_jobs_status_created
  ON relay_jobs (status, created_at ASC, id ASC);

-- Supports reclaiming expired leases for claimed/running jobs
CREATE INDEX IF NOT EXISTS idx_relay_jobs_status_lease
  ON relay_jobs (status, lease_expires_at ASC);

-- Supports listing recent relay jobs newest-first
CREATE INDEX IF NOT EXISTS idx_relay_jobs_created_desc
  ON relay_jobs (created_at DESC, id DESC);
