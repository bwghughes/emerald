import Foundation

// MARK: - Dynamic JSON Value

public enum JSONValue: Codable, Hashable, Sendable {
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .integer(i)
        } else if let d = try? container.decode(Double.self) {
            self = .number(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .integer(let i): try container.encode(i)
        case .number(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .null: try container.encodeNil()
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .integer(let i): return Int(i)
        case .number(let d): return Int(d)
        default: return nil
        }
    }

    public func prettyPrinted() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    public static func parse(_ jsonString: String) -> JSONValue? {
        guard let data = jsonString.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}

// MARK: - MCP Server Configuration (Claude Desktop mcpServers JSON Compatible)

public enum MCPTransportType: String, Codable, CaseIterable, Identifiable, Sendable {
    case stdio
    case http

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .stdio: return "Stdio (Local Command)"
        case .http: return "Streamable HTTP / SSE"
        }
    }

    public static var supportedOnCurrentPlatform: [MCPTransportType] {
        #if os(macOS)
        return [.stdio, .http]
        #else
        return [.http]
        #endif
    }

    public static var defaultForCurrentPlatform: MCPTransportType {
        #if os(macOS)
        return .stdio
        #else
        return .http
        #endif
    }
}

public enum MCPServerApprovalOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case inheritGlobal = "inherit"
    case alwaysAsk = "ask"
    case autoApprove = "auto"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .inheritGlobal: return "Use Global Setting"
        case .alwaysAsk: return "Always Ask"
        case .autoApprove: return "Auto-Approve Server Tools"
        }
    }
}

public struct MCPServerConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var enabled: Bool
    public var transport: MCPTransportType
    // Stdio fields
    public var command: String
    public var args: [String]
    public var env: [String: String]
    public var workingDirectory: String?
    // HTTP / SSE fields
    public var url: String
    public var headers: [String: String]
    // Approval override
    public var approvalOverride: MCPServerApprovalOverride

    public init(
        name: String,
        enabled: Bool = true,
        transport: MCPTransportType = MCPTransportType.defaultForCurrentPlatform,
        command: String = "",
        args: [String] = [],
        env: [String: String] = [:],
        workingDirectory: String? = nil,
        url: String = "",
        headers: [String: String] = [:],
        approvalOverride: MCPServerApprovalOverride = .inheritGlobal
    ) {
        self.name = name
        self.enabled = enabled
        self.transport = transport
        self.command = command
        self.args = args
        self.env = env
        self.workingDirectory = workingDirectory
        self.url = url
        self.headers = headers
        self.approvalOverride = approvalOverride
    }
}

/// Claude Desktop / Cursor compatible `mcpServers` JSON wrapper.
public struct MCPServersFile: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var command: String?
        public var args: [String]?
        public var env: [String: String]?
        public var cwd: String?
        public var url: String?
        public var headers: [String: String]?
        public var transport: String?
        public var disabled: Bool?
        public var approval: String?

        public init(from config: MCPServerConfig) {
            if config.transport == .stdio {
                self.command = config.command
                self.args = config.args.isEmpty ? nil : config.args
                self.env = config.env.isEmpty ? nil : config.env
                self.cwd = (config.workingDirectory?.isEmpty == false) ? config.workingDirectory : nil
                self.url = nil
                self.headers = nil
                self.transport = nil
            } else {
                self.command = nil
                self.args = nil
                self.env = nil
                self.cwd = nil
                self.url = config.url
                self.headers = config.headers.isEmpty ? nil : config.headers
                self.transport = "http"
            }
            self.disabled = config.enabled ? nil : true
            self.approval = config.approvalOverride == .inheritGlobal ? nil : config.approvalOverride.rawValue
        }

        public func toConfig(name: String) -> MCPServerConfig {
            let inferredTransport: MCPTransportType
            if let t = transport?.lowercased() {
                inferredTransport = (t == "http" || t == "sse" || t == "streamable-http") ? .http : .stdio
            } else if let u = url, !u.isEmpty, (command?.isEmpty ?? true) {
                inferredTransport = .http
            } else {
                inferredTransport = .stdio
            }

            let approvalOverride = approval.flatMap(MCPServerApprovalOverride.init(rawValue:)) ?? .inheritGlobal
            return MCPServerConfig(
                name: name,
                enabled: !(disabled ?? false),
                transport: inferredTransport,
                command: command ?? "",
                args: args ?? [],
                env: env ?? [:],
                workingDirectory: cwd,
                url: url ?? "",
                headers: headers ?? [:],
                approvalOverride: approvalOverride
            )
        }
    }

    public var mcpServers: [String: Entry]

    public init(mcpServers: [String: Entry] = [:]) {
        self.mcpServers = mcpServers
    }

    public static func encodeConfigs(_ configs: [MCPServerConfig]) throws -> Data {
        var dict: [String: Entry] = [:]
        for cfg in configs {
            dict[cfg.name] = Entry(from: cfg)
        }
        let file = MCPServersFile(mcpServers: dict)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    public static func decodeConfigs(from data: Data) throws -> [MCPServerConfig] {
        let file = try JSONDecoder().decode(MCPServersFile.self, from: data)
        return file.mcpServers
            .map { name, entry in entry.toConfig(name: name) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - MCP Runtime Primitives

public struct MCPTool: Identifiable, Hashable, Sendable {
    public var id: String { qualifiedName }
    public var serverName: String
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(serverName: String, name: String, description: String, inputSchema: JSONValue) {
        self.serverName = serverName
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    /// Safe OpenAI function name: `mcp_<sanitizedServer>__<sanitizedTool>`
    public var qualifiedName: String {
        let s = Self.sanitizeIdentifier(serverName)
        let t = Self.sanitizeIdentifier(name)
        return "\(s)__\(t)"
    }

    public static func sanitizeIdentifier(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(mapped)
        return str.isEmpty ? "unnamed" : str
    }
}

public struct MCPResource: Identifiable, Hashable, Sendable {
    public var id: String { "\(serverName)::\(uri)" }
    public var serverName: String
    public var uri: String
    public var name: String
    public var description: String?
    public var mimeType: String?

    public init(serverName: String, uri: String, name: String, description: String? = nil, mimeType: String? = nil) {
        self.serverName = serverName
        self.uri = uri
        self.name = name
        self.description = description
        self.mimeType = mimeType
    }
}

public struct MCPPromptArgument: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var description: String?
    public var required: Bool

    public init(name: String, description: String? = nil, required: Bool = false) {
        self.name = name
        self.description = description
        self.required = required
    }
}

public struct MCPPrompt: Identifiable, Hashable, Sendable {
    public var id: String { "\(serverName)::\(name)" }
    public var serverName: String
    public var name: String
    public var description: String?
    public var arguments: [MCPPromptArgument]

    public init(serverName: String, name: String, description: String? = nil, arguments: [MCPPromptArgument] = []) {
        self.serverName = serverName
        self.name = name
        self.description = description
        self.arguments = arguments
    }
}

public struct MCPPromptMessage: Hashable, Sendable {
    public var role: String
    public var text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

public struct MCPToolCallResult: Hashable, Sendable {
    public var text: String
    public var isError: Bool

    public init(text: String, isError: Bool) {
        self.text = text
        self.isError = isError
    }
}

public enum MCPConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case failed(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting..."
        case .connected: return "Connected"
        case .failed(let err): return "Error: \(err)"
        }
    }
}

public struct MCPServerRuntimeState: Identifiable, Sendable {
    public var id: String { config.name }
    public var config: MCPServerConfig
    public var connectionState: MCPConnectionState
    public var serverInfoName: String?
    public var serverInfoVersion: String?
    public var tools: [MCPTool]
    public var resources: [MCPResource]
    public var prompts: [MCPPrompt]
    public var logs: [String]

    public init(
        config: MCPServerConfig,
        connectionState: MCPConnectionState = .disconnected,
        serverInfoName: String? = nil,
        serverInfoVersion: String? = nil,
        tools: [MCPTool] = [],
        resources: [MCPResource] = [],
        prompts: [MCPPrompt] = [],
        logs: [String] = []
    ) {
        self.config = config
        self.connectionState = connectionState
        self.serverInfoName = serverInfoName
        self.serverInfoVersion = serverInfoVersion
        self.tools = tools
        self.resources = resources
        self.prompts = prompts
        self.logs = logs
    }
}

// MARK: - Remote Streamable HTTP / SSE Gateway Discovery Models

public struct RemoteMCPGatewayServerInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var endpointPath: String
    public var sseEndpointPath: String
    public var toolCount: Int
    public var resourceCount: Int
    public var promptCount: Int

    public init(
        name: String,
        endpointPath: String,
        sseEndpointPath: String,
        toolCount: Int,
        resourceCount: Int,
        promptCount: Int
    ) {
        self.name = name
        self.endpointPath = endpointPath
        self.sseEndpointPath = sseEndpointPath
        self.toolCount = toolCount
        self.resourceCount = resourceCount
        self.promptCount = promptCount
    }
}

public struct RemoteMCPGatewayDiscoveryResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var service: String
    public var servers: [RemoteMCPGatewayServerInfo]

    public init(
        ok: Bool = true,
        service: String = "emerald-mcp-gateway",
        servers: [RemoteMCPGatewayServerInfo]
    ) {
        self.ok = ok
        self.service = service
        self.servers = servers
    }
}
