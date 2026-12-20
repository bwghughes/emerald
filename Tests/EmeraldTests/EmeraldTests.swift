import Foundation
import Testing
@testable import EmeraldCore

@Suite("EmeraldCore Tests")
struct EmeraldTests {

    @Test("URL normalization handles /status, /v1, and bare hosts")
    func endpointURLNormalization() {
        #expect(
            EndpointURLNormalizer.normalizeBaseURL("http://192.168.0.59:8080/status")
            == "http://192.168.0.59:8080"
        )
        #expect(
            EndpointURLNormalizer.normalizeBaseURL("http://192.168.0.59:8080/v1/chat/completions/")
            == "http://192.168.0.59:8080"
        )
        #expect(
            EndpointURLNormalizer.normalizeBaseURL("192.168.0.59:8080/v1")
            == "http://192.168.0.59:8080"
        )
        #expect(
            EndpointURLNormalizer.chatCompletionsURL(baseURL: "http://192.168.0.59:8080/status")?.absoluteString
            == "http://192.168.0.59:8080/v1/chat/completions"
        )
        #expect(
            EndpointURLNormalizer.statusAPIURL(baseURL: "http://192.168.0.59:8080/status")?.absoluteString
            == "http://192.168.0.59:8080/v1/status"
        )
        #expect(
            EndpointURLNormalizer.chatCompletionsURL(baseURL: "https://generativelanguage.googleapis.com/v1beta/openai")?.absoluteString
            == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        )
        #expect(
            EndpointURLNormalizer.chatCompletionsURL(baseURL: "https://openrouter.ai/api/v1")?.absoluteString
            == "https://openrouter.ai/api/v1/chat/completions"
        )
        #expect(
            EndpointURLNormalizer.anthropicMessagesURL(baseURL: "https://api.anthropic.com")?.absoluteString
            == "https://api.anthropic.com/v1/messages"
        )
    }

    @Test("Anthropic SSE accumulator parses thinking, text, tool_use deltas, and usage")
    func anthropicSSEAccumulator() {
        var acc = AnthropicSSEAccumulator()
        var reasoning = ""
        var content = ""
        var finishedCalls: [StreamedToolCall] = []
        var metrics: MessageMetrics?

        let lines = [
            "event: message_start",
            "data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":120,\"cache_read_input_tokens\":80}}}",
            "event: content_block_start",
            "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}",
            "event: content_block_delta",
            "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"Checking pot...\"}}",
            "event: content_block_start",
            "data: {\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}",
            "event: content_block_delta",
            "data: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"Let me check.\"}}",
            "event: content_block_start",
            "data: {\"type\":\"content_block_start\",\"index\":2,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_01\",\"name\":\"starling-banking__get_pot_forecast\"}}",
            "event: content_block_delta",
            "data: {\"type\":\"content_block_delta\",\"index\":2,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"forceRefresh\\\":true}\"}}",
            "event: message_delta",
            "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"},\"usage\":{\"output_tokens\":45}}",
            "event: message_stop",
            "data: {\"type\":\"message_stop\"}"
        ]

        for line in lines {
            for ev in acc.processSSELine(line) {
                switch ev {
                case .reasoningDelta(let d): reasoning += d
                case .contentDelta(let d): content += d
                case .metricsUpdated(let m): metrics = m
                case .finished(_, let tcs, let m):
                    finishedCalls = tcs
                    if let m { metrics = m }
                default: break
                }
            }
        }

        #expect(reasoning == "Checking pot...")
        #expect(content == "Let me check.")
        #expect(finishedCalls.count == 1)
        #expect(finishedCalls[0].id == "toolu_01")
        #expect(finishedCalls[0].name == "starling-banking__get_pot_forecast")
        #expect(finishedCalls[0].arguments == "{\"forceRefresh\":true}")
        #expect(metrics?.promptTokens == 120)
        #expect(metrics?.cachedTokens == 80)
        #expect(metrics?.completionTokens == 45)
    }

    @Test("Per-bot routing resolves pinned primary and failover profiles cleanly")
    @MainActor
    func perBotRoutingAndFailoverPolicy() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-qos-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let state = AppState(store: PersistenceStore(baseDirectory: tmp))
        let anthropic = EndpointProfile.presetAnthropic()
        state.settings.endpointProfiles.append(anthropic)

        let urgentBot = BotConfig(
            kind: .custom,
            name: "Urgent Ops",
            subtitle: "High QoS",
            iconName: "bolt.fill",
            systemPrompt: "Respond fast.",
            preferredProfileID: anthropic.id,
            preferredModelOverride: "claude-sonnet-4-6",
            fallbackProfileID: EndpointProfile.defaultMinillmID,
            failoverTimeoutSeconds: 8.0
        )
        state.settings.bots.append(urgentBot)
        state.selectBot(id: urgentBot.id)

        let conv = state.selectedConversation
        #expect(state.effectiveProfile(for: conv).id == anthropic.id)
        #expect(state.effectiveModel(for: conv) == "claude-sonnet-4-6")
        #expect(state.fallbackProfile(for: conv)?.id == EndpointProfile.defaultMinillmID)

        #expect(AppState.isFailoverEligibleError(LLMClientError.httpError(statusCode: 503, body: "Overloaded")) == true)
        #expect(AppState.isFailoverEligibleError(LLMClientError.httpError(statusCode: 429, body: "Rate limit")) == true)
        #expect(AppState.isFailoverEligibleError(LLMClientError.localNetworkBlocked(host: "192.168.0.59")) == true)
        #expect(AppState.isFailoverEligibleError(LLMClientError.cancelled) == false)
        #expect(AppState.isFailoverEligibleError(CancellationError()) == false)
    }

    @Test("SSE parser extracts minillm reasoning_content, content, usage, and timings")
    func sseStreamMinillmReasoningAndTimings() {
        var acc = SSEStreamAccumulator()
        var reasoning = ""
        var content = ""
        var finalMetrics: MessageMetrics?

        let lines = [
            ": admitted slot=0",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"\"},\"finish_reason\":null}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"Let me \"},\"finish_reason\":null}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"think.\"},\"finish_reason\":null}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hello!\"},\"finish_reason\":null}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":30,\"completion_tokens\":12,\"prompt_tokens_details\":{\"cached_tokens\":20},\"completion_tokens_details\":{\"reasoning_tokens\":5}},\"timings\":{\"predicted_per_second\":48.5,\"prompt_per_second\":310.0}}",
            "data: [DONE]"
        ]

        for line in lines {
            for ev in acc.processSSELine(line) {
                switch ev {
                case .reasoningDelta(let d): reasoning += d
                case .contentDelta(let d): content += d
                case .metricsUpdated(let m): finalMetrics = m
                default: break
                }
            }
        }

        #expect(reasoning == "Let me think.")
        #expect(content == "Hello!")
        #expect(finalMetrics?.promptTokens == 30)
        #expect(finalMetrics?.cachedTokens == 20)
        #expect(finalMetrics?.reasoningTokens == 5)
        #expect(abs((finalMetrics?.decodeTokensPerSecond ?? 0) - 48.5) < 0.01)
    }

    @Test("SSE parser splits split <think> tags and merges streaming tool_calls")
    func sseStreamThinkTagSplittingAndToolCalls() {
        var acc = SSEStreamAccumulator()
        var reasoning = ""
        var content = ""
        var finishedToolCalls: [StreamedToolCall] = []

        let lines = [
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"<thi\"}}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"nk>step 1</thi\"}}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"nk>Answer\"}}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"fs__read\",\"arguments\":\"{\\\"path\\\":\"}}]}}]}",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"a.txt\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}",
            "data: [DONE]"
        ]

        for line in lines {
            for ev in acc.processSSELine(line) {
                switch ev {
                case .reasoningDelta(let d): reasoning += d
                case .contentDelta(let d): content += d
                case .finished(_, let tcs, _): finishedToolCalls = tcs
                default: break
                }
            }
        }

        #expect(reasoning == "step 1")
        #expect(content == "Answer")
        #expect(finishedToolCalls.count == 1)
        #expect(finishedToolCalls[0].id == "call_1")
        #expect(finishedToolCalls[0].name == "fs__read")
        #expect(finishedToolCalls[0].arguments == "{\"path\":\"a.txt\"}")
    }

    @Test("Claude-compatible mcpServers JSON round-trips stdio and HTTP servers")
    func mcpServersJSONRoundTrip() throws {
        let inputJSON = """
        {
          "mcpServers": {
            "filesystem": {
              "command": "npx",
              "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"],
              "env": { "NODE_ENV": "production" }
            },
            "remote-docs": {
              "url": "https://example.com/mcp",
              "headers": { "Authorization": "Bearer secret" }
            }
          }
        }
        """

        let configs = try MCPServersFile.decodeConfigs(from: Data(inputJSON.utf8))
        #expect(configs.count == 2)

        let fs = try #require(configs.first { $0.name == "filesystem" })
        #expect(fs.transport == .stdio)
        #expect(fs.command == "npx")
        #expect(fs.args == ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"])
        #expect(fs.env["NODE_ENV"] == "production")

        let remote = try #require(configs.first { $0.name == "remote-docs" })
        #expect(remote.transport == .http)
        #expect(remote.url == "https://example.com/mcp")
        #expect(remote.headers["Authorization"] == "Bearer secret")

        let reEncoded = try MCPServersFile.encodeConfigs(configs)
        let roundTripped = try MCPServersFile.decodeConfigs(from: reEncoded)
        #expect(roundTripped == configs)
    }

    @Test("MarkdownBlockParser parses headings, code blocks, aligned tables, checklists, and lists")
    func markdownBlockParser() {
        let md = """
        # Title

        Hello **world**.

        ```swift
        let x = 42
        ```

        | Name | Amount | Status |
        | :--- | ---: | :---: |
        | Plusnet | £31.99 | RETRYING |

        - [x] Done task
        - [ ] Open task

        - one
        - two
        """
        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks.count == 6)
        #expect(blocks[0] == .heading(id: 0, level: 1, text: "Title"))
        #expect(blocks[2] == .codeBlock(id: 2, language: "swift", code: "let x = 42"))
        #expect(blocks[3] == .table(
            id: 3,
            headers: ["Name", "Amount", "Status"],
            alignments: [.leading, .trailing, .center],
            rows: [["Plusnet", "£31.99", "RETRYING"]]
        ))
        #expect(blocks[4] == .checklist(
            id: 4,
            items: [
                ChecklistItem(isChecked: true, text: "Done task"),
                ChecklistItem(isChecked: false, text: "Open task")
            ]
        ))
    }

    @Test("PersistenceStore saves and loads settings and conversations")
    func persistenceStoreRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = PersistenceStore(baseDirectory: tmp)
        var settings = store.loadSettings()
        #expect(settings.activeProfile.normalizedBaseURL == "http://192.168.0.59:8080")
        settings.globalToolApprovalMode = .autoApproveAll
        try store.saveSettings(settings)

        let reloadedSettings = store.loadSettings()
        #expect(reloadedSettings.globalToolApprovalMode == .autoApproveAll)

        let conv = Conversation(title: "Test Chat", messages: [ChatMessage(role: .user, content: "Hi")])
        try store.saveConversation(conv)
        let loadedConvs = store.loadConversations()
        #expect(loadedConvs.count == 1)
        #expect(loadedConvs.first?.title == "Test Chat")
    }

    @Test("Apple On-Device Foundation Model profile is pre-configured and bridges MCP JSON schemas")
    func appleFoundationModelProfileAndToolBridge() throws {
        let defaults = AppSettings()
        let onDevice = try #require(defaults.endpointProfiles.first(where: { $0.providerKind == .appleFoundationModel }))
        #expect(onDevice.isOnDevice == true)

        // Verify availability check returns a valid state without crashing
        let availability = OnDeviceFoundationModelClient.checkAvailability()
        switch availability {
        case .onDeviceOnline, .offline:
            break
        default:
            Issue.record("Unexpected availability state: \(availability)")
        }

        if #available(macOS 26.0, *) {
            let sampleTool = MCPTool(
                serverName: "starling-banking",
                name: "get_pot_forecast",
                description: "Forecast bills pot to payday",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "watchedSpaceName": .object(["type": .string("string"), "description": .string("Space name")]),
                        "paydayDay": .object(["type": .string("integer")]),
                        "forceRefresh": .object(["type": .string("boolean")])
                    ]),
                    "required": .array([.string("watchedSpaceName")])
                ])
            )
            let bridged = try DynamicMCPFoundationTool(mcpTool: sampleTool) { _, _ in "ok" }
            #expect(bridged.name == "starling-banking__get_pot_forecast")
        }
    }

    @Test("Live stdio MCP client discovers and invokes tools, resources, and prompts")
    func stdioMCPClientEndToEnd() async throws {
        let mockServerScript = """
        import sys, json

        while True:
            line = sys.stdin.readline()
            if not line:
                break
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            if req_id is None:
                continue
            if method == "initialize":
                result = {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {"tools": {}, "resources": {}, "prompts": {}},
                    "serverInfo": {"name": "mock-mcp", "version": "0.1.0"}
                }
            elif method == "tools/list":
                result = {
                    "tools": [{
                        "name": "add_numbers",
                        "description": "Adds two numbers",
                        "inputSchema": {
                            "type": "object",
                            "properties": {"a": {"type": "number"}, "b": {"type": "number"}},
                            "required": ["a", "b"]
                        }
                    }]
                }
            elif method == "tools/call":
                args = msg["params"]["arguments"]
                total = args["a"] + args["b"]
                result = {"content": [{"type": "text", "text": str(total)}], "isError": False}
            elif method == "resources/list":
                result = {"resources": [{"uri": "mem://greeting", "name": "Greeting", "mimeType": "text/plain"}]}
            elif method == "resources/read":
                result = {"contents": [{"uri": "mem://greeting", "mimeType": "text/plain", "text": "Hello from MCP resource!"}]}
            elif method == "prompts/list":
                result = {"prompts": [{"name": "summarize", "description": "Summarize topic", "arguments": [{"name": "topic", "required": True}]}]}
            elif method == "prompts/get":
                topic = msg["params"]["arguments"]["topic"]
                result = {"messages": [{"role": "user", "content": {"type": "text", "text": f"Please summarize {topic}."}}]}
            else:
                result = {}
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "result": result}) + "\\n")
            sys.stdout.flush()
        """

        let config = MCPServerConfig(
            name: "mock",
            enabled: true,
            transport: .stdio,
            command: "/usr/bin/python3",
            args: ["-u", "-c", mockServerScript]
        )

        let client = MCPClient(config: config) { _ in }
        let summary = try await client.connectAndDiscover()
        #expect(summary.serverName == "mock-mcp")
        #expect(summary.tools.count == 1)
        #expect(summary.tools[0].name == "add_numbers")
        #expect(summary.resources.count == 1)
        #expect(summary.prompts.count == 1)

        let toolRes = try await client.callTool(
            name: "add_numbers",
            arguments: .object(["a": .integer(19), "b": .integer(23)])
        )
        #expect(!toolRes.isError)
        #expect(toolRes.text == "42")

        let (resText, mime) = try await client.readResource(uri: "mem://greeting")
        #expect(resText == "Hello from MCP resource!")
        #expect(mime == "text/plain")

        let promptMsgs = try await client.getPrompt(name: "summarize", arguments: ["topic": "Swift"])
        #expect(promptMsgs.first?.text == "Please summarize Swift.")

        await client.disconnect()
    }
}
