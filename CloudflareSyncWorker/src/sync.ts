import {
  VALID_ENTITY_KINDS,
  type D1DatabaseLike,
  type EntityCounts,
  type SyncChange,
  type SyncEntityRow,
  type SyncPullRequest,
  type SyncPullResponse,
  type SyncPushRequest,
  type SyncPushResponse,
  type SyncStatusResponse,
} from "./types.ts";

function rowToSyncChange(row: SyncEntityRow): SyncChange {
  return {
    id: row.id,
    kind: row.kind,
    updatedAt: row.updated_at,
    deleted: Boolean(row.deleted),
    deviceId: row.device_id,
    payload: row.payload,
    encrypted: Boolean(row.encrypted),
  };
}

export async function touchDevice(
  db: D1DatabaseLike,
  deviceId: string,
  nowIso: string,
): Promise<void> {
  await db
    .prepare(
      `INSERT INTO devices (device_id, first_seen, last_seen)
       VALUES (?, ?, ?)
       ON CONFLICT(device_id) DO UPDATE SET last_seen = excluded.last_seen`,
    )
    .bind(deviceId, nowIso, nowIso)
    .run();
}

export async function getSyncStatus(
  db: D1DatabaseLike,
  nowIso: string,
): Promise<SyncStatusResponse> {
  const deviceRow = await db
    .prepare(`SELECT COUNT(*) AS count FROM devices`)
    .first<{ count: number }>();

  const kindRows = await db
    .prepare(
      `SELECT kind, COUNT(*) AS count
       FROM sync_entities
       WHERE deleted = 0
       GROUP BY kind`,
    )
    .all<{ kind: string; count: number }>();

  const queuedJobRow = await db
    .prepare(`SELECT COUNT(*) AS count FROM relay_jobs WHERE status = 'queued'`)
    .first<{ count: number }>();

  const entityCounts: EntityCounts = {
    settings: 0,
    conversation: 0,
    scheduled_task: 0,
    scheduled_run: 0,
    memory_doc: 0,
    todo_item: 0,
  };

  for (const row of kindRows.results) {
    if ((VALID_ENTITY_KINDS as readonly string[]).includes(row.kind)) {
      entityCounts[row.kind as keyof EntityCounts] = Number(row.count) || 0;
    }
  }

  return {
    ok: true,
    deviceCount: Number(deviceRow?.count) || 0,
    entityCounts,
    queuedJobCount: Number(queuedJobRow?.count) || 0,
    serverTime: nowIso,
  };
}

export async function pullSyncChanges(
  db: D1DatabaseLike,
  req: SyncPullRequest,
  nowIso: string,
): Promise<SyncPullResponse> {
  await touchDevice(db, req.deviceId, nowIso);

  const queryResult = req.since
    ? await db
        .prepare(
          `SELECT kind, id, updated_at, deleted, device_id, payload, encrypted
           FROM sync_entities
           WHERE updated_at > ?
           ORDER BY updated_at ASC, kind ASC, id ASC`,
        )
        .bind(req.since)
        .all<SyncEntityRow>()
    : await db
        .prepare(
          `SELECT kind, id, updated_at, deleted, device_id, payload, encrypted
           FROM sync_entities
           ORDER BY updated_at ASC, kind ASC, id ASC`,
        )
        .all<SyncEntityRow>();

  return {
    serverTime: nowIso,
    changes: queryResult.results.map(rowToSyncChange),
  };
}

/**
 * Applies incoming changes using Last-Write-Wins (LWW) on `(kind, id)`:
 * - If an existing row has `updated_at > incoming.updatedAt`, reject the overwrite
 *   and return the winning server row in `conflicts`.
 * - Otherwise upsert the row and include `incoming.id` in `accepted`.
 */
export async function pushSyncChanges(
  db: D1DatabaseLike,
  req: SyncPushRequest,
  nowIso: string,
): Promise<SyncPushResponse> {
  await touchDevice(db, req.deviceId, nowIso);

  const accepted: string[] = [];
  const conflicts: SyncChange[] = [];

  for (const change of req.changes) {
    const existing = await db
      .prepare(
        `SELECT kind, id, updated_at, deleted, device_id, payload, encrypted
         FROM sync_entities
         WHERE kind = ? AND id = ?`,
      )
      .bind(change.kind, change.id)
      .first<SyncEntityRow>();

    if (existing && existing.updated_at > change.updatedAt) {
      conflicts.push(rowToSyncChange(existing));
      continue;
    }

    await db
      .prepare(
        `INSERT INTO sync_entities (
           kind, id, updated_at, deleted, device_id, payload, encrypted, created_at, server_updated_at
         )
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(kind, id) DO UPDATE SET
           updated_at = excluded.updated_at,
           deleted = excluded.deleted,
           device_id = excluded.device_id,
           payload = excluded.payload,
           encrypted = excluded.encrypted,
           server_updated_at = excluded.server_updated_at`,
      )
      .bind(
        change.kind,
        change.id,
        change.updatedAt,
        change.deleted ? 1 : 0,
        change.deviceId,
        change.payload,
        change.encrypted ? 1 : 0,
        nowIso,
        nowIso,
      )
      .run();

    accepted.push(change.id);
  }

  return {
    serverTime: nowIso,
    accepted,
    conflicts,
  };
}
