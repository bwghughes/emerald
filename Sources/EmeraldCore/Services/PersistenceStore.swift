import Foundation
import EmeraldLLM
import EmeraldMCP

public final class PersistenceStore: MCPServerConfigStore, Sendable {
    public let baseDirectory: URL
    public let settingsURL: URL
    public let mcpServersURL: URL
    public let conversationsDirectory: URL

    public init(baseDirectory: URL? = nil) {
        let root: URL
        if let custom = baseDirectory {
            root = custom
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            root = appSupport.appendingPathComponent("Emerald", isDirectory: true)
        }

        self.baseDirectory = root
        self.settingsURL = root.appendingPathComponent("settings.json")
        self.mcpServersURL = root.appendingPathComponent("mcp_servers.json")
        self.conversationsDirectory = root.appendingPathComponent("conversations", isDirectory: true)

        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: conversationsDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Settings

    public func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        var settings = decoded
        if settings.endpointProfiles.isEmpty {
            let defaultProfile = EndpointProfile.defaultMinillm()
            settings.endpointProfiles = [defaultProfile]
            settings.activeProfileID = defaultProfile.id
        }
        return settings
    }

    public func saveSettings(_ settings: AppSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try data.write(to: settingsURL, options: .atomic)
    }

    // MARK: - MCP Servers (Claude Desktop mcpServers JSON)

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
            throw NSError(domain: "Emerald.Persistence", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 JSON"])
        }
        let configs = try MCPServersFile.decodeConfigs(from: data)
        let normalizedData = try MCPServersFile.encodeConfigs(configs)
        try normalizedData.write(to: mcpServersURL, options: .atomic)
        return configs
    }

    // MARK: - Conversations

    private func conversationURL(for id: UUID) -> URL {
        conversationsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    public func loadConversations() -> [Conversation] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: conversationsDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var loaded: [Conversation] = []
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let conv = try? decoder.decode(Conversation.self, from: data) {
                loaded.append(conv)
            }
        }
        return loaded.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func saveConversation(_ conversation: Conversation) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(conversation)
        try data.write(to: conversationURL(for: conversation.id), options: .atomic)
    }

    public func deleteConversation(id: UUID) {
        try? FileManager.default.removeItem(at: conversationURL(for: id))
    }
}
