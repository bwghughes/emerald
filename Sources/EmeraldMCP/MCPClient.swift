import Foundation

public struct MCPServerCapabilitiesSummary: Sendable {
    public var serverName: String?
    public var serverVersion: String?
    public var tools: [MCPTool]
    public var resources: [MCPResource]
    public var prompts: [MCPPrompt]
}

public actor MCPClient {
    public let config: MCPServerConfig
    private let transport: any MCPTransport
    private var nextID: Int = 1

    public init(config: MCPServerConfig, onLog: @escaping @Sendable (String) -> Void) {
        self.config = config
        switch config.transport {
        case .stdio:
            #if os(macOS)
            self.transport = StdioMCPTransport(config: config, onLog: onLog)
            #else
            self.transport = UnsupportedMCPTransport(message: "Stdio MCP servers are only supported on macOS. Use Streamable HTTP / SSE on iOS.")
            #endif
        case .http:
            self.transport = StreamableHTTPMCPTransport(config: config, onLog: onLog)
        }
    }

    public init(config: MCPServerConfig, transport: any MCPTransport) {
        self.config = config
        self.transport = transport
    }

    private func allocateID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    // MARK: - Lifecycle

    public func connectAndDiscover() async throws -> MCPServerCapabilitiesSummary {
        try await transport.start()

        let initParams: JSONValue = .object([
            "protocolVersion": .string("2025-03-26"),
            "capabilities": .object([
                "roots": .object(["listChanged": .bool(false)])
            ]),
            "clientInfo": .object([
                "name": .string("Emerald"),
                "version": .string("1.0.0")
            ])
        ])

        let initResult = try await transport.sendRequest(
            id: allocateID(),
            method: "initialize",
            params: initParams,
            timeoutSeconds: 20
        )

        try? await transport.sendNotification(method: "notifications/initialized", params: .object([:]))

        let serverInfo = initResult.objectValue?["serverInfo"]?.objectValue
        let serverName = serverInfo?["name"]?.stringValue
        let serverVersion = serverInfo?["version"]?.stringValue
        let capabilities = initResult.objectValue?["capabilities"]?.objectValue

        let tools: [MCPTool]
        if capabilities == nil || capabilities?["tools"] != nil {
            tools = (try? await listTools()) ?? []
        } else {
            tools = (try? await listTools()) ?? []
        }

        let resources: [MCPResource]
        if capabilities?["resources"] != nil {
            resources = (try? await listResources()) ?? []
        } else {
            resources = []
        }

        let prompts: [MCPPrompt]
        if capabilities?["prompts"] != nil {
            prompts = (try? await listPrompts()) ?? []
        } else {
            prompts = []
        }

        return MCPServerCapabilitiesSummary(
            serverName: serverName,
            serverVersion: serverVersion,
            tools: tools,
            resources: resources,
            prompts: prompts
        )
    }

    public func disconnect() async {
        await transport.stop()
    }

    // MARK: - Raw JSON-RPC Forwarding (Gateway Proxy)

    public func sendRawRequest(
        method: String,
        params: JSONValue?,
        timeoutSeconds: Double = 60
    ) async throws -> JSONValue {
        try await transport.sendRequest(
            id: allocateID(),
            method: method,
            params: params,
            timeoutSeconds: timeoutSeconds
        )
    }

    public func sendRawNotification(method: String, params: JSONValue?) async throws {
        try await transport.sendNotification(method: method, params: params)
    }

    // MARK: - Tools

    public func listTools() async throws -> [MCPTool] {
        var allTools: [MCPTool] = []
        var cursor: String? = nil

        repeat {
            let params: JSONValue? = cursor.map { .object(["cursor": .string($0)]) } ?? .object([:])
            let result = try await transport.sendRequest(
                id: allocateID(),
                method: "tools/list",
                params: params,
                timeoutSeconds: 20
            )
            if let arr = result.objectValue?["tools"]?.arrayValue {
                for item in arr {
                    guard let obj = item.objectValue,
                          let name = obj["name"]?.stringValue else { continue }
                    let desc = obj["description"]?.stringValue ?? ""
                    let schema = obj["inputSchema"] ?? .object(["type": .string("object"), "properties": .object([:])])
                    allTools.append(MCPTool(
                        serverName: config.name,
                        name: name,
                        description: desc,
                        inputSchema: schema
                    ))
                }
            }
            cursor = result.objectValue?["nextCursor"]?.stringValue
        } while cursor != nil && !cursor!.isEmpty

        return allTools
    }

    public func callTool(name: String, arguments: JSONValue) async throws -> MCPToolCallResult {
        let params: JSONValue = .object([
            "name": .string(name),
            "arguments": arguments
        ])

        let result = try await transport.sendRequest(
            id: allocateID(),
            method: "tools/call",
            params: params,
            timeoutSeconds: 120
        )

        let isError = result.objectValue?["isError"]?.boolValue ?? false
        var parts: [String] = []

        if let contentArr = result.objectValue?["content"]?.arrayValue {
            for item in contentArr {
                guard let obj = item.objectValue else { continue }
                let kind = obj["type"]?.stringValue ?? "text"
                if kind == "text", let txt = obj["text"]?.stringValue {
                    parts.append(txt)
                } else if kind == "resource", let resObj = obj["resource"]?.objectValue {
                    let uri = resObj["uri"]?.stringValue ?? ""
                    if let txt = resObj["text"]?.stringValue {
                        parts.append("[Resource \(uri)]\n\(txt)")
                    } else if let blob = resObj["blob"]?.stringValue {
                        parts.append("[Binary Resource \(uri): \(blob.count) base64 chars]")
                    }
                } else if kind == "image" {
                    let mime = obj["mimeType"]?.stringValue ?? "image/*"
                    parts.append("[Image content (\(mime))]")
                } else {
                    parts.append(item.prettyPrinted())
                }
            }
        } else if let structured = result.objectValue?["structuredContent"] {
            parts.append(structured.prettyPrinted())
        } else {
            parts.append(result.prettyPrinted())
        }

        return MCPToolCallResult(text: parts.joined(separator: "\n"), isError: isError)
    }

    // MARK: - Resources

    public func listResources() async throws -> [MCPResource] {
        let result = try await transport.sendRequest(
            id: allocateID(),
            method: "resources/list",
            params: .object([:]),
            timeoutSeconds: 20
        )
        guard let arr = result.objectValue?["resources"]?.arrayValue else { return [] }
        return arr.compactMap { item in
            guard let obj = item.objectValue,
                  let uri = obj["uri"]?.stringValue else { return nil }
            let name = obj["name"]?.stringValue ?? uri
            return MCPResource(
                serverName: config.name,
                uri: uri,
                name: name,
                description: obj["description"]?.stringValue,
                mimeType: obj["mimeType"]?.stringValue
            )
        }
    }

    public func readResource(uri: String) async throws -> (text: String, mimeType: String?) {
        let result = try await transport.sendRequest(
            id: allocateID(),
            method: "resources/read",
            params: .object(["uri": .string(uri)]),
            timeoutSeconds: 30
        )
        guard let contents = result.objectValue?["contents"]?.arrayValue, !contents.isEmpty else {
            return (result.prettyPrinted(), nil)
        }
        var chunks: [String] = []
        var firstMime: String?
        for item in contents {
            guard let obj = item.objectValue else { continue }
            if firstMime == nil { firstMime = obj["mimeType"]?.stringValue }
            if let text = obj["text"]?.stringValue {
                chunks.append(text)
            } else if let blob = obj["blob"]?.stringValue {
                chunks.append("[Binary data: \(blob.count) base64 chars]")
            }
        }
        return (chunks.joined(separator: "\n\n"), firstMime)
    }

    // MARK: - Prompts

    public func listPrompts() async throws -> [MCPPrompt] {
        let result = try await transport.sendRequest(
            id: allocateID(),
            method: "prompts/list",
            params: .object([:]),
            timeoutSeconds: 20
        )
        guard let arr = result.objectValue?["prompts"]?.arrayValue else { return [] }
        return arr.compactMap { item in
            guard let obj = item.objectValue,
                  let name = obj["name"]?.stringValue else { return nil }
            let args: [MCPPromptArgument] = (obj["arguments"]?.arrayValue ?? []).compactMap { a in
                guard let aObj = a.objectValue,
                      let aName = aObj["name"]?.stringValue else { return nil }
                return MCPPromptArgument(
                    name: aName,
                    description: aObj["description"]?.stringValue,
                    required: aObj["required"]?.boolValue ?? false
                )
            }
            return MCPPrompt(
                serverName: config.name,
                name: name,
                description: obj["description"]?.stringValue,
                arguments: args
            )
        }
    }

    public func getPrompt(name: String, arguments: [String: String]) async throws -> [MCPPromptMessage] {
        var paramsObj: [String: JSONValue] = ["name": .string(name)]
        if !arguments.isEmpty {
            let argVals = arguments.mapValues { JSONValue.string($0) }
            paramsObj["arguments"] = .object(argVals)
        }
        let result = try await transport.sendRequest(
            id: allocateID(),
            method: "prompts/get",
            params: .object(paramsObj),
            timeoutSeconds: 30
        )
        guard let msgs = result.objectValue?["messages"]?.arrayValue else { return [] }
        return msgs.compactMap { m in
            guard let obj = m.objectValue else { return nil }
            let role = obj["role"]?.stringValue ?? "user"
            if let contentObj = obj["content"]?.objectValue {
                if let txt = contentObj["text"]?.stringValue {
                    return MCPPromptMessage(role: role, text: txt)
                }
                if let resText = contentObj["resource"]?.objectValue?["text"]?.stringValue {
                    return MCPPromptMessage(role: role, text: resText)
                }
            } else if let txt = obj["content"]?.stringValue {
                return MCPPromptMessage(role: role, text: txt)
            }
            return nil
        }
    }
}
