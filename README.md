# Emerald

Native **macOS 15+ & iOS 18+ SwiftUI** personal AI agent with full **Model Context Protocol (MCP)** integration, self-hosted **Cloudflare Worker + D1 sync & Mac mini Host Relay**, and built-in support for **minillm** (`http://192.168.0.59:8080`), Apple On-Device Foundation Models, and cloud frontier providers.

## Features

- **Configurable Endpoints (`Settings → Models & Endpoints`)**:
  - Pre-configured with **minillm** (`http://192.168.0.59:8080`).
  - Supports multiple saved OpenAI-compatible endpoint profiles with optional API keys.
  - Auto-discovers models from `/v1/models` with manual model override.
  - Smart URL normalization (pasting `/status`, `/v1`, or `/v1/chat/completions` automatically resolves cleanly).
- **Live minillm Telemetry & Reasoning**:
  - Live toolbar status pill and detail popover backed by `/v1/status` (decode tok/s, context window, prompt cache hit rate, memory footprint, queue state, and one-click link to `/status`). Gracefully falls back for non-minillm OpenAI endpoints.
  - Collapsible **Thinking** blocks for `reasoning_content` / `<think>` tokens and per-message `tok/s` & cache metrics.
- **Full MCP Client (`Settings → MCP Servers`)**:
  - Supports both **stdio** (local subprocess commands like `npx`, `uvx`, `python3`, binaries) and **Streamable HTTP / SSE** servers.
  - Exposes **Tools** (agentic tool-calling loop with inline Allow Once / Always Allow / Deny approval cards + global/per-server auto-approve), **Resources** (picker to attach into messages), and **Prompts** (picker + argument form).
  - Dual editing modes: native Settings UI **and** Claude-Desktop-compatible `mcpServers` JSON editor.
- **Built-in Bots & Starling Bank MCP (`LHS Sidebar → Bots → Banking`)**:
  - Dedicated **Bots** section on the left-hand sidebar (`General`, **Banking**, **Mail**, plus custom bots).
  - Bundled **`StarlingMCPServer`** built with the official **Swift MCP SDK 1.0** (`modelcontextprotocol/swift-sdk`) and Apple **`FoundationModels.Generable` / `FoundationModels.Tool`**, implementing the Pot Watch PRD (read-only Starling API v2, integer-pence math, `Europe/London` calendar + gov.uk England & Wales bank holidays, 14 Dec `RETRYING` fix, payday roll, arrears, watch-list, bills calendar, 15-second digest, and local bill rules — no emailing).
  - **Banking Bot Settings**: stores your read-only Starling Bank Personal Access Token strictly in **macOS Keychain** (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never written to disk JSON), with watched Space name, payday day/override, sandbox toggle, and live Starling connection test.
- **Multi-Account Google Mail MCP (`Settings → Email (Gmail)` + Multi-Bot Access)**:
  - Bundled **`GmailMCPServer`** built with **Swift MCP SDK 1.0** + **`FoundationModels.Generable`** supporting **multiple Personal Gmail (`@gmail.com`) and Google Workspace** accounts simultaneously via RFC 8252 PKCE loopback OAuth 2.0 (tokens & client secrets stored strictly in device-only **macOS Keychain**), with one-click OAuth client reuse for adding extra accounts in seconds.
  - **Centralized Accounts, Per-Bot Scoping**: add your Personal & Workspace accounts once in `Settings → Email (Gmail)`, then independently configure every Bot (`Mail`, `General`, `Banking`, or custom bots) to access **All Accounts** or **Selected Accounts Only**, with **Read-Only** vs **Read & Draft / Full** permissions enforced at the MCP server layer.
- **Scheduled Tasks & Background Automation (`⌘T` / `Settings → Schedules`)**:
  - Automate any Bot (`Banking`, `Mail`, `General`, or custom bots) on **Daily**, **Weekdays**, **Weekly**, **Every N Minutes**, **One-Time**, or **5-field Cron** schedules.
  - Includes 1-click templates (*Morning Pot Watch Digest*, *Weekday Inbox Triage*, *Weekly Bills & Invoices Audit*, *Hourly Urgent Email Check*), unattended MCP tool safety policies (read-only by default), headless background execution with QoS failover, run history linked to chats, and optional macOS notifications.
- **Agent Brain (`Settings → Agent Brain` on macOS & iOS)**:
  - **Context-Window Compaction**: automatically summarizes older turns and trims verbose MCP tool output using `minillm`'s live context window (plus one-click **Compact Context Now** in Chat Inspector).
  - **Plain-Markdown Memory & Standing Orders**: human-readable `.md` memory and standing orders per bot & globally, synced via Cloudflare D1, with a nightly **"Dreaming" consolidation** preset (`02:00 AM` on `minillm`).
  - **Structured Turn Context & Synced Action Todos**: injects local & `Europe/London` time, standing orders, memory, and top open action items per turn; auto-extracts `- [ ]` checklists into synced Todos.
  - **Scoped Read-Only Research Subagent**: virtual `research_subagent` tool runs multi-step read-only Starling/Gmail lookups in an isolated loop so raw JSON dumps never pollute the main chat.
  - **Declarative Tool Permission Rules**: glob + argument-regex rules evaluated top-to-bottom across `Interactive`, `Scheduled`, and `Remote Relay` contexts (denying sends/mutations in unattended runs by default).
- **Cloudflare Sync & Mac mini Host Relay (`CloudflareSyncWorker/` + `Emerald iOS`)**:
  - Self-hosted Cloudflare Worker + D1 SQLite backend syncing settings, conversations, scheduled tasks/runs, memory docs, and todos using Last-Write-Wins (LWW) + optional client-side **AES-256-GCM** end-to-end encryption.
  - **Mac mini → Cloudflare Relay → iPhone**: iPhone in **Remote Client** mode enqueues prompts (optionally E2E-encrypted) to `/v1/jobs/enqueue`; your always-on Mac mini in **Mac mini Host** mode claims jobs via `/v1/jobs/claim`, runs `minillm` + Starling/Gmail MCP tools with `.remoteRelay` safety rules, streams progress heartbeats, and syncs the completed reply back to iPhone.
  - **Zero Keychain Secret Leakage**: API keys, Starling PATs, Gmail OAuth tokens, and sync/encryption secrets stay strictly in device-only Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
- **Native macOS & iOS 18+ Chat UX**:
  - macOS app (`Sources/Emerald/`) + native iOS/iPadOS app (`Sources/EmeraldiOS/` with adaptive iPhone `TabView` / iPad `NavigationSplitView`, `.ultraThinMaterial` composer, haptic feedback, and `Emerald iOS` Xcode scheme).
  - Persistent local history (`~/Library/Application Support/Emerald/`), search (`⌘K`), rename, delete, and Markdown/JSON export (`⇧⌘E`).
  - Streaming Markdown with syntax-highlighted copyable code blocks and tables.
  - Local file attachments (drag-and-drop or file picker), editable system prompt presets, per-chat parameter/MCP inspector (`⌥⌘I`), message edit-and-rerun, and regenerate.

## Reusable Swift Package Libraries (macOS 15+ & iOS 18+)

Add `https://github.com/bwghughes/emerald.git` as a Swift Package dependency and import only the library products you need:

- **`EmeraldAgent`**: Cross-platform personal-agent runtime primitives (`ContextCompactor`, `AgentMemoryStore` & `MemoryConsolidator`, `AgentTodoStore` & `TurnContextBuilder`, read-only `ResearchSubagent`, and declarative `ToolPermissionEngine`).
- **`EmeraldSync`**: Cross-platform Cloudflare Worker sync & relay client (`CloudflareSyncClient`, `SyncCrypto` HKDF-SHA256 + AES-256-GCM envelope encryption, `SyncRecord`, and `RelayJob` DTOs).
- **`EmeraldMCP`**: Cross-platform MCP client (`StreamableHTTPMCPTransport` on macOS/iOS, `StdioMCPTransport` on macOS), Claude-compatible `mcpServers` JSON codec, `MCPClient`, and `MCPManager`.
- **`EmeraldLLM`**: Multi-provider streaming LLM layer (`LLMClient` for OpenAI/minillm/Gemini/OpenRouter, native `AnthropicClient`, `OnDeviceFoundationModelClient` with `FoundationModels.Tool` bridging, `LLMRouter` with QoS failover policy, and `KeychainStore`).
- **`EmeraldUI`**: Cross-platform SwiftUI card widgets (`MarkdownRendererView`, `NativeTableCardView` with KPI Metric Cards & CSV export, `NativeBulletListCardView`, `NativeOrderedListCardView`, `NativeChecklistCardView`, `NativeCalloutCardView`, `CodeBlockView`, `ThinkingDisclosureView`, and `EmeraldBankingSummaryBanner`).
- **`EmeraldScheduler`**: Cross-platform task scheduling models (`ScheduledTask`, `TaskSchedule`, `ScheduledTaskRun`), 5-field `CronExpression` parser & `ScheduleCalculator`, and `FileScheduledTaskStore`.
- **`StarlingPotEngine`**: Standalone read-only Starling Bank API v2 client, England & Wales bank holiday calendar, penny-exact Pot Watch forecasting engine, and `BillRulesStore`.
- **`GmailEngine`**: Standalone cross-platform Gmail REST API v1 client, RFC 8252 PKCE OAuth 2.0 + token refresh (`Personal` & `Google Workspace`), MIME decoder/composer, and multi-account `GmailAccountRegistry` with per-bot account isolation.

## Build & Run

```bash
# Build dist/Emerald.app (release) and launch it
./scripts/run.sh

# Or build only
./scripts/build-app.sh release

# Run unit & live stdio MCP integration tests
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk swift test
```
