# Emerald Sync — Cloudflare Worker + D1 Backend

Production-ready, self-hosted Cloudflare Worker (TypeScript + Cloudflare D1 SQLite) that:
1. **Synchronizes Emerald state** between macOS and iOS (`settings`, `conversation`, `scheduled_task`, `scheduled_run`, `memory_doc`, `todo_item`) using Last-Write-Wins (LWW) conflict resolution.
2. **Operates the Event Inbox / Outbox Host Relay Queue** (`/v1/jobs/*`), allowing an iPhone/iPad to submit prompts to Cloudflare D1 while an always-on **Mac mini Host** (running local `minillm` + Starling Bank & Gmail MCP servers) atomically claims jobs, streams progress heartbeats, executes tools locally under `.remoteRelay` permission rules, and returns the completed reply.

---

## Security & Privacy Architecture

> **Keychain secrets NEVER sync.**
> Emerald strictly excludes all device credentials from sync and relay payloads:
> - Starling Bank Personal Access Tokens
> - Google Mail OAuth 2.0 tokens & client secrets
> - LLM provider API keys (Anthropic, OpenAI, Gemini, OpenRouter, custom endpoints)
> - Cloudflare Sync Bearer Token & End-to-End Encryption passphrase
>
> All of the above remain strictly local in Apple Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
>
> In addition, Emerald supports optional **client-side AES-256-GCM end-to-end encryption** (`encryptPayloads = true` using a shared passphrase stored only in each device's Keychain). When enabled, this Worker and Cloudflare D1 only store opaque ciphertext (`encrypted: true`) for both synced entities and relay prompts/responses.

---

## Prerequisites

- A [Cloudflare](https://dash.cloudflare.com/) account (the free tier easily covers personal Emerald sync and relay)
- Node.js 20+ (Node 22.6+ / 26+ can run the built-in unit test suite directly without installing dependencies)
- `npm` / `npx` for Wrangler CLI

---

## Step 1: Create a Least-Privilege Cloudflare API Token

If deploying via CI or `CLOUDFLARE_API_TOKEN` (instead of interactive `npx wrangler login`), create a **Custom API Token** in the Cloudflare Dashboard (**My Profile → API Tokens → Create Token → Create Custom Token**) with these exact permissions:

| Scope | Permission | Access | Required? |
| :--- | :--- | :--- | :--- |
| **Account** | **Workers Scripts** | **Edit** | Required |
| **Account** | **D1** | **Edit** | Required |
| **Account** | **Account Settings** | **Read** | Required |
| **Zone** | **Workers Routes** | **Edit** | Optional (only if binding a custom domain) |

Export the token in your shell before running Wrangler commands:

```bash
export CLOUDFLARE_API_TOKEN="your-cloudflare-api-token"
```

*(Alternatively, for interactive local deploys you can run `npx wrangler login`.)*

---

## Step 2: Install Dependencies

```bash
cd CloudflareSyncWorker
npm install
```

---

## Step 3: Create the Cloudflare D1 Database

```bash
npx wrangler d1 create emerald-sync-db
```

Wrangler prints a `[[d1_databases]]` block containing your new `database_id`. Open `CloudflareSyncWorker/wrangler.toml` and replace `REPLACE_WITH_YOUR_D1_DATABASE_ID` with that ID:

```toml
[[d1_databases]]
binding = "DB"
database_name = "emerald-sync-db"
database_id = "<paste-your-database-id-here>"
migrations_dir = "migrations"
```

---

## Step 4: Apply D1 Database Migrations

Apply all migrations (`migrations/0001_init.sql` and `migrations/0002_agent_relay.sql`) to your remote production D1 database (and optionally local Wrangler dev DB):

```bash
# Production (remote D1)
npx wrangler d1 migrations apply emerald-sync-db --remote

# Optional: local Wrangler dev database
npx wrangler d1 migrations apply emerald-sync-db --local
```

What each migration creates:
- **`0001_init.sql`**: Initial `sync_entities` and `devices` tables and indexes.
- **`0002_agent_relay.sql`**: Expands `sync_entities.kind` cleanly to support `memory_doc` and `todo_item` (preserving all existing rows), and creates the `relay_jobs` table with FIFO claim, lease-expiry, and newest-first listing indexes.

---

## Step 5: Generate & Set the Sync Bearer Secret

Generate a strong random secret (256-bit) and save it somewhere safe (you will paste the exact same token into Emerald on macOS and iOS):

```bash
openssl rand -base64 32
```

Upload the secret to Cloudflare Workers (never commit it to `wrangler.toml` or git):

```bash
npx wrangler secret put EMERALD_SYNC_SECRET
```

Paste the generated token when prompted. The Worker compares `Authorization: Bearer <token>` against `EMERALD_SYNC_SECRET` using a constant-time SHA-256 digest comparison across all `/v1/sync/*` and `/v1/jobs*` endpoints.

---

## Step 6: Deploy the Worker

```bash
npx wrangler deploy
```

Wrangler outputs your Worker URL, for example:

```
https://emerald-sync.<your-subdomain>.workers.dev
```

---

## Step 7: Verify Deployment

1. **Unauthenticated health check**:
   ```bash
   curl -s https://emerald-sync.<your-subdomain>.workers.dev/v1/health | jq .
   ```
   Expected response (`200 OK`):
   ```json
   {
     "ok": true,
     "service": "emerald-sync",
     "version": "1.0.0",
     "serverTime": "2026-12-24T09:00:00.000Z"
   }
   ```

2. **Authenticated status check**:
   ```bash
   curl -s \
     -H "Authorization: Bearer <YOUR_EMERALD_SYNC_SECRET>" \
     https://emerald-sync.<your-subdomain>.workers.dev/v1/sync/status | jq .
   ```
   Expected response (`200 OK`):
   ```json
   {
     "ok": true,
     "deviceCount": 0,
     "entityCounts": {
       "settings": 0,
       "conversation": 0,
       "scheduled_task": 0,
       "scheduled_run": 0,
       "memory_doc": 0,
       "todo_item": 0
     },
     "queuedJobCount": 0,
     "serverTime": "2026-12-24T09:00:00.000Z"
   }
   ```

3. **Verify unauthenticated rejection**:
   ```bash
   curl -i https://emerald-sync.<your-subdomain>.workers.dev/v1/sync/status
   curl -i https://emerald-sync.<your-subdomain>.workers.dev/v1/jobs
   # Expect HTTP/2 401 Unauthorized on both
   ```

---

## Step 8: Connect Emerald & Configure Mac mini Host Relay

1. Open **Emerald → Settings → Sync** on macOS and **Settings → Cloudflare Sync** on iOS.
2. Enter your **Worker Base URL** and paste **`EMERALD_SYNC_SECRET`** into **Sync Bearer Token** (stored in device Keychain).
3. *(Recommended)* Enable **Encrypt Sync Payloads** and set the same **Encryption Passphrase** on each device (stored in device Keychain; never transmitted to Cloudflare).
4. Tap **Test Connection**, enable **Sync**, and trigger **Sync Now**.
5. **Enable Mac mini Host Relay (Optional — Off-LAN Remote Execution)**:
   - On your always-on **Mac mini** (connected to `minillm` + Starling/Gmail MCP), set **Host Relay Mode** to **Mac mini Host (Execute iPhone Jobs)**.
   - On your **iPhone / iPad**, set **Host Relay Mode** to **Remote Client (Send to Mac mini)**.
   - Prompts sent from your iPhone away from home are queued in D1 (`POST /v1/jobs/enqueue`), atomically claimed by your Mac mini (`POST /v1/jobs/claim`) with lease heartbeats (`POST /v1/jobs/:id/progress`), executed locally on `minillm` with Starling/Gmail MCP tools under `.remoteRelay` permission rules, and returned (`POST /v1/jobs/:id/complete`) + synced back to your iPhone.
   - If the Mac mini sleeps or crashes mid-job, its lease expires automatically (`leaseExpiresAt < now`) so it (or another host) can safely re-claim and recover the job.

---

## REST API Contract

All `/v1/sync/*` and `/v1/jobs*` endpoints require `Authorization: Bearer <EMERALD_SYNC_SECRET>`.

### Sync Endpoints

| Method & Path | Auth | Description |
| :--- | :--- | :--- |
| `GET /v1/health` | Public | Service liveness & server UTC timestamp (`ISO-8601`). |
| `GET /v1/sync/status` | Bearer | Registered `deviceCount`, active (non-deleted) `entityCounts` across all 6 kinds (`settings`, `conversation`, `scheduled_task`, `scheduled_run`, `memory_doc`, `todo_item`), and `queuedJobCount`. |
| `POST /v1/sync/pull` | Bearer | Body: `{ "since": "<ISO8601 \| null>", "deviceId": "<string>" }`. Registers/updates device `last_seen` and returns `{ "serverTime", "changes": [...] }` ordered by `updated_at ASC` (strictly `updated_at > since` when `since` is non-null). Includes deletion tombstones (`deleted: true`). |
| `POST /v1/sync/push` | Bearer | Body: `{ "deviceId": "<string>", "changes": [SyncChange] }`. Validates `kind` (`settings` \| `conversation` \| `scheduled_task` \| `scheduled_run` \| `memory_doc` \| `todo_item`) and max 2 MiB UTF-8 payload per entity (`413` if exceeded). Applies Last-Write-Wins on `(kind, id)`: if server `updated_at > incoming.updatedAt`, rejects overwrite and returns winning server row in `conflicts`; otherwise upserts and includes `id` in `accepted`. |

### Host Relay Queue Endpoints (`/v1/jobs*`)

| Method & Path | Auth | Description |
| :--- | :--- | :--- |
| `POST /v1/jobs/enqueue` | Bearer | Body: `{ "id"?: "<UUID>", "conversationId": "<UUID>", "botId": "<UUID>", "sourceDeviceId": "<string>", "prompt": "<string>", "encrypted": <bool> }`. Returns `201` `{ "job": RelayJob, "serverTime" }`. |
| `POST /v1/jobs/claim` | Bearer | Body: `{ "hostDeviceId": "<string>", "maxJobs"?: 1..5, "leaseSeconds"?: 1..3600 }`. Atomically claims queued jobs or expired leases (`status IN ('claimed','running') AND lease_expires_at < now`) ordered `created_at ASC`. Returns `200` `{ "jobs": [RelayJob], "serverTime" }`. |
| `POST /v1/jobs/:id/progress` | Bearer | Body: `{ "hostDeviceId": "<string>", "progressText": "<string>", "toolCallCount"?: <int>, "leaseSeconds"?: <int> }`. Refreshes lease & sets `status = "running"`. Returns `200` `{ "job": RelayJob, "serverTime" }` (`409` if cancelled or owned by another host). |
| `POST /v1/jobs/:id/complete` | Bearer | Body: `{ "hostDeviceId": "<string>", "status": "completed"\|"failed", "responseText": "<string\|null>", "errorMessage": "<string\|null>", "modelUsed": "<string\|null>", "toolCallCount"?: <int>, "encrypted"?: <bool> }`. Returns `200` `{ "job": RelayJob, "serverTime" }`. |
| `POST /v1/jobs/:id/cancel` | Bearer | Body: `{ "deviceId": "<string>" }`. Marks `queued`/`claimed`/`running` job as `cancelled` (idempotent if already cancelled; `409` if already completed/failed). Returns `200` `{ "job": RelayJob, "serverTime" }`. |
| `GET /v1/jobs/:id` | Bearer | Returns `200` `{ "job": RelayJob, "serverTime" }` (`404` if missing). |
| `GET /v1/jobs?status=...&limit=...` | Bearer | Lists recent jobs ordered `created_at DESC` (optional `status` filter, `limit` default 25, max 100). Returns `200` `{ "jobs": [RelayJob], "serverTime" }`. |

### `RelayJob` Object Shape

```json
{
  "id": "33333333-3333-4333-8333-333333333333",
  "conversationId": "11111111-1111-4111-8111-111111111111",
  "botId": "22222222-2222-4222-8222-222222222222",
  "sourceDeviceId": "iphone-16-pro",
  "hostDeviceId": "mac-mini-m4",
  "status": "queued | claimed | running | completed | failed | cancelled",
  "prompt": "string (<= 2 MiB UTF-8)",
  "encrypted": true,
  "progressText": "string",
  "responseText": "string | null",
  "errorMessage": "string | null",
  "modelUsed": "string | null",
  "toolCallCount": 0,
  "createdAt": "2026-12-24T09:00:00.000Z",
  "updatedAt": "2026-12-24T09:00:00.000Z",
  "claimedAt": "2026-12-24T09:00:02.000Z | null",
  "leaseExpiresAt": "2026-12-24T09:02:02.000Z | null",
  "completedAt": "2026-12-24T09:00:25.000Z | null"
}
```

---

## Local Development & Unit Tests

Run the self-contained unit test suites using Node's built-in `node:test` and `node:sqlite` (executes `migrations/0001_init.sql` and `migrations/0002_agent_relay.sql` against an in-memory SQLite D1 mock):

```bash
cd CloudflareSyncWorker
npm test
# or:
node --test tests/*.test.ts
```

To typecheck after `npm install`:

```bash
npm run typecheck
```

To run the Worker locally with Wrangler:

```bash
npx wrangler dev
```
