import { touchDevice } from "./sync.ts";
import type {
  CancelRelayJobRequest,
  ClaimRelayJobsRequest,
  CompleteRelayJobRequest,
  D1DatabaseLike,
  EnqueueRelayJobRequest,
  MultipleRelayJobsResponse,
  ProgressRelayJobRequest,
  RelayJob,
  RelayJobRow,
  RelayJobStatus,
  SingleRelayJobResponse,
} from "./types.ts";
import { HttpError } from "./validation.ts";

const SELECT_JOB_COLUMNS = `
  id,
  conversation_id,
  bot_id,
  source_device_id,
  host_device_id,
  status,
  prompt,
  encrypted,
  progress_text,
  response_text,
  error_message,
  model_used,
  tool_call_count,
  created_at,
  updated_at,
  claimed_at,
  lease_expires_at,
  completed_at
`;

function rowToRelayJob(row: RelayJobRow): RelayJob {
  return {
    id: row.id,
    conversationId: row.conversation_id,
    botId: row.bot_id,
    sourceDeviceId: row.source_device_id,
    hostDeviceId: row.host_device_id ?? null,
    status: row.status,
    prompt: row.prompt,
    encrypted: Boolean(row.encrypted),
    progressText: row.progress_text ?? "",
    responseText: row.response_text ?? null,
    errorMessage: row.error_message ?? null,
    modelUsed: row.model_used ?? null,
    toolCallCount: Number(row.tool_call_count) || 0,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    claimedAt: row.claimed_at ?? null,
    leaseExpiresAt: row.lease_expires_at ?? null,
    completedAt: row.completed_at ?? null,
  };
}

function addSecondsIso(now: Date, seconds: number): string {
  return new Date(now.getTime() + seconds * 1000).toISOString();
}

function normalizeJobId(jobId: string): string {
  return jobId.trim().toLowerCase();
}

async function fetchRelayJobRow(
  db: D1DatabaseLike,
  jobId: string,
): Promise<RelayJobRow | null> {
  return db
    .prepare(`SELECT ${SELECT_JOB_COLUMNS} FROM relay_jobs WHERE id = ?`)
    .bind(normalizeJobId(jobId))
    .first<RelayJobRow>();
}

export async function enqueueRelayJob(
  db: D1DatabaseLike,
  req: EnqueueRelayJobRequest,
  now: Date,
): Promise<SingleRelayJobResponse> {
  const nowIso = now.toISOString();
  await touchDevice(db, req.sourceDeviceId, nowIso);

  const id = (req.id ?? crypto.randomUUID()).toLowerCase();
  const existing = await fetchRelayJobRow(db, id);
  if (existing) {
    throw new HttpError(
      409,
      "JOB_ALREADY_EXISTS",
      `Relay job '${id}' already exists`,
    );
  }

  const inserted = await db
    .prepare(
      `INSERT INTO relay_jobs (
         id, conversation_id, bot_id, source_device_id, host_device_id,
         status, prompt, encrypted, progress_text, response_text,
         error_message, model_used, tool_call_count,
         created_at, updated_at, claimed_at, lease_expires_at, completed_at
       )
       VALUES (?, ?, ?, ?, NULL, 'queued', ?, ?, '', NULL, NULL, NULL, 0, ?, ?, NULL, NULL, NULL)
       RETURNING ${SELECT_JOB_COLUMNS}`,
    )
    .bind(
      id,
      req.conversationId,
      req.botId,
      req.sourceDeviceId,
      req.prompt,
      req.encrypted ? 1 : 0,
      nowIso,
      nowIso,
    )
    .first<RelayJobRow>();

  if (!inserted) {
    throw new HttpError(500, "INTERNAL_ERROR", "Failed to enqueue relay job");
  }

  return {
    job: rowToRelayJob(inserted),
    serverTime: nowIso,
  };
}

/**
 * Atomically claims up to `maxJobs` queued jobs or jobs with expired leases
 * (`status IN ('claimed', 'running') AND lease_expires_at < now`), ordered `created_at ASC`.
 */
export async function claimRelayJobs(
  db: D1DatabaseLike,
  req: ClaimRelayJobsRequest,
  now: Date,
): Promise<MultipleRelayJobsResponse> {
  const nowIso = now.toISOString();
  const leaseExpiresAt = addSecondsIso(now, req.leaseSeconds);

  await touchDevice(db, req.hostDeviceId, nowIso);

  const candidates = await db
    .prepare(
      `SELECT id
       FROM relay_jobs
       WHERE status = 'queued'
          OR (status IN ('claimed', 'running') AND lease_expires_at IS NOT NULL AND lease_expires_at < ?)
       ORDER BY created_at ASC, id ASC
       LIMIT ?`,
    )
    .bind(nowIso, req.maxJobs)
    .all<{ id: string }>();

  const claimedJobs: RelayJob[] = [];

  for (const candidate of candidates.results) {
    const claimed = await db
      .prepare(
        `UPDATE relay_jobs
         SET status = 'claimed',
             host_device_id = ?,
             claimed_at = ?,
             lease_expires_at = ?,
             updated_at = ?,
             error_message = NULL
         WHERE id = ?
           AND (
             status = 'queued'
             OR (status IN ('claimed', 'running') AND lease_expires_at IS NOT NULL AND lease_expires_at < ?)
           )
         RETURNING ${SELECT_JOB_COLUMNS}`,
      )
      .bind(
        req.hostDeviceId,
        nowIso,
        leaseExpiresAt,
        nowIso,
        candidate.id,
        nowIso,
      )
      .first<RelayJobRow>();

    if (claimed) {
      claimedJobs.push(rowToRelayJob(claimed));
    }
  }

  return {
    jobs: claimedJobs,
    serverTime: nowIso,
  };
}

export async function updateRelayJobProgress(
  db: D1DatabaseLike,
  rawJobId: string,
  req: ProgressRelayJobRequest,
  now: Date,
): Promise<SingleRelayJobResponse> {
  const jobId = normalizeJobId(rawJobId);
  const nowIso = now.toISOString();
  const leaseExpiresAt = addSecondsIso(now, req.leaseSeconds);

  await touchDevice(db, req.hostDeviceId, nowIso);

  const existing = await fetchRelayJobRow(db, jobId);
  if (!existing) {
    throw new HttpError(404, "NOT_FOUND", `Relay job '${jobId}' not found`);
  }

  if (existing.status === "cancelled") {
    throw new HttpError(
      409,
      "JOB_CANCELLED",
      `Relay job '${jobId}' was cancelled`,
    );
  }
  if (existing.status === "completed" || existing.status === "failed") {
    throw new HttpError(
      409,
      "JOB_ALREADY_TERMINAL",
      `Relay job '${jobId}' is already ${existing.status}`,
    );
  }
  if (
    existing.status === "queued" ||
    existing.host_device_id !== req.hostDeviceId
  ) {
    throw new HttpError(
      409,
      "JOB_OWNED_BY_OTHER_HOST",
      `Relay job '${jobId}' is not currently claimed by host '${req.hostDeviceId}'`,
    );
  }

  const nextToolCallCount =
    req.toolCallCount !== undefined
      ? req.toolCallCount
      : existing.tool_call_count;

  const updated = await db
    .prepare(
      `UPDATE relay_jobs
       SET status = 'running',
           progress_text = ?,
           tool_call_count = ?,
           lease_expires_at = ?,
           updated_at = ?
       WHERE id = ?
         AND host_device_id = ?
         AND status IN ('claimed', 'running')
       RETURNING ${SELECT_JOB_COLUMNS}`,
    )
    .bind(
      req.progressText,
      nextToolCallCount,
      leaseExpiresAt,
      nowIso,
      jobId,
      req.hostDeviceId,
    )
    .first<RelayJobRow>();

  if (!updated) {
    throw new HttpError(
      409,
      "JOB_STATE_CONFLICT",
      `Relay job '${jobId}' state changed before progress update could be applied`,
    );
  }

  return {
    job: rowToRelayJob(updated),
    serverTime: nowIso,
  };
}

export async function completeRelayJob(
  db: D1DatabaseLike,
  rawJobId: string,
  req: CompleteRelayJobRequest,
  now: Date,
): Promise<SingleRelayJobResponse> {
  const jobId = normalizeJobId(rawJobId);
  const nowIso = now.toISOString();

  await touchDevice(db, req.hostDeviceId, nowIso);

  const existing = await fetchRelayJobRow(db, jobId);
  if (!existing) {
    throw new HttpError(404, "NOT_FOUND", `Relay job '${jobId}' not found`);
  }

  if (existing.status === "cancelled") {
    throw new HttpError(
      409,
      "JOB_CANCELLED",
      `Relay job '${jobId}' was cancelled`,
    );
  }
  if (existing.status === "completed" || existing.status === "failed") {
    throw new HttpError(
      409,
      "JOB_ALREADY_TERMINAL",
      `Relay job '${jobId}' is already ${existing.status}`,
    );
  }
  if (
    existing.status === "queued" ||
    existing.host_device_id !== req.hostDeviceId
  ) {
    throw new HttpError(
      409,
      "JOB_OWNED_BY_OTHER_HOST",
      `Relay job '${jobId}' is not currently claimed by host '${req.hostDeviceId}'`,
    );
  }

  const nextToolCallCount =
    req.toolCallCount !== undefined
      ? req.toolCallCount
      : existing.tool_call_count;
  const nextEncrypted =
    req.encrypted !== undefined ? (req.encrypted ? 1 : 0) : existing.encrypted;

  const updated = await db
    .prepare(
      `UPDATE relay_jobs
       SET status = ?,
           response_text = ?,
           error_message = ?,
           model_used = ?,
           tool_call_count = ?,
           encrypted = ?,
           lease_expires_at = NULL,
           completed_at = ?,
           updated_at = ?
       WHERE id = ?
         AND host_device_id = ?
         AND status IN ('claimed', 'running')
       RETURNING ${SELECT_JOB_COLUMNS}`,
    )
    .bind(
      req.status,
      req.responseText,
      req.errorMessage,
      req.modelUsed,
      nextToolCallCount,
      nextEncrypted,
      nowIso,
      nowIso,
      jobId,
      req.hostDeviceId,
    )
    .first<RelayJobRow>();

  if (!updated) {
    throw new HttpError(
      409,
      "JOB_STATE_CONFLICT",
      `Relay job '${jobId}' state changed before completion could be applied`,
    );
  }

  return {
    job: rowToRelayJob(updated),
    serverTime: nowIso,
  };
}

export async function cancelRelayJob(
  db: D1DatabaseLike,
  rawJobId: string,
  req: CancelRelayJobRequest,
  now: Date,
): Promise<SingleRelayJobResponse> {
  const jobId = normalizeJobId(rawJobId);
  const nowIso = now.toISOString();

  await touchDevice(db, req.deviceId, nowIso);

  const existing = await fetchRelayJobRow(db, jobId);
  if (!existing) {
    throw new HttpError(404, "NOT_FOUND", `Relay job '${jobId}' not found`);
  }

  if (existing.status === "cancelled") {
    return {
      job: rowToRelayJob(existing),
      serverTime: nowIso,
    };
  }

  if (existing.status === "completed" || existing.status === "failed") {
    throw new HttpError(
      409,
      "JOB_ALREADY_TERMINAL",
      `Cannot cancel relay job '${jobId}' because it is already ${existing.status}`,
    );
  }

  const updated = await db
    .prepare(
      `UPDATE relay_jobs
       SET status = 'cancelled',
           lease_expires_at = NULL,
           completed_at = ?,
           updated_at = ?
       WHERE id = ?
         AND status IN ('queued', 'claimed', 'running')
       RETURNING ${SELECT_JOB_COLUMNS}`,
    )
    .bind(nowIso, nowIso, jobId)
    .first<RelayJobRow>();

  if (!updated) {
    throw new HttpError(
      409,
      "JOB_STATE_CONFLICT",
      `Relay job '${jobId}' state changed before cancellation could be applied`,
    );
  }

  return {
    job: rowToRelayJob(updated),
    serverTime: nowIso,
  };
}

export async function getRelayJob(
  db: D1DatabaseLike,
  jobId: string,
  now: Date,
): Promise<SingleRelayJobResponse> {
  const row = await fetchRelayJobRow(db, jobId);
  if (!row) {
    throw new HttpError(404, "NOT_FOUND", `Relay job '${jobId}' not found`);
  }
  return {
    job: rowToRelayJob(row),
    serverTime: now.toISOString(),
  };
}

export async function listRelayJobs(
  db: D1DatabaseLike,
  status: RelayJobStatus | null,
  limit: number,
  now: Date,
): Promise<MultipleRelayJobsResponse> {
  const rows = status
    ? await db
        .prepare(
          `SELECT ${SELECT_JOB_COLUMNS}
           FROM relay_jobs
           WHERE status = ?
           ORDER BY created_at DESC, id DESC
           LIMIT ?`,
        )
        .bind(status, limit)
        .all<RelayJobRow>()
    : await db
        .prepare(
          `SELECT ${SELECT_JOB_COLUMNS}
           FROM relay_jobs
           ORDER BY created_at DESC, id DESC
           LIMIT ?`,
        )
        .bind(limit)
        .all<RelayJobRow>();

  return {
    jobs: rows.results.map(rowToRelayJob),
    serverTime: now.toISOString(),
  };
}
