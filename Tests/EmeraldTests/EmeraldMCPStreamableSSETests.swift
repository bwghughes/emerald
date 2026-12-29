import Foundation
import Testing
@testable import EmeraldMCP

// MARK: - In-Memory Mock Upstream MCP Server Transport

private actor MockUpstreamMCPTransport: MCPTransport {
    private var started = false

    func start() async throws {
        started = true
    }

    func sendRequest(
        id: Int,
        method: String,
        params: JSONValue?,
        timeoutSeconds: Double
    ) async throws -> JSONValue {
        guard started else {
            throw MCPTransportError.connectionClosed("Mock upstream not started")
        }

        switch method {
        case "initialize":
            return .object([
                "protocolVersion": .string("2025-03-26"),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                    "resources": .object(["listChanged": .bool(false)]),
                    "prompts": .object(["listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string("mock-starling-server"),
                    "version": .string("2.1.0")
                ])
            ])

        case "tools/list":
            return .object([
                "tools": .array([
                    .object([
                        "name": .string("get_pot_balance"),
                        "description": .string("Returns the current balance of a Starling pot."),
                        "inputSchema": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "pot": .object(["type": .string("string")])
                            ]),
                            "required": .array([.string("pot")])
                        ])
                    ])
                ])
            ])

        case "tools/call":
            let name = params?.objectValue?["name"]?.stringValue ?? ""
            let args = params?.objectValue?["arguments"]?.objectValue ?? [:]
            if name == "get_pot_balance" {
                let pot = args["pot"]?.stringValue ?? "Main"
                return .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string("Pot '\(pot)' balance: £1,250.00")
                        ])
                    ]),
                    "isError": .bool(false)
                ])
            }
            return .object([
                "content": .array([
                    .object(["type": .string("text"), "text": .string("Unknown tool: \(name)")])
                ]),
                "isError": .bool(true)
            ])

        case "resources/list":
            return .object([
                "resources": .array([
                    .object([
                        "uri": .string("starling://pots/summary"),
                        "name": .string("Pots Summary"),
                        "description": .string("Markdown summary of all Starling pots"),
                        "mimeType": .string("text/markdown")
                    ])
                ])
            ])

        case "resources/read":
            let uri = params?.objectValue?["uri"]?.stringValue ?? ""
            return .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string("text/markdown"),
                        "text": .string("# Starling Pots\n- Bills: £1,250.00")
                    ])
                ])
            ])

        case "prompts/list":
            return .object([
                "prompts": .array([
                    .object([
                        "name": .string("daily_bills_check"),
                        "description": .string("Check upcoming bills"),
                        "arguments": .array([
                            .object([
                                "name": .string("currency"),
                                "description": .string("Currency code"),
                                "required": .bool(false)
                            ])
                        ])
                    ])
                ])
            ])

        case "prompts/get":
            let currency = params?.objectValue?["arguments"]?.objectValue?["currency"]?.stringValue ?? "GBP"
            return .object([
                "messages": .array([
                    .object([
                        "role": .string("user"),
                        "content": .object([
                            "type": .string("text"),
                            "text": .string("Check upcoming bills in \(currency).")
                        ])
                    ])
                ])
            ])

        default:
            throw JSONRPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    func sendNotification(method: String, params: JSONValue?) async throws {}

    func stop() async {
        started = false
    }
}

private final class InMemoryMCPConfigStore: MCPServerConfigStore, @unchecked Sendable {
    let mcpServersURL: URL

    init() {
        self.mcpServersURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-mcp-test-\(UUID().uuidString).json")
    }

    func loadMCPServers() -> [MCPServerConfig] { [] }
    func loadMCPServersRawJSON() -> String { "{\"mcpServers\":{}}" }
    func saveMCPServers(_ configs: [MCPServerConfig]) throws {}
    func saveMCPServersRawJSON(_ json: String) throws -> [MCPServerConfig] { [] }
}

// MARK: - Tests

@Suite("EmeraldMCP Streamable HTTP & SSE Gateway Tests", .serialized)
struct EmeraldMCPStreamableSSETests {

    @Test("SSEByteParser supports multi-line data blocks, CRLF, comments, and event boundaries")
    func sseByteParserMultiLineData() {
        let raw = ": keepalive\r\nevent: message\r\ndata: {\"jsonrpc\":\"2.0\",\r\ndata: \"id\":7,\"result\":{\"ok\":true}}\r\n\r\n"
        var parser = SSEByteParser()
        var frames: [SSEFrame] = []
        for b in raw.utf8 {
            if let f = parser.append(byte: b) {
                frames.append(f)
            }
        }
        if let trailing = parser.finish() {
            frames.append(trailing)
        }

        #expect(frames.count == 1)
        #expect(frames[0].event == "message")
        #expect(frames[0].data == "{\"jsonrpc\":\"2.0\",\n\"id\":7,\"result\":{\"ok\":true}}")
    }

    @Test("Platform transport defaults expose expected transports")
    func platformTransportDefaults() {
        #if os(macOS)
        #expect(MCPTransportType.supportedOnCurrentPlatform == [.stdio, .http])
        #expect(MCPTransportType.defaultForCurrentPlatform == .stdio)
        #else
        #expect(MCPTransportType.supportedOnCurrentPlatform == [.http])
        #expect(MCPTransportType.defaultForCurrentPlatform == .http)
        #endif
    }

    #if os(macOS)
    @MainActor
    private func makeConnectedGateway(
        serverName: String = "starling-banking",
        bearerToken: String? = "test-secret-token-123"
    ) async throws -> (MCPManager, MCPStreamableHTTPGateway, UInt16) {
        let manager = MCPManager(store: InMemoryMCPConfigStore())
        let config = MCPServerConfig(
            name: serverName,
            enabled: true,
            transport: .stdio,
            command: "/usr/bin/true"
        )
        // Register server without launching a real binary, then connect using our mock upstream transport.
        var disabledCfg = config
        disabledCfg.enabled = false
        await manager.upsertManagedServer(disabledCfg)
        await manager.connectServer(named: serverName, using: MockUpstreamMCPTransport())

        let state = manager.serverState(named: serverName)
        #expect(state?.connectionState == .connected)
        #expect(state?.tools.count == 1)

        let gateway = MCPStreamableHTTPGateway(
            mcpManager: manager,
            port: 0,
            bearerToken: bearerToken
        )
        try await gateway.start()
        let port = try #require(gateway.actualPort)
        #expect(gateway.isRunning)
        return (manager, gateway, port)
    }

    @Test("GET /mcp/servers discovery works with valid Bearer token and rejects unauthorized callers with 401")
    func gatewayDiscoveryAndBearerAuth() async throws {
        let token = "emerald-gateway-token-xyz"
        let (manager, gateway, port) = try await makeConnectedGateway(bearerToken: token)
        defer {
            gateway.stop()
        }

        let baseURL = "http://127.0.0.1:\(port)"

        // 1) Missing token -> 401
        do {
            _ = try await manager.fetchRemoteGatewayServers(baseURL: baseURL, bearerToken: nil)
            Issue.record("Expected 401 Unauthorized when Bearer token is missing")
        } catch let MCPTransportError.httpError(status, _) {
            #expect(status == 401)
        }

        // 2) Wrong token -> 401
        do {
            _ = try await manager.fetchRemoteGatewayServers(baseURL: baseURL, bearerToken: "wrong-token")
            Issue.record("Expected 401 Unauthorized when Bearer token is wrong")
        } catch let MCPTransportError.httpError(status, _) {
            #expect(status == 401)
        }

        // 3) Valid token -> discovers connected server metadata
        let discovered = try await manager.fetchRemoteGatewayServers(baseURL: baseURL, bearerToken: token)
        #expect(discovered.count == 1)
        let info = try #require(discovered.first)
        #expect(info.name == "starling-banking")
        #expect(info.endpointPath == "/mcp/starling-banking")
        #expect(info.sseEndpointPath == "/mcp/starling-banking/sse")
        #expect(info.toolCount == 1)
        #expect(info.resourceCount == 1)
        #expect(info.promptCount == 1)

        await manager.disconnectAll()
    }

    @Test("Streamable HTTP POST /mcp/<name> streams SSE and supports full MCP discovery & execution end-to-end")
    func streamableHTTPSSEEndToEnd() async throws {
        let token = "streamable-secret-456"
        let (manager, gateway, port) = try await makeConnectedGateway(bearerToken: token)
        defer {
            gateway.stop()
        }

        let endpointURL = "http://127.0.0.1:\(port)/mcp/starling-banking"

        // Verify raw POST with Accept: text/event-stream returns text/event-stream + Mcp-Session-Id
        var rawReq = URLRequest(url: URL(string: endpointURL)!)
        rawReq.httpMethod = "POST"
        rawReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        rawReq.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        rawReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        rawReq.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        let (rawData, rawResp) = try await URLSession.shared.data(for: rawReq)
        let httpResp = try #require(rawResp as? HTTPURLResponse)
        #expect(httpResp.statusCode == 200)
        #expect((httpResp.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("text/event-stream"))
        #expect(!(httpResp.value(forHTTPHeaderField: "Mcp-Session-Id") ?? "").isEmpty)
        let rawBody = String(decoding: rawData, as: UTF8.self)
        #expect(rawBody.contains("event: message"))
        #expect(rawBody.contains("\"id\":1"))

        // Full end-to-end MCPClient over StreamableHTTPMCPTransport
        let remoteConfig = MCPServerConfig(
            name: "starling-banking",
            enabled: true,
            transport: .http,
            url: endpointURL,
            headers: ["Authorization": "Bearer \(token)"]
        )
        let client = MCPClient(config: remoteConfig) { _ in }
        let summary = try await client.connectAndDiscover()

        #expect(summary.serverName == "mock-starling-server")
        #expect(summary.serverVersion == "2.1.0")
        #expect(summary.tools.map(\.name) == ["get_pot_balance"])
        #expect(summary.resources.map(\.uri) == ["starling://pots/summary"])
        #expect(summary.prompts.map(\.name) == ["daily_bills_check"])

        let toolResult = try await client.callTool(
            name: "get_pot_balance",
            arguments: .object(["pot": .string("Bills")])
        )
        #expect(!toolResult.isError)
        #expect(toolResult.text.contains("Pot 'Bills' balance: £1,250.00"))

        let resource = try await client.readResource(uri: "starling://pots/summary")
        #expect(resource.mimeType == "text/markdown")
        #expect(resource.text.contains("Bills: £1,250.00"))

        let promptMsgs = try await client.getPrompt(name: "daily_bills_check", arguments: ["currency": "GBP"])
        #expect(promptMsgs.count == 1)
        #expect(promptMsgs[0].text.contains("GBP"))

        await client.disconnect()
        await manager.disconnectAll()
    }

    @Test("Legacy SSE GET /mcp/<name>/sse -> event: endpoint -> POST /messages works end-to-end via MCPClient")
    func legacySSEEndToEnd() async throws {
        let token = "legacy-sse-secret-789"
        let (manager, gateway, port) = try await makeConnectedGateway(bearerToken: token)
        defer {
            gateway.stop()
        }

        let sseURL = "http://127.0.0.1:\(port)/mcp/starling-banking/sse"
        let remoteConfig = MCPServerConfig(
            name: "starling-banking",
            enabled: true,
            transport: .http,
            url: sseURL,
            headers: ["Authorization": "Bearer \(token)"]
        )

        let client = MCPClient(config: remoteConfig) { _ in }
        let summary = try await client.connectAndDiscover()

        #expect(summary.serverName == "mock-starling-server")
        #expect(summary.tools.map(\.name) == ["get_pot_balance"])
        #expect(summary.resources.count == 1)
        #expect(summary.prompts.count == 1)

        let toolResult = try await client.callTool(
            name: "get_pot_balance",
            arguments: .object(["pot": .string("Holidays")])
        )
        #expect(!toolResult.isError)
        #expect(toolResult.text.contains("Pot 'Holidays' balance: £1,250.00"))

        await client.disconnect()
        await manager.disconnectAll()
    }
    #endif
}
