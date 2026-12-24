import {
  DEFAULT_CLAIM_MAX_JOBS,
  DEFAULT_LEASE_SECONDS,
  DEFAULT_LIST_JOBS_LIMIT,
  MAX_CHANGES_PER_PUSH,
  MAX_CLAIM_JOBS,
  MAX_LEASE_SECONDS,
  MAX_LIST_JOBS_LIMIT,
  MAX_PAYLOAD_BYTES,
  VALID_ENTITY_KINDS,
  VALID_RELAY_JOB_STATUSES,
  type CancelRelayJobRequest,
  type ClaimRelayJobsRequest,
  type CompleteRelayJobRequest,
  type EnqueueRelayJobRequest,
  type ProgressRelayJobRequest,
  type RelayJobStatus,
  type SyncChange,
  type SyncEntityKind,
  type SyncPullRequest,
  type SyncPushRequest,
} from "./types.ts";

const textEncoder = new TextEncoder();
const VALID_KIND_SET: ReadonlySet<string> = new Set(VALID_ENTITY_KINDS);
const VALID_JOB_STATUS_SET: ReadonlySet<string> = new Set(
  VALID_RELAY_JOB_STATUSES,
);

const ISO_8601_REGEX =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:?\d{2})$/;

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export class HttpError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string, message: string) {
    super(message);
    this.name = "HttpError";
    this.status = status;
    this.code = code;
  }
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function daysInMonth(year: number, month: number): number {
  return new Date(Date.UTC(year, month, 0)).getUTCDate();
}

/**
 * Validates an ISO-8601 timestamp with timezone and canonicalizes it to
 * fixed-width UTC `YYYY-MM-DDTHH:mm:ss.sssZ` so SQLite lexicographical ordering
 * matches exact chronological ordering.
 */
export function parseCanonicalIso8601(
  value: unknown,
  fieldName: string,
): string {
  if (typeof value !== "string") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be an ISO-8601 timestamp string`,
    );
  }

  const match = ISO_8601_REGEX.exec(value);
  if (!match) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be a valid ISO-8601 timestamp with timezone`,
    );
  }

  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);

  if (
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > daysInMonth(year, month) ||
    hour > 23 ||
    minute > 59 ||
    second > 59
  ) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} contains an invalid calendar date or time`,
    );
  }

  const ms = Date.parse(value);
  if (Number.isNaN(ms)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} could not be parsed as a valid timestamp`,
    );
  }

  return new Date(ms).toISOString();
}

function validateNonEmptyString(
  value: unknown,
  fieldName: string,
  maxLength: number,
): string {
  if (typeof value !== "string") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be a string`,
    );
  }
  if (value.trim().length === 0) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be a non-empty string`,
    );
  }
  if (value.length > maxLength) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} exceeds maximum length of ${maxLength} characters`,
    );
  }
  return value;
}

function validateUuid(value: unknown, fieldName: string): string {
  const str = validateNonEmptyString(value, fieldName, 128);
  if (!UUID_REGEX.test(str)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be a valid UUID string`,
    );
  }
  return str.toLowerCase();
}

function validatePayloadBytes(value: string, fieldName: string): string {
  const bytes = textEncoder.encode(value).byteLength;
  if (bytes > MAX_PAYLOAD_BYTES) {
    throw new HttpError(
      413,
      "PAYLOAD_TOO_LARGE",
      `${fieldName} exceeds maximum size of ${MAX_PAYLOAD_BYTES} bytes (got ${bytes} bytes)`,
    );
  }
  return value;
}

function validateOptionalNullableString(
  value: unknown,
  fieldName: string,
  maxBytes?: number,
): string | null {
  if (value === undefined || value === null) {
    return null;
  }
  if (typeof value !== "string") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be a string or null`,
    );
  }
  if (maxBytes !== undefined) {
    const bytes = textEncoder.encode(value).byteLength;
    if (bytes > maxBytes) {
      throw new HttpError(
        413,
        "PAYLOAD_TOO_LARGE",
        `${fieldName} exceeds maximum size of ${maxBytes} bytes (got ${bytes} bytes)`,
      );
    }
  }
  return value;
}

function validateBoundedInt(
  value: unknown,
  fieldName: string,
  defaultValue: number,
  min: number,
  max: number,
  clampMax = false,
): number {
  if (value === undefined || value === null) {
    return defaultValue;
  }
  if (typeof value !== "number" || !Number.isInteger(value)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be an integer`,
    );
  }
  if (value < min) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be at least ${min}`,
    );
  }
  if (value > max) {
    if (clampMax) {
      return max;
    }
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be at most ${max}`,
    );
  }
  return value;
}

function validateOptionalNonNegativeInt(
  value: unknown,
  fieldName: string,
): number | undefined {
  if (value === undefined || value === null) {
    return undefined;
  }
  if (typeof value !== "number" || !Number.isInteger(value) || value < 0) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${fieldName} must be a non-negative integer`,
    );
  }
  return value;
}

export function isValidEntityKind(value: unknown): value is SyncEntityKind {
  return typeof value === "string" && VALID_KIND_SET.has(value);
}

export function isValidRelayJobStatus(value: unknown): value is RelayJobStatus {
  return typeof value === "string" && VALID_JOB_STATUS_SET.has(value);
}

export async function parseJsonBody(request: Request): Promise<unknown> {
  let rawText: string;
  try {
    rawText = await request.text();
  } catch {
    throw new HttpError(400, "INVALID_JSON", "Failed to read request body");
  }

  if (rawText.trim().length === 0) {
    throw new HttpError(400, "INVALID_JSON", "Request body must not be empty");
  }

  try {
    return JSON.parse(rawText);
  } catch {
    throw new HttpError(400, "INVALID_JSON", "Request body must be valid JSON");
  }
}

export function validatePullRequest(body: unknown): SyncPullRequest {
  if (!isPlainObject(body)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "Pull request body must be a JSON object",
    );
  }

  const deviceId = validateNonEmptyString(body.deviceId, "deviceId", 256);

  let since: string | null = null;
  if (body.since !== undefined && body.since !== null) {
    since = parseCanonicalIso8601(body.since, "since");
  }

  return { since, deviceId };
}

export function validateSyncChange(value: unknown, index: number): SyncChange {
  const prefix = `changes[${index}]`;
  if (!isPlainObject(value)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${prefix} must be a JSON object`,
    );
  }

  const id = validateNonEmptyString(value.id, `${prefix}.id`, 512);

  if (!isValidEntityKind(value.kind)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${prefix}.kind must be one of: ${VALID_ENTITY_KINDS.join(", ")}`,
    );
  }

  const updatedAt = parseCanonicalIso8601(
    value.updatedAt,
    `${prefix}.updatedAt`,
  );

  if (typeof value.deleted !== "boolean") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${prefix}.deleted must be a boolean`,
    );
  }

  const deviceId = validateNonEmptyString(
    value.deviceId,
    `${prefix}.deviceId`,
    256,
  );

  if (typeof value.payload !== "string") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${prefix}.payload must be a string`,
    );
  }

  validatePayloadBytes(value.payload, `${prefix}.payload`);

  if (typeof value.encrypted !== "boolean") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `${prefix}.encrypted must be a boolean`,
    );
  }

  return {
    id,
    kind: value.kind,
    updatedAt,
    deleted: value.deleted,
    deviceId,
    payload: value.payload,
    encrypted: value.encrypted,
  };
}

export function validatePushRequest(body: unknown): SyncPushRequest {
  if (!isPlainObject(body)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "Push request body must be a JSON object",
    );
  }

  const deviceId = validateNonEmptyString(body.deviceId, "deviceId", 256);

  if (!Array.isArray(body.changes)) {
    throw new HttpError(400, "VALIDATION_ERROR", "changes must be an array");
  }

  if (body.changes.length > MAX_CHANGES_PER_PUSH) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      `changes exceeds maximum batch size of ${MAX_CHANGES_PER_PUSH}`,
    );
  }

  const changes: SyncChange[] = body.changes.map((item, idx) =>
    validateSyncChange(item, idx),
  );

  return { deviceId, changes };
}

// MARK: - Relay Job Request Validators

export function validateEnqueueRelayJobRequest(
  body: unknown,
): EnqueueRelayJobRequest {
  if (!isPlainObject(body)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "Enqueue job request body must be a JSON object",
    );
  }

  const id =
    body.id !== undefined && body.id !== null
      ? validateUuid(body.id, "id")
      : undefined;
  const conversationId = validateUuid(body.conversationId, "conversationId");
  const botId = validateUuid(body.botId, "botId");
  const sourceDeviceId = validateNonEmptyString(
    body.sourceDeviceId,
    "sourceDeviceId",
    256,
  );

  if (typeof body.prompt !== "string" || body.prompt.trim().length === 0) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "prompt must be a non-empty string",
    );
  }
  validatePayloadBytes(body.prompt, "prompt");

  if (typeof body.encrypted !== "boolean") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "encrypted must be a boolean",
    );
  }

  return {
    id,
    conversationId,
    botId,
    sourceDeviceId,
    prompt: body.prompt,
    encrypted: body.encrypted,
  };
}

export function validateClaimRelayJobsRequest(
  body: unknown,
): ClaimRelayJobsRequest {
  if (!isPlainObject(body)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "Claim jobs request body must be a JSON object",
    );
  }

  const hostDeviceId = validateNonEmptyString(
    body.hostDeviceId,
    "hostDeviceId",
    256,
  );
  const maxJobs = validateBoundedInt(
    body.maxJobs,
    "maxJobs",
    DEFAULT_CLAIM_MAX_JOBS,
    1,
    MAX_CLAIM_JOBS,
    true,
  );
  const leaseSeconds = validateBoundedInt(
    body.leaseSeconds,
    "leaseSeconds",
    DEFAULT_LEASE_SECONDS,
    1,
    MAX_LEASE_SECONDS,
    true,
  );

  return { hostDeviceId, maxJobs, leaseSeconds };
}

export function validateProgressRelayJobRequest(
  body: unknown,
): ProgressRelayJobRequest {
  if (!isPlainObject(body)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "Progress request body must be a JSON object",
    );
  }

  const hostDeviceId = validateNonEmptyString(
    body.hostDeviceId,
    "hostDeviceId",
    256,
  );

  if (typeof body.progressText !== "string") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "progressText must be a string",
    );
  }
  validatePayloadBytes(body.progressText, "progressText");

  const toolCallCount = validateOptionalNonNegativeInt(
    body.toolCallCount,
    "toolCallCount",
  );
  const leaseSeconds = validateBoundedInt(
    body.leaseSeconds,
    "leaseSeconds",
    DEFAULT_LEASE_SECONDS,
    1,
    MAX_LEASE_SECONDS,
    true,
  );

  return {
    hostDeviceId,
    progressText: body.progressText,
    toolCallCount,
    leaseSeconds,
  };
}

export function validateCompleteRelayJobRequest(
  body: unknown,
): CompleteRelayJobRequest {
  if (!isPlainObject(body)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "Complete job request body must be a JSON object",
    );
  }

  const hostDeviceId = validateNonEmptyString(
    body.hostDeviceId,
    "hostDeviceId",
    256,
  );

  if (body.status !== "completed" && body.status !== "failed") {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "status must be 'completed' or 'failed'",
    );
  }

  const responseText = validateOptionalNullableString(
    body.responseText,
    "responseText",
    MAX_PAYLOAD_BYTES,
  );
  const errorMessage = validateOptionalNullableString(
    body.errorMessage,
    "errorMessage",
    65536,
  );
  const modelUsed = validateOptionalNullableString(
    body.modelUsed,
    "modelUsed",
    512,
  );
  const toolCallCount = validateOptionalNonNegativeInt(
    body.toolCallCount,
    "toolCallCount",
  );

  let encrypted: boolean | undefined;
  if (body.encrypted !== undefined && body.encrypted !== null) {
    if (typeof body.encrypted !== "boolean") {
      throw new HttpError(
        400,
        "VALIDATION_ERROR",
        "encrypted must be a boolean",
      );
    }
    encrypted = body.encrypted;
  }

  return {
    hostDeviceId,
    status: body.status,
    responseText,
    errorMessage,
    modelUsed,
    toolCallCount,
    encrypted,
  };
}

export function validateCancelRelayJobRequest(
  body: unknown,
): CancelRelayJobRequest {
  if (!isPlainObject(body)) {
    throw new HttpError(
      400,
      "VALIDATION_ERROR",
      "Cancel job request body must be a JSON object",
    );
  }

  const deviceId = validateNonEmptyString(body.deviceId, "deviceId", 256);
  return { deviceId };
}

export function validateListRelayJobsQuery(url: URL): {
  status: RelayJobStatus | null;
  limit: number;
} {
  const statusParam = url.searchParams.get("status");
  let status: RelayJobStatus | null = null;
  if (statusParam !== null && statusParam.trim().length > 0) {
    if (!isValidRelayJobStatus(statusParam)) {
      throw new HttpError(
        400,
        "VALIDATION_ERROR",
        `status must be one of: ${VALID_RELAY_JOB_STATUSES.join(", ")}`,
      );
    }
    status = statusParam;
  }

  const limitParam = url.searchParams.get("limit");
  let limit = DEFAULT_LIST_JOBS_LIMIT;
  if (limitParam !== null && limitParam.trim().length > 0) {
    if (!/^\d+$/.test(limitParam)) {
      throw new HttpError(
        400,
        "VALIDATION_ERROR",
        "limit must be a positive integer",
      );
    }
    const parsed = Number.parseInt(limitParam, 10);
    if (!Number.isSafeInteger(parsed) || parsed < 1) {
      throw new HttpError(
        400,
        "VALIDATION_ERROR",
        "limit must be at least 1",
      );
    }
    limit = Math.min(parsed, MAX_LIST_JOBS_LIMIT);
  }

  return { status, limit };
}
