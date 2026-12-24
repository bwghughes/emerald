import Foundation
import EmeraldLLM
import EmeraldMCP
import EmeraldSync

public struct SyncLocalMetadata: Codable, Hashable, Sendable {
    public var settingsUpdatedAt: Date?
    public var lastLocalPushAt: Date?
    public var tombstones: [SyncTombstone]
    public var taskUpdatedAtByID: [String: Date]

    public init(
        settingsUpdatedAt: Date? = nil,
        lastLocalPushAt: Date? = nil,
        tombstones: [SyncTombstone] = [],
        taskUpdatedAtByID: [String: Date] = [:]
    ) {
        self.settingsUpdatedAt = settingsUpdatedAt
        self.lastLocalPushAt = lastLocalPushAt
        self.tombstones = tombstones
        self.taskUpdatedAtByID = taskUpdatedAtByID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.settingsUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .settingsUpdatedAt)
        self.lastLocalPushAt = try c.decodeIfPresent(Date.self, forKey: .lastLocalPushAt)
        self.tombstones = try c.decodeIfPresent([SyncTombstone].self, forKey: .tombstones) ?? []
        self.taskUpdatedAtByID = try c.decodeIfPresent([String: Date].self, forKey: .taskUpdatedAtByID) ?? [:]
    }
}

public final class PersistenceStore: MCPServerConfigStore, Sendable {
    public let baseDirectory: URL
    public let settingsURL: URL
    public let mcpServersURL: URL
    public let conversationsDirectory: URL
    public let syncMetadataURL: URL

    public init(baseDirectory: URL? = nil) {
        let root: URL
        if let custom = baseDirectory {
            root = custom
        } else {
            #if os(macOS)
            let fallbackDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            #else
            let fallbackDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            #endif
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fallbackDir
            root = appSupport.appendingPathComponent("Emerald", isDirectory: true)
        }

        self.baseDirectory = root
        self.settingsURL = root.appendingPathComponent("settings.json")
        self.mcpServersURL = root.appendingPathComponent("mcp_servers.json")
        self.conversationsDirectory = root.appendingPathComponent("conversations", isDirectory: true)
        self.syncMetadataURL = root.appendingPathComponent("sync_metadata.json")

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

    // MARK: - Sync Metadata & Tombstones

    public func loadSyncMetadata() -> SyncLocalMetadata {
        guard let data = try? Data(contentsOf: syncMetadataURL),
              let decoded = try? SyncDateCodec.makeDecoder().decode(SyncLocalMetadata.self, from: data) else {
            return SyncLocalMetadata()
        }
        return decoded
    }

    public func saveSyncMetadata(_ metadata: SyncLocalMetadata) throws {
        let data = try SyncDateCodec.makeEncoder(prettyPrinted: true).encode(metadata)
        try data.write(to: syncMetadataURL, options: .atomic)
    }

    public func recordTombstone(id: String, kind: SyncEntityKind, deletedAt: Date = Date()) {
        var meta = loadSyncMetadata()
        if let idx = meta.tombstones.firstIndex(where: { $0.id == id && $0.kind == kind }) {
            if deletedAt >= meta.tombstones[idx].deletedAt {
                meta.tombstones[idx].deletedAt = deletedAt
            }
        } else {
            meta.tombstones.append(SyncTombstone(id: id, kind: kind, deletedAt: deletedAt))
        }
        try? saveSyncMetadata(meta)
    }

    public func removeTombstone(id: String, kind: SyncEntityKind) {
        var meta = loadSyncMetadata()
        let before = meta.tombstones.count
        meta.tombstones.removeAll { $0.id == id && $0.kind == kind }
        if meta.tombstones.count != before {
            try? saveSyncMetadata(meta)
        }
    }

    public func touchSettingsUpdatedAt(_ date: Date = Date()) {
        var meta = loadSyncMetadata()
        if date > (meta.settingsUpdatedAt ?? .distantPast) {
            meta.settingsUpdatedAt = date
            try? saveSyncMetadata(meta)
        }
    }

    /// Seeds `settingsUpdatedAt` from `settings.json`'s modification date for existing installs upgrading to Sync.
    /// Fresh installs with no `settings.json` persist `settingsUpdatedAt == nil` so even after saving `syncConfig`
    /// and restarting before their first sync, they never overwrite existing cloud settings.
    public func seedSettingsUpdatedAtFromDiskIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: syncMetadataURL.path) else { return }
        if fm.fileExists(atPath: settingsURL.path) {
            let attrs = try? fm.attributesOfItem(atPath: settingsURL.path)
            let modDate = (attrs?[.modificationDate] as? Date) ?? Date()
            try? saveSyncMetadata(SyncLocalMetadata(settingsUpdatedAt: modDate))
        } else {
            try? saveSyncMetadata(SyncLocalMetadata(settingsUpdatedAt: nil))
        }
    }

    public func touchScheduledTaskUpdatedAt(id: UUID, date: Date = Date()) {
        var meta = loadSyncMetadata()
        let key = id.uuidString
        let existing = meta.taskUpdatedAtByID[key] ?? .distantPast
        if date > existing {
            meta.taskUpdatedAtByID[key] = date
        }
        meta.tombstones.removeAll { $0.id == key && $0.kind == .scheduledTask }
        try? saveSyncMetadata(meta)
    }
}
