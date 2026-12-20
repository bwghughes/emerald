import Foundation
import Observation

public protocol MCPServerConfigStore: Sendable {
    var mcpServersURL: URL { get }
    func loadMCPServers() -> [MCPServerConfig]
    func loadMCPServersRawJSON() -> String
    func saveMCPServers(_ configs: [MCPServerConfig]) throws
    func saveMCPServersRawJSON(_ json: String) throws -> [MCPServerConfig]
}

public final class FileMCPServerConfigStore: MCPServerConfigStore, Sendable {
    public let mcpServersURL: URL

    public init(fileURL: URL) {
        self.mcpServersURL = fileURL
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
    }

    public func loadMCPServers() -> [MCPServerConfig] {
        guard let data = try? Data(contentsOf: mcpServersURL),
              let decoded = try? MCPServersFile.decodeConfigs(from: data) else {
            return []
        }
        return decoded
    }

    public func loadMCPServersRawJSON() -> String {
        if let data = try? Data(contentsOf: mcpServersURL),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        let empty = (try? MCPServersFile.encodeConfigs([]))
            .flatMap { String(data: $0, encoding: .utf8) }
        return empty ?? "{\n  \"mcpServers\" : {\n  }\n}"
    }

    public func saveMCPServers(_ configs: [MCPServerConfig]) throws {
        let data = try MCPServersFile.encodeConfigs(configs)
        try data.write(to: mcpServersURL, options: .atomic)
    }

    public func saveMCPServersRawJSON(_ json: String) throws -> [MCPServerConfig] {
        guard let data = json.data(using: .utf8) else {
            throw NSError(domain: "EmeraldMCP.Store", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 JSON"])
        }
        let configs = try MCPServersFile.decodeConfigs(from: data)
        let normalizedData = try MCPServersFile.encodeConfigs(configs)
        try normalizedData.write(to: mcpServersURL, options: .atomic)
        return configs
    }
}

@MainActor
@Observable
public final class MCPManager {
    public private(set) var servers: [MCPServerRuntimeState] = []
    public var lastJSONError: String?

    private let store: any MCPServerConfigStore
    private var clients: [String: MCPClient] = [:]
    /// Managed bot MCP servers (such as Starling Banking) live in memory only so Keychain secrets never touch mcp_servers.json.
    public private(set) var managedServerNames: Set<String> = []

    public init(store: any MCPServerConfigStore) {
        self.store = store
        let configs = store.loadMCPServers()
        self.servers = configs.map { MCPServerRuntimeState(config: $0) }
    }

    // MARK: - Aggregated Primitives

    public var connectedServerCount: Int {
        servers.filter { $0.connectionState.isConnected }.count
    }

    public func activeTools(excluding disabledServers: Set<String> = []) -> [MCPTool] {
        servers
            .filter { $0.config.enabled && $0.connectionState.isConnected && !disabledServers.contains($0.config.name) }
            .flatMap(\.tools)
    }

    public func activeResources(excluding disabledServers: Set<String> = []) -> [MCPResource] {
        servers
            .filter { $0.config.enabled && $0.connectionState.isConnected && !disabledServers.contains($0.config.name) }
            .flatMap(\.resources)
    }

    public func activePrompts(excluding disabledServers: Set<String> = []) -> [MCPPrompt] {
        servers
            .filter { $0.config.enabled && $0.connectionState.isConnected && !disabledServers.contains($0.config.name) }
            .flatMap(\.prompts)
    }

    public func tool(forQualifiedName qualifiedName: String) -> MCPTool? {
        for srv in servers where srv.connectionState.isConnected {
            if let found = srv.tools.first(where: { $0.qualifiedName == qualifiedName }) {
                return found
            }
        }
        return nil
    }

    public func serverConfig(named name: String) -> MCPServerConfig? {
        servers.first(where: { $0.config.name == name })?.config
    }

    // MARK: - Connection Management

    public func connectAllEnabled() async {
        for srv in servers where srv.config.enabled {
            await connectServer(named: srv.config.name)
        }
    }

    public func connectServer(named name: String) async {
        guard let idx = servers.firstIndex(where: { $0.config.name == name }) else { return }
        let config = servers[idx].config

        // Stop any existing client
        if let existing = clients.removeValue(forKey: name) {
            await existing.disconnect()
        }

        servers[idx].connectionState = .connecting
        servers[idx].tools = []
        servers[idx].resources = []
        servers[idx].prompts = []
        appendLog(serverName: name, line: "[connecting...]")

        let client = MCPClient(config: config) { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendLog(serverName: name, line: line)
            }
        }
        clients[name] = client

        do {
            let summary = try await client.connectAndDiscover()
            guard let currentIdx = servers.firstIndex(where: { $0.config.name == name }) else { return }
            servers[currentIdx].connectionState = .connected
            servers[currentIdx].serverInfoName = summary.serverName
            servers[currentIdx].serverInfoVersion = summary.serverVersion
            servers[currentIdx].tools = summary.tools
            servers[currentIdx].resources = summary.resources
            servers[currentIdx].prompts = summary.prompts
            appendLog(
                serverName: name,
                line: "[connected: \(summary.tools.count) tools, \(summary.resources.count) resources, \(summary.prompts.count) prompts]"
            )
        } catch {
            clients.removeValue(forKey: name)
            await client.disconnect()
            if let currentIdx = servers.firstIndex(where: { $0.config.name == name }) {
                servers[currentIdx].connectionState = .failed(error.localizedDescription)
                appendLog(serverName: name, line: "[error: \(error.localizedDescription)]")
            }
        }
    }

    public func disconnectServer(named name: String) async {
        if let existing = clients.removeValue(forKey: name) {
            await existing.disconnect()
        }
        if let idx = servers.firstIndex(where: { $0.config.name == name }) {
            servers[idx].connectionState = .disconnected
            servers[idx].tools = []
            servers[idx].resources = []
            servers[idx].prompts = []
            appendLog(serverName: name, line: "[disconnected]")
        }
    }

    public func disconnectAll() async {
        let allClients = clients
        clients.removeAll()
        for (_, client) in allClients {
            await client.disconnect()
        }
        for i in servers.indices {
            servers[i].connectionState = .disconnected
            servers[i].tools = []
            servers[i].resources = []
            servers[i].prompts = []
        }
    }

    // MARK: - Tool, Resource & Prompt Execution

    public func callTool(serverName: String, toolName: String, argumentsJSON: String) async throws -> MCPToolCallResult {
        guard let client = clients[serverName] else {
            throw MCPTransportError.connectionClosed("MCP server '\(serverName)' is not connected")
        }
        let parsedArgs: JSONValue
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            parsedArgs = .object([:])
        } else if let val = JSONValue.parse(trimmed), case .object = val {
            parsedArgs = val
        } else {
            parsedArgs = .object([:])
        }
        return try await client.callTool(name: toolName, arguments: parsedArgs)
    }

    public func readResource(serverName: String, uri: String) async throws -> (text: String, mimeType: String?) {
        guard let client = clients[serverName] else {
            throw MCPTransportError.connectionClosed("MCP server '\(serverName)' is not connected")
        }
        return try await client.readResource(uri: uri)
    }

    public func getPrompt(serverName: String, name: String, arguments: [String: String]) async throws -> [MCPPromptMessage] {
        guard let client = clients[serverName] else {
            throw MCPTransportError.connectionClosed("MCP server '\(serverName)' is not connected")
        }
        return try await client.getPrompt(name: name, arguments: arguments)
    }

    // MARK: - CRUD & Claude-Compatible JSON Sync

    public func upsertServer(_ config: MCPServerConfig, originalName: String? = nil) async {
        let oldName = originalName ?? config.name
        if oldName != config.name {
            await disconnectServer(named: oldName)
            servers.removeAll { $0.config.name == oldName }
        }

        if let idx = servers.firstIndex(where: { $0.config.name == config.name }) {
            servers[idx].config = config
        } else {
            servers.append(MCPServerRuntimeState(config: config))
            servers.sort { $0.config.name.localizedCaseInsensitiveCompare($1.config.name) == .orderedAscending }
        }

        persistConfigs()

        if config.enabled {
            await connectServer(named: config.name)
        } else {
            await disconnectServer(named: config.name)
        }
    }

    public func deleteServer(named name: String) async {
        await disconnectServer(named: name)
        servers.removeAll { $0.config.name == name }
        persistConfigs()
    }

    public func setServerEnabled(named name: String, enabled: Bool) async {
        guard let idx = servers.firstIndex(where: { $0.config.name == name }) else { return }
        servers[idx].config.enabled = enabled
        persistConfigs()
        if enabled {
            await connectServer(named: name)
        } else {
            await disconnectServer(named: name)
        }
    }

    public func upsertManagedServer(_ config: MCPServerConfig) async {
        managedServerNames.insert(config.name)
        if let idx = servers.firstIndex(where: { $0.config.name == config.name }) {
            servers[idx].config = config
        } else {
            servers.append(MCPServerRuntimeState(config: config))
            servers.sort { $0.config.name.localizedCaseInsensitiveCompare($1.config.name) == .orderedAscending }
        }
        if config.enabled {
            await connectServer(named: config.name)
        } else {
            await disconnectServer(named: config.name)
        }
    }

    public func removeManagedServer(named name: String) async {
        managedServerNames.remove(name)
        await disconnectServer(named: name)
        servers.removeAll { $0.config.name == name }
    }

    public func serverState(named name: String) -> MCPServerRuntimeState? {
        servers.first(where: { $0.config.name == name })
    }

    public static func locateBundledBinary(named binaryName: String) -> String? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent(binaryName))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(binaryName)"))

        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent(".build/release/\(binaryName)"))
        candidates.append(cwd.appendingPathComponent(".build/debug/\(binaryName)"))
        candidates.append(cwd.appendingPathComponent("dist/Emerald.app/Contents/MacOS/\(binaryName)"))

        for url in candidates {
            if fm.isExecutableFile(atPath: url.path) {
                return url.path
            }
        }
        return nil
    }

    public func exportRawJSON() -> String {
        let userConfigs = servers.map(\.config).filter { !managedServerNames.contains($0.name) }
        if let data = try? MCPServersFile.encodeConfigs(userConfigs),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return store.loadMCPServersRawJSON()
    }

    public func applyRawJSON(_ json: String) async -> Bool {
        do {
            let newConfigs = try store.saveMCPServersRawJSON(json)
            lastJSONError = nil

            let newNames = Set(newConfigs.map(\.name))
            for existing in servers where !managedServerNames.contains(existing.config.name) && !newNames.contains(existing.config.name) {
                await disconnectServer(named: existing.config.name)
            }

            let managedStates = servers.filter { managedServerNames.contains($0.config.name) }
            let oldByName = Dictionary(uniqueKeysWithValues: servers.map { ($0.config.name, $0) })
            let userStates = newConfigs.map { cfg -> MCPServerRuntimeState in
                if var existing = oldByName[cfg.name] {
                    existing.config = cfg
                    return existing
                }
                return MCPServerRuntimeState(config: cfg)
            }
            servers = (managedStates + userStates).sorted {
                $0.config.name.localizedCaseInsensitiveCompare($1.config.name) == .orderedAscending
            }

            for cfg in newConfigs {
                if cfg.enabled {
                    await connectServer(named: cfg.name)
                } else {
                    await disconnectServer(named: cfg.name)
                }
            }
            return true
        } catch {
            lastJSONError = error.localizedDescription
            return false
        }
    }

    public var configFileURL: URL {
        store.mcpServersURL
    }

    private func persistConfigs() {
        let userConfigs = servers.map(\.config).filter { !managedServerNames.contains($0.name) }
        try? store.saveMCPServers(userConfigs)
    }

    private func appendLog(serverName: String, line: String) {
        guard let idx = servers.firstIndex(where: { $0.config.name == serverName }) else { return }
        servers[idx].logs.append(line)
        if servers[idx].logs.count > 200 {
            servers[idx].logs.removeFirst(servers[idx].logs.count - 200)
        }
    }
}
