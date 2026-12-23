# Emerald

Native macOS SwiftUI chat app with full **Model Context Protocol (MCP)** integration and built-in support for **minillm** (`http://192.168.0.59:8080`) and any OpenAI-compatible server.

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
- **Native macOS Chat UX**:
  - Persistent local history (`~/Library/Application Support/Emerald/`), sidebar search (`⌘K`), rename, delete, and Markdown/JSON export (`⇧⌘E`).
  - Streaming Markdown with syntax-highlighted copyable code blocks and tables.
  - Local file attachments (drag-and-drop or file picker), editable system prompt presets, per-chat parameter/MCP inspector (`⌥⌘I`), message edit-and-rerun, and regenerate.

## Reusable Swift Package Libraries (macOS 15+ & iOS 18+)

Add `https://github.com/bwghughes/emerald.git` as a Swift Package dependency and import only the library products you need:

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
