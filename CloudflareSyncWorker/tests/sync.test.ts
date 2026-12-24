import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { constantTimeEqual } from "../src/auth.ts";
import { handleRequest } from "../src/index.ts";
import { MAX_PAYLOAD_BYTES, type Env, type SyncChange } from "../src/types.ts";
import { MockD1Database } from "./mock-d1.ts";

const TEST_SECRET = "emerald-test-secret-0123456789abcdef";
const BASE_URL = "https://emerald-sync.example.workers.dev";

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
    authHeader?: string;
    body?: unknown;
    rawBody?: string;
  } = {},
): Request {
  const headers = new Headers();
  if (options.authHeader !== undefined) {
    headers.set("Authorization", options.authHeader);
  } else if (options.token !== null && options.token !== undefined) {
    headers.set("Authorization", `Bearer ${options.token}`);
  }

  let body: string | undefined;
  if (options.rawBody !== undefined) {
    headers.set("Content-Type", "application/json");
    body = options.rawBody;
  } else if (options.body !== undefined) {
    headers.set("Content-Type", "application/json");
    body = JSON.stringify(options.body);
  }

  return new Request(`${BASE_URL}${path}`, {
    method: options.method ?? "GET",
    headers,
    body,
  });
}

function sampleChange(overrides: Partial<SyncChange> = {}): SyncChange {
  return {
    id: "conv-1",
    kind: "conversation",
    updatedAt: "2026-12-23T15:00:00.000Z",
    deleted: false,
    deviceId: "macbook-pro",
    payload: JSON.stringify({ title: "Hello Emerald", messages: [] }),
    encrypted: false,
    ...overrides,
  };
}

describe("Emerald Sync Cloudflare Worker", () => {
  describe("Health & CORS", () => {
    it("GET /v1/health succeeds without authentication", async () => {
      const { env, db } = createTestEnv();
      try {
        const fixedNow = new Date("2026-12-23T15:05:00.123Z");
        const res = await handleRequest(
          makeRequest("/v1/health"),
          env,
          () => fixedNow,
        );
        assert.equal(res.status, 200);
        assert.equal(
          res.headers.get("Content-Type"),
          "application/json; charset=utf-8",
        );
        assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
        const json = await res.json();
        assert.deepEqual(json, {
          ok: true,
          service: "emerald-sync",
          version: "1.0.0",
          serverTime: "2026-12-23T15:05:00.123Z",
        });
      } finally {
        db.close();
      }
    });

    it("OPTIONS preflight returns 204 with CORS headers", async () => {
      const { env, db } = createTestEnv({
        ALLOWED_ORIGIN: "https://emerald.app",
      });
      try {
        const res = await handleRequest(
          makeRequest("/v1/sync/pull", { method: "OPTIONS" }),
          env,
        );
        assert.equal(res.status, 204);
        assert.equal(
          res.headers.get("Access-Control-Allow-Origin"),
          "https://emerald.app",
        );
        assert.match(
          res.headers.get("Access-Control-Allow-Headers") ?? "",
          /Authorization/,
        );
      } finally {
        db.close();
      }
    });

    it("returns 404 for unknown paths and 405 for wrong methods", async () => {
      const { env, db } = createTestEnv();
      try {
        const notFound = await handleRequest(
          makeRequest("/v1/unknown", { token: TEST_SECRET }),
          env,
        );
        assert.equal(notFound.status, 404);

        const wrongMethodHealth = await handleRequest(
          makeRequest("/v1/health", { method: "POST" }),
          env,
        );
        assert.equal(wrongMethodHealth.status, 405);

        const wrongMethodPush = await handleRequest(
          makeRequest("/v1/sync/push", { method: "GET", token: TEST_SECRET }),
          env,
        );
        assert.equal(wrongMethodPush.status, 405);
      } finally {
        db.close();
      }
    });
  });

  describe("Authentication", () => {
    it("constantTimeEqual matches identical secrets and rejects differences", async () => {
      assert.equal(await constantTimeEqual("abc123", "abc123"), true);
      assert.equal(await constantTimeEqual("abc123", "abc124"), false);
      assert.equal(await constantTimeEqual("abc123", "abc1234"), false);
      assert.equal(await constantTimeEqual("", "abc"), false);
    });

    it("rejects missing, malformed, or wrong Bearer tokens on all /v1/sync/* routes", async () => {
      const { env, db } = createTestEnv();
      try {
        const routes: Array<{ path: string; method: string; body?: unknown }> = [
          { path: "/v1/sync/status", method: "GET" },
          {
            path: "/v1/sync/pull",
            method: "POST",
            body: { since: null, deviceId: "mac-1" },
          },
          {
            path: "/v1/sync/push",
            method: "POST",
            body: { deviceId: "mac-1", changes: [] },
          },
        ];

        for (const route of routes) {
          const noAuth = await handleRequest(
            makeRequest(route.path, { method: route.method, body: route.body }),
            env,
          );
          assert.equal(noAuth.status, 401);
          assert.match(
            noAuth.headers.get("WWW-Authenticate") ?? "",
            /Bearer/,
          );

          const wrongScheme = await handleRequest(
            makeRequest(route.path, {
              method: route.method,
              authHeader: `Basic ${TEST_SECRET}`,
              body: route.body,
            }),
            env,
          );
          assert.equal(wrongScheme.status, 401);

          const wrongToken = await handleRequest(
            makeRequest(route.path, {
              method: route.method,
              token: "wrong-secret",
              body: route.body,
            }),
            env,
          );
          assert.equal(wrongToken.status, 401);
        }
      } finally {
        db.close();
      }
    });

    it("fails closed with 503 if EMERALD_SYNC_SECRET is empty", async () => {
      const { env, db } = createTestEnv({ EMERALD_SYNC_SECRET: "" });
      try {
        const res = await handleRequest(
          makeRequest("/v1/sync/status", { token: "anything" }),
          env,
        );
        assert.equal(res.status, 503);
      } finally {
        db.close();
      }
    });
  });

  describe("Push, LWW Conflict Resolution & Tombstones", () => {
    it("accepts valid changes across all 6 kinds (including memory_doc and todo_item) and reports accurate status", async () => {
      const { env, db } = createTestEnv();
      try {
        const changes: SyncChange[] = [
          sampleChange({
            id: "settings-global",
            kind: "settings",
            updatedAt: "2026-12-23T15:00:01Z",
            payload: JSON.stringify({ theme: "emerald" }),
          }),
          sampleChange({
            id: "conv-1",
            kind: "conversation",
            updatedAt: "2026-12-23T15:00:02.500Z",
          }),
          sampleChange({
            id: "task-1",
            kind: "scheduled_task",
            updatedAt: "2026-12-23T15:00:03.000Z",
            payload: JSON.stringify({ name: "Morning Pot Watch" }),
            encrypted: true,
          }),
          sampleChange({
            id: "run-1",
            kind: "scheduled_run",
            updatedAt: "2026-12-23T15:00:04.000Z",
            payload: JSON.stringify({ status: "ok" }),
          }),
          sampleChange({
            id: "global:memory",
            kind: "memory_doc",
            updatedAt: "2026-12-23T15:00:05.000Z",
            payload: JSON.stringify({
              title: "Global Memory",
              markdown: "- Prefers concise morning digests",
            }),
          }),
          sampleChange({
            id: "todo-1",
            kind: "todo_item",
            updatedAt: "2026-12-23T15:00:06.000Z",
            payload: JSON.stringify({
              title: "Review council tax direct debit",
              priority: "high",
              isCompleted: false,
            }),
          }),
        ];

        const pushRes = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "macbook-pro", changes },
          }),
          env,
        );
        assert.equal(pushRes.status, 200);
        const pushJson = (await pushRes.json()) as {
          serverTime: string;
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(pushJson.accepted, [
          "settings-global",
          "conv-1",
          "task-1",
          "run-1",
          "global:memory",
          "todo-1",
        ]);
        assert.deepEqual(pushJson.conflicts, []);
        assert.ok(pushJson.serverTime.endsWith("Z"));

        const statusRes = await handleRequest(
          makeRequest("/v1/sync/status", { token: TEST_SECRET }),
          env,
        );
        assert.equal(statusRes.status, 200);
        const statusJson = (await statusRes.json()) as {
          ok: boolean;
          deviceCount: number;
          entityCounts: Record<string, number>;
          queuedJobCount: number;
          serverTime: string;
        };
        assert.equal(statusJson.ok, true);
        assert.equal(statusJson.deviceCount, 1);
        assert.equal(statusJson.queuedJobCount, 0);
        assert.deepEqual(statusJson.entityCounts, {
          settings: 1,
          conversation: 1,
          scheduled_task: 1,
          scheduled_run: 1,
          memory_doc: 1,
          todo_item: 1,
        });
      } finally {
        db.close();
      }
    });

    it("preserves existing 0001_init.sql rows cleanly when migrating to 0002_agent_relay.sql", async () => {
      const db = new MockD1Database(false);
      try {
        db.applyMigrationFile("0001_init.sql");
        const env: Env = { DB: db, EMERALD_SYNC_SECRET: TEST_SECRET };

        // Insert a pre-migration conversation row
        const prePush = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "mac-mini",
              changes: [sampleChange({ id: "legacy-conv" })],
            },
          }),
          env,
        );
        assert.equal(prePush.status, 200);

        // Apply 0002 migration
        db.applyMigrationFile("0002_agent_relay.sql");

        // Now push a memory_doc and todo_item
        const postPush = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "mac-mini",
              changes: [
                sampleChange({
                  id: "global:standingOrders",
                  kind: "memory_doc",
                  updatedAt: "2026-12-23T15:01:00.000Z",
                }),
                sampleChange({
                  id: "todo-post-migration",
                  kind: "todo_item",
                  updatedAt: "2026-12-23T15:02:00.000Z",
                }),
              ],
            },
          }),
          env,
        );
        assert.equal(postPush.status, 200);

        const pullRes = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: { since: null, deviceId: "iphone-16" },
          }),
          env,
        );
        assert.equal(pullRes.status, 200);
        const pullJson = (await pullRes.json()) as { changes: SyncChange[] };
        assert.deepEqual(
          pullJson.changes.map((c) => `${c.kind}:${c.id}`),
          [
            "conversation:legacy-conv",
            "memory_doc:global:standingOrders",
            "todo_item:todo-post-migration",
          ],
        );
      } finally {
        db.close();
      }
    });

    it("resolves LWW conflicts on (kind, id): rejects stale writes and accepts newer or equal writes", async () => {
      const { env, db } = createTestEnv();
      try {
        // 1. Mac pushes v2 at T=15:00:10.000Z
        const v2 = sampleChange({
          id: "conv-lww",
          kind: "conversation",
          updatedAt: "2026-12-23T15:00:10.000Z",
          deviceId: "macbook-pro",
          payload: JSON.stringify({ title: "Mac Newer Edit" }),
        });

        const r1 = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "macbook-pro", changes: [v2] },
          }),
          env,
        );
        assert.equal(r1.status, 200);
        const j1 = (await r1.json()) as {
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(j1.accepted, ["conv-lww"]);
        assert.deepEqual(j1.conflicts, []);

        // 2. iPhone pushes stale v1 at T=15:00:05.000Z -> must be rejected with Mac's v2 in conflicts
        const staleV1 = sampleChange({
          id: "conv-lww",
          kind: "conversation",
          updatedAt: "2026-12-23T15:00:05.000Z",
          deviceId: "iphone-16",
          payload: JSON.stringify({ title: "iPhone Stale Edit" }),
        });

        const r2 = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "iphone-16", changes: [staleV1] },
          }),
          env,
        );
        assert.equal(r2.status, 200);
        const j2 = (await r2.json()) as {
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(j2.accepted, []);
        assert.equal(j2.conflicts.length, 1);
        assert.deepEqual(j2.conflicts[0], v2);

        // 3. Same ID under a DIFFERENT kind does not conflict (keyed by (kind, id))
        const diffKind = sampleChange({
          id: "conv-lww",
          kind: "scheduled_task",
          updatedAt: "2026-12-23T15:00:01.000Z",
          deviceId: "iphone-16",
          payload: JSON.stringify({ name: "Different kind same id" }),
        });

        const r3 = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "iphone-16", changes: [diffKind] },
          }),
          env,
        );
        const j3 = (await r3.json()) as {
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(j3.accepted, ["conv-lww"]);
        assert.deepEqual(j3.conflicts, []);

        // 4. Equal timestamp write (idempotent retry) is accepted
        const equalRetry = sampleChange({
          ...v2,
          payload: JSON.stringify({ title: "Mac Equal Retry" }),
        });
        const r4 = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "macbook-pro", changes: [equalRetry] },
          }),
          env,
        );
        const j4 = (await r4.json()) as {
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(j4.accepted, ["conv-lww"]);
        assert.deepEqual(j4.conflicts, []);

        // 5. Newer write at T=15:00:10.001Z (fractional seconds vs .000Z) wins
        const v3 = sampleChange({
          id: "conv-lww",
          kind: "conversation",
          updatedAt: "2026-12-23T15:00:10.001Z",
          deviceId: "iphone-16",
          payload: JSON.stringify({ title: "iPhone Latest Edit" }),
        });
        const r5 = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "iphone-16", changes: [v3] },
          }),
          env,
        );
        const j5 = (await r5.json()) as {
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(j5.accepted, ["conv-lww"]);
        assert.deepEqual(j5.conflicts, []);
      } finally {
        db.close();
      }
    });

    it("propagates deletion tombstones and excludes deleted rows from active entityCounts", async () => {
      const { env, db } = createTestEnv();
      try {
        // Create conversation on Mac
        await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "macbook-pro",
              changes: [
                sampleChange({
                  id: "conv-del",
                  updatedAt: "2026-12-23T15:00:00.000Z",
                  deleted: false,
                }),
              ],
            },
          }),
          env,
        );

        // Delete conversation on iPhone with empty payload tombstone
        const delChange = sampleChange({
          id: "conv-del",
          updatedAt: "2026-12-23T15:01:00.000Z",
          deleted: true,
          deviceId: "iphone-16",
          payload: "",
          encrypted: false,
        });

        const delRes = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "iphone-16", changes: [delChange] },
          }),
          env,
        );
        assert.equal(delRes.status, 200);
        const delJson = (await delRes.json()) as {
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(delJson.accepted, ["conv-del"]);
        assert.deepEqual(delJson.conflicts, []);

        // Pull on Mac since 15:00:00Z must receive the tombstone
        const pullRes = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              since: "2026-12-23T15:00:00.000Z",
              deviceId: "macbook-pro",
            },
          }),
          env,
        );
        assert.equal(pullRes.status, 200);
        const pullJson = (await pullRes.json()) as { changes: SyncChange[] };
        assert.equal(pullJson.changes.length, 1);
        assert.deepEqual(pullJson.changes[0], delChange);

        // Stale non-deleted edit cannot resurrect a newer tombstone
        const staleEdit = sampleChange({
          id: "conv-del",
          updatedAt: "2026-12-23T15:00:30.000Z",
          deleted: false,
          deviceId: "macbook-pro",
        });
        const conflictRes = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "macbook-pro", changes: [staleEdit] },
          }),
          env,
        );
        const conflictJson = (await conflictRes.json()) as {
          accepted: string[];
          conflicts: SyncChange[];
        };
        assert.deepEqual(conflictJson.accepted, []);
        assert.equal(conflictJson.conflicts.length, 1);
        assert.equal(conflictJson.conflicts[0].deleted, true);

        // Active status count reflects 0 active conversations and 2 registered devices
        const statusRes = await handleRequest(
          makeRequest("/v1/sync/status", { token: TEST_SECRET }),
          env,
        );
        const statusJson = (await statusRes.json()) as {
          deviceCount: number;
          entityCounts: Record<string, number>;
        };
        assert.equal(statusJson.deviceCount, 2);
        assert.equal(statusJson.entityCounts.conversation, 0);
      } finally {
        db.close();
      }
    });
  });

  describe("Delta Pull & Ordering", () => {
    it("returns full pull when since is null and strict delta ordered by updated_at ASC when since is set", async () => {
      const { env, db } = createTestEnv();
      try {
        // Push out-of-order timestamps (including non-fractional Z and timezone offset)
        const c3 = sampleChange({
          id: "conv-3",
          updatedAt: "2026-12-23T15:00:30.250Z",
          encrypted: true,
          payload: "base64-aes-gcm-ciphertext==",
        });
        const c1 = sampleChange({
          id: "conv-1",
          updatedAt: "2026-12-23T15:00:10Z", // canonicalizes to .000Z
        });
        const c2 = sampleChange({
          id: "conv-2",
          updatedAt: "2026-12-23T16:00:20+01:00", // equals 15:00:20.000Z
        });

        const pushRes = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: { deviceId: "mac-1", changes: [c3, c1, c2] },
          }),
          env,
        );
        assert.equal(pushRes.status, 200);

        // Full pull (since: null) from new device registers device and returns sorted ASC
        const fullRes = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: { since: null, deviceId: "ipad-pro" },
          }),
          env,
        );
        assert.equal(fullRes.status, 200);
        const fullJson = (await fullRes.json()) as {
          serverTime: string;
          changes: SyncChange[];
        };
        assert.deepEqual(
          fullJson.changes.map((c) => c.id),
          ["conv-1", "conv-2", "conv-3"],
        );
        assert.equal(fullJson.changes[0].updatedAt, "2026-12-23T15:00:10.000Z");
        assert.equal(fullJson.changes[1].updatedAt, "2026-12-23T15:00:20.000Z");
        assert.equal(fullJson.changes[2].encrypted, true);

        // Delta pull with since = c1.updatedAt returns strictly greater (conv-2, conv-3)
        const deltaRes = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: { since: "2026-12-23T15:00:10Z", deviceId: "ipad-pro" },
          }),
          env,
        );
        assert.equal(deltaRes.status, 200);
        const deltaJson = (await deltaRes.json()) as { changes: SyncChange[] };
        assert.deepEqual(
          deltaJson.changes.map((c) => c.id),
          ["conv-2", "conv-3"],
        );

        // Delta pull with since = c3.updatedAt returns empty array
        const emptyDeltaRes = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              since: "2026-12-23T15:00:30.250Z",
              deviceId: "ipad-pro",
            },
          }),
          env,
        );
        const emptyDeltaJson = (await emptyDeltaRes.json()) as {
          changes: SyncChange[];
        };
        assert.deepEqual(emptyDeltaJson.changes, []);

        // Confirm device registration for both mac-1 and ipad-pro
        const statusRes = await handleRequest(
          makeRequest("/v1/sync/status", { token: TEST_SECRET }),
          env,
        );
        const statusJson = (await statusRes.json()) as { deviceCount: number };
        assert.equal(statusJson.deviceCount, 2);
      } finally {
        db.close();
      }
    });
  });

  describe("Strict Validation & Payload Limits", () => {
    it("rejects malformed JSON and missing required fields with 400", async () => {
      const { env, db } = createTestEnv();
      try {
        const badJson = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            rawBody: "{not valid json",
          }),
          env,
        );
        assert.equal(badJson.status, 400);

        const missingDeviceId = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: { since: null },
          }),
          env,
        );
        assert.equal(missingDeviceId.status, 400);

        const badSince = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: { since: "not-a-timestamp", deviceId: "mac-1" },
          }),
          env,
        );
        assert.equal(badSince.status, 400);

        const invalidCalendarDate = await handleRequest(
          makeRequest("/v1/sync/pull", {
            method: "POST",
            token: TEST_SECRET,
            body: { since: "2026-02-31T00:00:00Z", deviceId: "mac-1" },
          }),
          env,
        );
        assert.equal(invalidCalendarDate.status, 400);
      } finally {
        db.close();
      }
    });

    it("rejects invalid entity kinds and wrong field types with 400", async () => {
      const { env, db } = createTestEnv();
      try {
        const badKind = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "mac-1",
              changes: [
                {
                  ...sampleChange(),
                  kind: "keychain_secret",
                },
              ],
            },
          }),
          env,
        );
        assert.equal(badKind.status, 400);
        const errBody = (await badKind.json()) as { ok: boolean; code: string };
        assert.equal(errBody.ok, false);
        assert.equal(errBody.code, "VALIDATION_ERROR");

        const badDeletedType = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "mac-1",
              changes: [
                {
                  ...sampleChange(),
                  deleted: "false",
                },
              ],
            },
          }),
          env,
        );
        assert.equal(badDeletedType.status, 400);
      } finally {
        db.close();
      }
    });

    it("enforces 2 MiB max payload size per entity (accepts exact limit, rejects +1 byte with 413)", async () => {
      const { env, db } = createTestEnv();
      try {
        const exactPayload = "a".repeat(MAX_PAYLOAD_BYTES);
        const okRes = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "mac-1",
              changes: [sampleChange({ id: "max-ok", payload: exactPayload })],
            },
          }),
          env,
        );
        assert.equal(okRes.status, 200);

        const oversizedPayload = "a".repeat(MAX_PAYLOAD_BYTES + 1);
        const tooBigRes = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "mac-1",
              changes: [
                sampleChange({ id: "too-big", payload: oversizedPayload }),
              ],
            },
          }),
          env,
        );
        assert.equal(tooBigRes.status, 413);
        const errJson = (await tooBigRes.json()) as {
          ok: boolean;
          code: string;
        };
        assert.equal(errJson.ok, false);
        assert.equal(errJson.code, "PAYLOAD_TOO_LARGE");

        // Multi-byte UTF-8 characters are measured by byte length, not JS UTF-16 code units
        const multibyteOversized = "💎".repeat(MAX_PAYLOAD_BYTES / 4 + 1);
        const utf8Res = await handleRequest(
          makeRequest("/v1/sync/push", {
            method: "POST",
            token: TEST_SECRET,
            body: {
              deviceId: "mac-1",
              changes: [
                sampleChange({
                  id: "utf8-too-big",
                  payload: multibyteOversized,
                }),
              ],
            },
          }),
          env,
        );
        assert.equal(utf8Res.status, 413);
      } finally {
        db.close();
      }
    });
  });
});
