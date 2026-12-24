import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { handleRequest } from "../src/index.ts";
import { MAX_PAYLOAD_BYTES, type Env, type RelayJob } from "../src/types.ts";
import { MockD1Database } from "./mock-d1.ts";

const TEST_SECRET = "emerald-relay-secret-0123456789abcdef";
const BASE_URL = "https://emerald-sync.example.workers.dev";
const CONV_UUID = "11111111-1111-4111-8111-111111111111";
const BOT_UUID = "22222222-2222-4222-8222-222222222222";
const JOB_UUID_1 = "33333333-3333-4333-8333-333333333333";
const JOB_UUID_2 = "44444444-4444-4444-8444-444444444444";

function createTestEnv(overrides: Partial<Env> = {}): {
  env: Env;
  db: MockD1Database;
} {
  const db = new MockD1Database();
  const env: Env = {
    DB: db,
    EMERALD_SYNC_SECRET: TEST_SECRET,
    ...overrides,
  };
  return { env, db };
}

function makeRequest(
  path: string,
  options: {
    method?: string;
    token?: string | null;
    body?: unknown;
  } = {},
): Request {
  const headers = new Headers();
  if (options.token !== null && options.token !== undefined) {
    headers.set("Authorization", `Bearer ${options.token}`);
  }
  let body: string | undefined;
  if (options.body !== undefined) {
    headers.set("Content-Type", "application/json");
    body = JSON.stringify(options.body);
  }
  return new Request(`${BASE_URL}${path}`, {
    method: options.method ?? "GET",
    headers,
    body,
  });
}

describe("Emerald Relay Job Queue (/v1/jobs/*)", () => {
  describe("Authentication & Routing", () => {
    it("enforces Bearer auth on every /v1/jobs* route", async () => {
      const { env, db } = createTestEnv();
      try {
        const routes: Array<{ path: string; method: string; body?: unknown }> = [
          { path: "/v1/jobs", method: "GET" },
          { path: `/v1/jobs/${JOB_UUID_1}`, method: "GET" },
          {
            path: "/v1/jobs/enqueue",
            method: "POST",
            body: {
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "Check bills pot",
              encrypted: false,
            },
          },
          {
            path: "/v1/jobs/claim",
            method: "POST",
            body: { hostDeviceId: "mac-mini-m4" },
          },
          {
            path: `/v1/jobs/${JOB_UUID_1}/progress`,
            method: "POST",
            body: { hostDeviceId: "mac-mini-m4", progressText: "Running..." },
          },
          {
            path: `/v1/jobs/${JOB_UUID_1}/complete`,
            method: "POST",
            body: {
              hostDeviceId: "mac-mini-m4",
              status: "completed",
              responseText: "Done",
            },
          },
          {
            path: `/v1/jobs/${JOB_UUID_1}/cancel`,
            method: "POST",
            body: { deviceId: "iphone-16" },
          },
        ];

        for (const route of routes) {
          const unauth = await handleRequest(
            makeRequest(route.path, { method: route.method, body: route.body }),
            env,
          );
          assert.equal(unauth.status, 401, `${route.method} ${route.path}`);

          const wrongToken = await handleRequest(
            makeRequest(route.path, {
              method: route.method,
              token: "wrong-token",
              body: route.body,
            }),
            env,
          );
          assert.equal(wrongToken.status, 401, `${route.method} ${route.path}`);
        }
      } finally {
        db.close();
      }
    });

    it("returns 405 for wrong HTTP methods on relay routes and 404 for unknown jobs", async () => {
      const { env, db } = createTestEnv();
      try {
        const wrongEnqueue = await handleRequest(
          makeRequest("/v1/jobs/enqueue", { method: "GET", token: TEST_SECRET }),
          env,
        );
        assert.equal(wrongEnqueue.status, 405);

        const wrongClaim = await handleRequest(
          makeRequest("/v1/jobs/claim", { method: "GET", token: TEST_SECRET }),
          env,
        );
        assert.equal(wrongClaim.status, 405);

        const missingJob = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}`, { token: TEST_SECRET }),
          env,
        );
        assert.equal(missingJob.status, 404);
      } finally {
        db.close();
      }
    });
  });

  describe("Lifecycle: Enqueue -> Claim -> Progress -> Complete", () => {
    it("runs full iPhone -> D1 -> Mac mini Host lifecycle and updates queuedJobCount", async () => {
      const { env, db } = createTestEnv();
      try {
        let now = new Date("2026-12-24T09:00:00.000Z");
        const clock = () => now;

        // 1. iPhone enqueues encrypted job
        const enqueueRes = await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_1,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16-pro",
              prompt: "enc:v1:ciphertext-prompt",
              encrypted: true,
            },
          }),
          env,
          clock,
        );
        assert.equal(enqueueRes.status, 201);
        const enqueueJson = (await enqueueRes.json()) as {
          job: RelayJob;
          serverTime: string;
        };
        assert.equal(enqueueJson.serverTime, "2026-12-24T09:00:00.000Z");
        assert.deepEqual(enqueueJson.job, {
          id: JOB_UUID_1,
          conversationId: CONV_UUID,
          botId: BOT_UUID,
          sourceDeviceId: "iphone-16-pro",
          hostDeviceId: null,
          status: "queued",
          prompt: "enc:v1:ciphertext-prompt",
          encrypted: true,
          progressText: "",
          responseText: null,
          errorMessage: null,
          modelUsed: null,
          toolCallCount: 0,
          createdAt: "2026-12-24T09:00:00.000Z",
          updatedAt: "2026-12-24T09:00:00.000Z",
          claimedAt: null,
          leaseExpiresAt: null,
          completedAt: null,
        });

        // Status reflects queuedJobCount = 1
        const statusBefore = (await (
          await handleRequest(
            makeRequest("/v1/sync/status", { token: TEST_SECRET }),
            env,
            clock,
          )
        ).json()) as { queuedJobCount: number; deviceCount: number };
        assert.equal(statusBefore.queuedJobCount, 1);
        assert.equal(statusBefore.deviceCount, 1);

        // 2. Mac mini claims the job with 120s lease
        now = new Date("2026-12-24T09:00:02.000Z");
        const claimRes = await handleRequest(
          makeRequest("/v1/jobs/claim", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-m4",
              maxJobs: 2,
              leaseSeconds: 120,
            },
          }),
          env,
          clock,
        );
        assert.equal(claimRes.status, 200);
        const claimJson = (await claimRes.json()) as {
          jobs: RelayJob[];
          serverTime: string;
        };
        assert.equal(claimJson.jobs.length, 1);
        assert.equal(claimJson.jobs[0].status, "claimed");
        assert.equal(claimJson.jobs[0].hostDeviceId, "mac-mini-m4");
        assert.equal(claimJson.jobs[0].claimedAt, "2026-12-24T09:00:02.000Z");
        assert.equal(
          claimJson.jobs[0].leaseExpiresAt,
          "2026-12-24T09:02:02.000Z",
        );

        // Second claim immediately returns [] (no double claim)
        const secondClaim = (await (
          await handleRequest(
            makeRequest("/v1/jobs/claim", {
              method: "POST",
              token: TEST_SECRET,
              body: { hostDeviceId: "mac-studio-backup" },
            }),
            env,
            clock,
          )
        ).json()) as { jobs: RelayJob[] };
        assert.deepEqual(secondClaim.jobs, []);

        // queuedJobCount is now 0
        const statusClaimed = (await (
          await handleRequest(
            makeRequest("/v1/sync/status", { token: TEST_SECRET }),
            env,
            clock,
          )
        ).json()) as { queuedJobCount: number };
        assert.equal(statusClaimed.queuedJobCount, 0);

        // 3. Mac mini sends progress heartbeat (sets status = running and refreshes lease)
        now = new Date("2026-12-24T09:00:15.000Z");
        const progressRes = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/progress`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-m4",
              progressText: "Querying Starling Bills Pot via MCP...",
              toolCallCount: 2,
              leaseSeconds: 90,
            },
          }),
          env,
          clock,
        );
        assert.equal(progressRes.status, 200);
        const progressJson = (await progressRes.json()) as { job: RelayJob };
        assert.equal(progressJson.job.status, "running");
        assert.equal(
          progressJson.job.progressText,
          "Querying Starling Bills Pot via MCP...",
        );
        assert.equal(progressJson.job.toolCallCount, 2);
        assert.equal(
          progressJson.job.leaseExpiresAt,
          "2026-12-24T09:01:45.000Z",
        );

        // 4. Mac mini completes job
        now = new Date("2026-12-24T09:00:25.000Z");
        const completeRes = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/complete`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-m4",
              status: "completed",
              responseText: "enc:v1:ciphertext-response",
              errorMessage: null,
              modelUsed: "minillm/qwen2.5-32b",
              toolCallCount: 3,
              encrypted: true,
            },
          }),
          env,
          clock,
        );
        assert.equal(completeRes.status, 200);
        const completeJson = (await completeRes.json()) as { job: RelayJob };
        assert.equal(completeJson.job.status, "completed");
        assert.equal(
          completeJson.job.responseText,
          "enc:v1:ciphertext-response",
        );
        assert.equal(completeJson.job.modelUsed, "minillm/qwen2.5-32b");
        assert.equal(completeJson.job.toolCallCount, 3);
        assert.equal(completeJson.job.leaseExpiresAt, null);
        assert.equal(completeJson.job.completedAt, "2026-12-24T09:00:25.000Z");

        // 5. iPhone polls GET /v1/jobs/:id and sees completed job
        const getRes = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}`, { token: TEST_SECRET }),
          env,
          clock,
        );
        assert.equal(getRes.status, 200);
        const getJson = (await getRes.json()) as { job: RelayJob };
        assert.deepEqual(getJson.job, completeJson.job);
      } finally {
        db.close();
      }
    });

    it("supports failed job completion with errorMessage", async () => {
      const { env, db } = createTestEnv();
      try {
        const now = new Date("2026-12-24T10:00:00.000Z");
        const enq = (await (
          await handleRequest(
            makeRequest("/v1/jobs/enqueue", {
              method: "POST",
              token: TEST_SECRET,
              body: {
                conversationId: CONV_UUID,
                botId: BOT_UUID,
                sourceDeviceId: "iphone-16",
                prompt: "Run audit",
                encrypted: false,
              },
            }),
            env,
            () => now,
          )
        ).json()) as { job: RelayJob };

        await handleRequest(
          makeRequest("/v1/jobs/claim", {
            method: "POST",
            token: TEST_SECRET,
            body: { hostDeviceId: "mac-mini-m4" },
          }),
          env,
          () => now,
        );

        const failRes = await handleRequest(
          makeRequest(`/v1/jobs/${enq.job.id}/complete`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-m4",
              status: "failed",
              responseText: null,
              errorMessage: "minillm backend offline",
              modelUsed: null,
            },
          }),
          env,
          () => now,
        );
        assert.equal(failRes.status, 200);
        const failJson = (await failRes.json()) as { job: RelayJob };
        assert.equal(failJson.job.status, "failed");
        assert.equal(failJson.job.errorMessage, "minillm backend offline");
        assert.equal(failJson.job.responseText, null);
      } finally {
        db.close();
      }
    });

    it("handles Swift uppercase UUID.uuidString case-insensitively across all /v1/jobs/:id endpoints", async () => {
      const { env, db } = createTestEnv();
      try {
        const now = new Date("2026-12-24T10:30:00.000Z");
        // Enqueue without id -> Worker generates lowercase UUID via crypto.randomUUID()
        const enqRes = await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              conversationId: CONV_UUID.toUpperCase(),
              botId: BOT_UUID.toUpperCase(),
              sourceDeviceId: "iphone-16",
              prompt: "Check unread mail",
              encrypted: false,
            },
          }),
          env,
          () => now,
        );
        assert.equal(enqRes.status, 201);
        const enqJson = (await enqRes.json()) as { job: RelayJob };
        const uppercaseJobId = enqJson.job.id.toUpperCase();

        // Swift URL path uses UUID.uuidString (UPPERCASE)
        const getRes = await handleRequest(
          makeRequest(`/v1/jobs/${uppercaseJobId}`, { token: TEST_SECRET }),
          env,
          () => now,
        );
        assert.equal(getRes.status, 200);

        await handleRequest(
          makeRequest("/v1/jobs/claim", {
            method: "POST",
            token: TEST_SECRET,
            body: { hostDeviceId: "mac-mini-m4" },
          }),
          env,
          () => now,
        );

        const progRes = await handleRequest(
          makeRequest(`/v1/jobs/${uppercaseJobId}/progress`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-m4",
              progressText: "Scanning Gmail...",
              toolCallCount: 1,
            },
          }),
          env,
          () => now,
        );
        assert.equal(progRes.status, 200);

        const compRes = await handleRequest(
          makeRequest(`/v1/jobs/${uppercaseJobId}/complete`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-m4",
              status: "completed",
              responseText: "No urgent emails.",
              modelUsed: "minillm/qwen",
            },
          }),
          env,
          () => now,
        );
        assert.equal(compRes.status, 200);
        const compJson = (await compRes.json()) as { job: RelayJob };
        assert.equal(compJson.job.status, "completed");
        assert.equal(compJson.job.id, enqJson.job.id);
      } finally {
        db.close();
      }
    });
  });

  describe("Expired-Lease Re-Claiming & FIFO Ordering", () => {
    it("re-claims expired claimed/running leases and blocks stale host updates with 409", async () => {
      const { env, db } = createTestEnv();
      try {
        let now = new Date("2026-12-24T11:00:00.000Z");
        const clock = () => now;

        await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_1,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "First job",
              encrypted: false,
            },
          }),
          env,
          clock,
        );

        // Host A claims with 30s lease (expires 11:00:30Z) and moves to running
        await handleRequest(
          makeRequest("/v1/jobs/claim", {
            method: "POST",
            token: TEST_SECRET,
            body: { hostDeviceId: "mac-mini-a", leaseSeconds: 30 },
          }),
          env,
          clock,
        );
        await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/progress`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-a",
              progressText: "Working...",
              leaseSeconds: 30,
            },
          }),
          env,
          clock,
        );

        // At 11:00:29Z lease is still valid -> Host B gets nothing
        now = new Date("2026-12-24T11:00:29.000Z");
        const beforeExpiry = (await (
          await handleRequest(
            makeRequest("/v1/jobs/claim", {
              method: "POST",
              token: TEST_SECRET,
              body: { hostDeviceId: "mac-mini-b", leaseSeconds: 60 },
            }),
            env,
            clock,
          )
        ).json()) as { jobs: RelayJob[] };
        assert.equal(beforeExpiry.jobs.length, 0);

        // At 11:00:31Z lease expired -> Host B re-claims atomically
        now = new Date("2026-12-24T11:00:31.000Z");
        const afterExpiry = (await (
          await handleRequest(
            makeRequest("/v1/jobs/claim", {
              method: "POST",
              token: TEST_SECRET,
              body: { hostDeviceId: "mac-mini-b", leaseSeconds: 60 },
            }),
            env,
            clock,
          )
        ).json()) as { jobs: RelayJob[] };
        assert.equal(afterExpiry.jobs.length, 1);
        assert.equal(afterExpiry.jobs[0].id, JOB_UUID_1);
        assert.equal(afterExpiry.jobs[0].hostDeviceId, "mac-mini-b");
        assert.equal(afterExpiry.jobs[0].status, "claimed");

        // Stale Host A trying to report progress or complete is rejected with 409
        const staleProgress = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/progress`, {
            method: "POST",
            token: TEST_SECRET,
            body: { hostDeviceId: "mac-mini-a", progressText: "Late update" },
          }),
          env,
          clock,
        );
        assert.equal(staleProgress.status, 409);

        const staleComplete = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/complete`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-a",
              status: "completed",
              responseText: "Stale result",
            },
          }),
          env,
          clock,
        );
        assert.equal(staleComplete.status, 409);
      } finally {
        db.close();
      }
    });

    it("claims jobs in FIFO created_at ASC order and lists jobs in created_at DESC order with status filter", async () => {
      const { env, db } = createTestEnv();
      try {
        let now = new Date("2026-12-24T12:00:01.000Z");
        await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_1,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "Older job",
              encrypted: false,
            },
          }),
          env,
          () => now,
        );

        now = new Date("2026-12-24T12:00:05.000Z");
        await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_2,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "Newer job",
              encrypted: false,
            },
          }),
          env,
          () => now,
        );

        // Claim 1 -> must get older JOB_UUID_1 first
        const claimed = (await (
          await handleRequest(
            makeRequest("/v1/jobs/claim", {
              method: "POST",
              token: TEST_SECRET,
              body: { hostDeviceId: "mac-mini-m4", maxJobs: 1 },
            }),
            env,
            () => now,
          )
        ).json()) as { jobs: RelayJob[] };
        assert.deepEqual(
          claimed.jobs.map((j) => j.id),
          [JOB_UUID_1],
        );

        // List all -> newest first (JOB_UUID_2, JOB_UUID_1)
        const listAll = (await (
          await handleRequest(
            makeRequest("/v1/jobs?limit=10", { token: TEST_SECRET }),
            env,
            () => now,
          )
        ).json()) as { jobs: RelayJob[] };
        assert.deepEqual(
          listAll.jobs.map((j) => j.id),
          [JOB_UUID_2, JOB_UUID_1],
        );

        // List status=queued -> only JOB_UUID_2
        const listQueued = (await (
          await handleRequest(
            makeRequest("/v1/jobs?status=queued", { token: TEST_SECRET }),
            env,
            () => now,
          )
        ).json()) as { jobs: RelayJob[] };
        assert.deepEqual(
          listQueued.jobs.map((j) => j.id),
          [JOB_UUID_2],
        );
      } finally {
        db.close();
      }
    });
  });

  describe("Cancellation & Validation", () => {
    it("cancels queued/running jobs, rejects host completion after cancel, and rejects cancelling completed jobs", async () => {
      const { env, db } = createTestEnv();
      try {
        const now = new Date("2026-12-24T13:00:00.000Z");

        await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_1,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "Cancel me",
              encrypted: false,
            },
          }),
          env,
          () => now,
        );

        await handleRequest(
          makeRequest("/v1/jobs/claim", {
            method: "POST",
            token: TEST_SECRET,
            body: { hostDeviceId: "mac-mini-m4" },
          }),
          env,
          () => now,
        );

        const cancelRes = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/cancel`, {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "iphone-16" },
          }),
          env,
          () => now,
        );
        assert.equal(cancelRes.status, 200);
        const cancelJson = (await cancelRes.json()) as { job: RelayJob };
        assert.equal(cancelJson.job.status, "cancelled");
        assert.equal(cancelJson.job.leaseExpiresAt, null);
        assert.equal(cancelJson.job.completedAt, "2026-12-24T13:00:00.000Z");

        // Repeat cancel is idempotent (200)
        const repeatCancel = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/cancel`, {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "iphone-16" },
          }),
          env,
          () => now,
        );
        assert.equal(repeatCancel.status, 200);

        // Host trying to report progress on cancelled job receives 409
        const postCancelProgress = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_1}/progress`, {
            method: "POST",
            token: TEST_SECRET,
            body: { hostDeviceId: "mac-mini-m4", progressText: "Still going" },
          }),
          env,
          () => now,
        );
        assert.equal(postCancelProgress.status, 409);

        // Complete a second job, then attempt cancel -> 409
        await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_2,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "Finish me",
              encrypted: false,
            },
          }),
          env,
          () => now,
        );
        await handleRequest(
          makeRequest("/v1/jobs/claim", {
            method: "POST",
            token: TEST_SECRET,
            body: { hostDeviceId: "mac-mini-m4" },
          }),
          env,
          () => now,
        );
        await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_2}/complete`, {
            method: "POST",
            token: TEST_SECRET,
            body: {
              hostDeviceId: "mac-mini-m4",
              status: "completed",
              responseText: "All done",
            },
          }),
          env,
          () => now,
        );

        const cancelCompleted = await handleRequest(
          makeRequest(`/v1/jobs/${JOB_UUID_2}/cancel`, {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "iphone-16" },
          }),
          env,
          () => now,
        );
        assert.equal(cancelCompleted.status, 409);
      } finally {
        db.close();
      }
    });

    it("validates UUIDs, query params, duplicate IDs, and 2 MiB prompt limit", async () => {
      const { env, db } = createTestEnv();
      try {
        const badUuid = await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              conversationId: "not-a-uuid",
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "Hello",
              encrypted: false,
            },
          }),
          env,
        );
        assert.equal(badUuid.status, 400);

        const badStatusQuery = await handleRequest(
          makeRequest("/v1/jobs?status=bogus", { token: TEST_SECRET }),
          env,
        );
        assert.equal(badStatusQuery.status, 400);

        const hugePrompt = await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "x".repeat(MAX_PAYLOAD_BYTES + 1),
              encrypted: false,
            },
          }),
          env,
        );
        assert.equal(hugePrompt.status, 413);

        // Duplicate job ID returns 409
        const first = await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_1,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "First",
              encrypted: false,
            },
          }),
          env,
        );
        assert.equal(first.status, 201);

        const dup = await handleRequest(
          makeRequest("/v1/jobs/enqueue", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              id: JOB_UUID_1,
              conversationId: CONV_UUID,
              botId: BOT_UUID,
              sourceDeviceId: "iphone-16",
              prompt: "Duplicate",
              encrypted: false,
            },
          }),
          env,
        );
        assert.equal(dup.status, 409);
      } finally {
        db.close();
      }
    });
  });
});
