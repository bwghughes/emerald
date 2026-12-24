export const SERVICE_NAME = "emerald-sync" as const;
export const SERVICE_VERSION = "1.0.0" as const;

export const VALID_ENTITY_KINDS = [
  "settings",
  "conversation",
  "scheduled_task",
  "scheduled_run",
  "memory_doc",
  "todo_item",
] as const;

export type SyncEntityKind = (typeof VALID_ENTITY_KINDS)[number];

export const VALID_RELAY_JOB_STATUSES = [
  "queued",
  "claimed",
  "running",
  "completed",
  "failed",
  "cancelled",
] as const;

export type RelayJobStatus = (typeof VALID_RELAY_JOB_STATUSES)[number];

export const MAX_PAYLOAD_BYTES = 2 * 1024 * 1024; // 2 MiB per entity or relay payload
export const MAX_CHANGES_PER_PUSH = 5000;
export const DEFAULT_CLAIM_MAX_JOBS = 1;
export const MAX_CLAIM_JOBS = 5;
export const DEFAULT_LEASE_SECONDS = 120;
export const MAX_LEASE_SECONDS = 3600;
export const DEFAULT_LIST_JOBS_LIMIT = 25;
export const MAX_LIST_JOBS_LIMIT = 100;

export interface SyncChange {
  id: string;
  kind: SyncEntityKind;
  updatedAt: string;
  deleted: boolean;
  deviceId: string;
  payload: string;
  encrypted: boolean;
}

export interface HealthResponse {
  ok: true;
  service: typeof SERVICE_NAME;
  version: typeof SERVICE_VERSION;
  serverTime: string;
}

export type EntityCounts = Record<SyncEntityKind, number>;

export interface SyncStatusResponse {
  ok: true;
  deviceCount: number;
  entityCounts: EntityCounts;
  queuedJobCount: number;
  serverTime: string;
}

export interface SyncPullRequest {
  since: string | null;
  deviceId: string;
}

export interface SyncPullResponse {
  serverTime: string;
  changes: SyncChange[];
}

export interface SyncPushRequest {
  deviceId: string;
  changes: SyncChange[];
}

export interface SyncPushResponse {
  serverTime: string;
  accepted: string[];
  conflicts: SyncChange[];
}

export interface RelayJob {
  id: string;
  conversationId: string;
  botId: string;
  sourceDeviceId: string;
  hostDeviceId: string | null;
  status: RelayJobStatus;
  prompt: string;
  encrypted: boolean;
  progressText: string;
  responseText: string | null;
  errorMessage: string | null;
  modelUsed: string | null;
  toolCallCount: number;
  createdAt: string;
  updatedAt: string;
  claimedAt: string | null;
  leaseExpiresAt: string | null;
  completedAt: string | null;
}

export interface EnqueueRelayJobRequest {
  id?: string;
  conversationId: string;
  botId: string;
  sourceDeviceId: string;
  prompt: string;
  encrypted: boolean;
}

export interface ClaimRelayJobsRequest {
  hostDeviceId: string;
  maxJobs: number;
  leaseSeconds: number;
}

export interface ProgressRelayJobRequest {
  hostDeviceId: string;
  progressText: string;
  toolCallCount?: number;
  leaseSeconds: number;
}

export interface CompleteRelayJobRequest {
  hostDeviceId: string;
  status: "completed" | "failed";
  responseText: string | null;
  errorMessage: string | null;
  modelUsed: string | null;
  toolCallCount?: number;
  encrypted?: boolean;
}

export interface CancelRelayJobRequest {
  deviceId: string;
}

export interface SingleRelayJobResponse {
  job: RelayJob;
  serverTime: string;
}

export interface MultipleRelayJobsResponse {
  jobs: RelayJob[];
  serverTime: string;
}

export interface ErrorResponse {
  ok: false;
  error: string;
  code: string;
}

/**
 * Structural subset of Cloudflare's D1 API.
 * Compatible with `@cloudflare/workers-types` D1Database and in-memory test mocks.
 */
export interface D1ResultLike<T = Record<string, unknown>> {
  results: T[];
  success: boolean;
  meta?: Record<string, unknown>;
}

export interface D1PreparedStatementLike {
  bind(...values: unknown[]): D1PreparedStatementLike;
  first<T = Record<string, unknown>>(colName?: string): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<D1ResultLike<T>>;
  run(): Promise<D1ResultLike>;
}

export interface D1DatabaseLike {
  prepare(query: string): D1PreparedStatementLike;
  batch<T = Record<string, unknown>>(
    statements: D1PreparedStatementLike[],
  ): Promise<D1ResultLike<T>[]>;
}

export interface Env {
  DB: D1DatabaseLike;
  EMERALD_SYNC_SECRET: string;
  ALLOWED_ORIGIN?: string;
}

export interface SyncEntityRow {
  kind: SyncEntityKind;
  id: string;
  updated_at: string;
  deleted: number;
  device_id: string;
  payload: string;
  encrypted: number;
}

export interface RelayJobRow {
  id: string;
  conversation_id: string;
  bot_id: string;
  source_device_id: string;
  host_device_id: string | null;
  status: RelayJobStatus;
  prompt: string;
  encrypted: number;
  progress_text: string;
  response_text: string | null;
  error_message: string | null;
  model_used: string | null;
  tool_call_count: number;
  created_at: string;
  updated_at: string;
  claimed_at: string | null;
  lease_expires_at: string | null;
  completed_at: string | null;
}
