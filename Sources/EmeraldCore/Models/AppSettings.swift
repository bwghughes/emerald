import Foundation
@_exported import EmeraldAgent
@_exported import EmeraldLLM
@_exported import EmeraldMCP
@_exported import EmeraldScheduler
@_exported import EmeraldSync
@_exported import EmeraldUI
@_exported import GmailEngine

// MARK: - MCPGatewayConfig

/// Non-secret configuration for the macOS Streamable HTTP / SSE MCP Gateway & remote iOS gateway URL.
/// The Bearer token lives strictly in device-only Keychain (`KeychainStore.mcpGatewayTokenAccount`).
public struct MCPGatewayConfig: Codable, Hashable, Sendable {
    public var enableMacGateway: Bool
    public var gatewayPort: Int
    public var remoteGatewayURL: String
    public var autoConnectRemoteGatewayOnIOS: Bool

    public init(
        enableMacGateway: Bool = false,
        gatewayPort: Int = 8780,
        remoteGatewayURL: String = "",
        autoConnectRemoteGatewayOnIOS: Bool = true
    ) {
        self.enableMacGateway = enableMacGateway
        self.gatewayPort = min(max(1024, gatewayPort), 65535)
        self.remoteGatewayURL = remoteGatewayURL
        self.autoConnectRemoteGatewayOnIOS = autoConnectRemoteGatewayOnIOS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enableMacGateway = try c.decodeIfPresent(Bool.self, forKey: .enableMacGateway) ?? false
        let port = try c.decodeIfPresent(Int.self, forKey: .gatewayPort) ?? 8780
        self.gatewayPort = min(max(1024, port), 65535)
        self.remoteGatewayURL = try c.decodeIfPresent(String.self, forKey: .remoteGatewayURL) ?? ""
        self.autoConnectRemoteGatewayOnIOS = try c.decodeIfPresent(Bool.self, forKey: .autoConnectRemoteGatewayOnIOS) ?? true
    }
}

// MARK: - AppSettings

public struct AppSettings: Codable, Hashable, Sendable {
    public var endpointProfiles: [EndpointProfile]
    public var activeProfileID: UUID
    public var systemPromptPresets: [SystemPromptPreset]
    public var defaultSystemPromptPresetID: UUID?
    public var defaultGeneration: GenerationParameters
    public var showThinkingBlocks: Bool
    public var expandThinkingByDefault: Bool
    public var showServerStatusPill: Bool
    public var statusPollIntervalSeconds: Double
    public var globalToolApprovalMode: ToolApprovalMode
    /// Set of `"serverName::toolName"` strings explicitly always-allowed by the user.
    public var alwaysAllowedTools: Set<String>
    public var bots: [BotConfig]
    public var selectedBotID: UUID
    /// Centrally-managed Personal Gmail & Google Workspace accounts (non-secret metadata only;
    /// OAuth secrets & refresh tokens live exclusively in device-only Keychain).
    public var gmailAccounts: [GmailAccountConfig]
    /// Cloudflare Worker cross-device sync configuration (non-secret; Bearer token & E2E passphrase live in Keychain).
    public var syncConfig: SyncConfiguration
    /// Context-window compaction & tool-output trimming budget.
    public var contextBudget: ContextBudgetConfig
    /// Declarative rule-based MCP tool permissions across interactive, scheduled, and remote relay contexts.
    public var toolPermissionRules: [ToolPermissionRule]
    /// Whether to expose the scoped read-only Research Subagent tool to bots with MCP tools.
    public var enableResearchSubagent: Bool
    /// Whether to enable Metal GPU shaders and visual effects (respects Reduce Motion automatically).
    public var enableMetalShaders: Bool
    /// Streamable HTTP / SSE MCP Gateway configuration (non-secret; Bearer token stays in device-only Keychain).
    public var mcpGateway: MCPGatewayConfig

    public init(
        endpointProfiles: [EndpointProfile] = EndpointProfile.defaultProfiles(),
        activeProfileID: UUID = EndpointProfile.defaultMinillmID,
        systemPromptPresets: [SystemPromptPreset] = SystemPromptPreset.defaultPresets,
        defaultSystemPromptPresetID: UUID? = SystemPromptPreset.defaultPresets.first?.id,
        defaultGeneration: GenerationParameters = GenerationParameters(),
        showThinkingBlocks: Bool = true,
        expandThinkingByDefault: Bool = false,
        showServerStatusPill: Bool = true,
        statusPollIntervalSeconds: Double = 3.0,
        globalToolApprovalMode: ToolApprovalMode = .askEveryTime,
        alwaysAllowedTools: Set<String> = [],
        bots: [BotConfig] = BotConfig.defaultBots(),
        selectedBotID: UUID = BotConfig.generalBotID,
        gmailAccounts: [GmailAccountConfig] = [],
        syncConfig: SyncConfiguration = SyncConfiguration(),
        contextBudget: ContextBudgetConfig = ContextBudgetConfig(),
        toolPermissionRules: [ToolPermissionRule] = ToolPermissionEngine.defaultRules(),
        enableResearchSubagent: Bool = true,
        enableMetalShaders: Bool = true,
        mcpGateway: MCPGatewayConfig = MCPGatewayConfig()
    ) {
        self.endpointProfiles = endpointProfiles
        self.activeProfileID = activeProfileID
        self.systemPromptPresets = systemPromptPresets
        self.defaultSystemPromptPresetID = defaultSystemPromptPresetID
        self.defaultGeneration = defaultGeneration
        self.showThinkingBlocks = showThinkingBlocks
        self.expandThinkingByDefault = expandThinkingByDefault
        self.showServerStatusPill = showServerStatusPill
        self.statusPollIntervalSeconds = statusPollIntervalSeconds
        self.globalToolApprovalMode = globalToolApprovalMode
        self.alwaysAllowedTools = alwaysAllowedTools
        self.bots = bots
        self.selectedBotID = selectedBotID
        self.gmailAccounts = gmailAccounts
        self.syncConfig = syncConfig
        self.contextBudget = contextBudget
        self.toolPermissionRules = toolPermissionRules
        self.enableResearchSubagent = enableResearchSubagent
        self.enableMetalShaders = enableMetalShaders
        self.mcpGateway = mcpGateway
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaultSettings = AppSettings()
        var loadedProfiles = try c.decodeIfPresent([EndpointProfile].self, forKey: .endpointProfiles) ?? defaultSettings.endpointProfiles
        if !loadedProfiles.contains(where: { $0.providerKind == .appleFoundationModel }) {
            loadedProfiles.append(EndpointProfile.defaultAppleFoundationModel())
        }
        self.endpointProfiles = loadedProfiles
        self.activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID) ?? defaultSettings.activeProfileID
        self.systemPromptPresets = try c.decodeIfPresent([SystemPromptPreset].self, forKey: .systemPromptPresets) ?? defaultSettings.systemPromptPresets
        self.defaultSystemPromptPresetID = try c.decodeIfPresent(UUID.self, forKey: .defaultSystemPromptPresetID) ?? defaultSettings.defaultSystemPromptPresetID
        self.defaultGeneration = try c.decodeIfPresent(GenerationParameters.self, forKey: .defaultGeneration) ?? defaultSettings.defaultGeneration
        self.showThinkingBlocks = try c.decodeIfPresent(Bool.self, forKey: .showThinkingBlocks) ?? defaultSettings.showThinkingBlocks
        self.expandThinkingByDefault = try c.decodeIfPresent(Bool.self, forKey: .expandThinkingByDefault) ?? defaultSettings.expandThinkingByDefault
        self.showServerStatusPill = try c.decodeIfPresent(Bool.self, forKey: .showServerStatusPill) ?? defaultSettings.showServerStatusPill
        self.statusPollIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .statusPollIntervalSeconds) ?? defaultSettings.statusPollIntervalSeconds
        self.globalToolApprovalMode = try c.decodeIfPresent(ToolApprovalMode.self, forKey: .globalToolApprovalMode) ?? defaultSettings.globalToolApprovalMode
        self.alwaysAllowedTools = try c.decodeIfPresent(Set<String>.self, forKey: .alwaysAllowedTools) ?? []
        var loadedBots = try c.decodeIfPresent([BotConfig].self, forKey: .bots) ?? BotConfig.defaultBots()
        if !loadedBots.contains(where: { $0.kind == .general }) {
            loadedBots.insert(BotConfig.defaultGeneralBot(), at: 0)
        }
        if !loadedBots.contains(where: { $0.kind == .banking }) {
            loadedBots.append(BotConfig.defaultBankingBot())
        }
        if !loadedBots.contains(where: { $0.kind == .mail }) {
            loadedBots.append(BotConfig.defaultMailBot())
        }
        self.bots = loadedBots
        self.selectedBotID = try c.decodeIfPresent(UUID.self, forKey: .selectedBotID) ?? BotConfig.generalBotID
        self.gmailAccounts = try c.decodeIfPresent([GmailAccountConfig].self, forKey: .gmailAccounts) ?? []
        self.syncConfig = try c.decodeIfPresent(SyncConfiguration.self, forKey: .syncConfig) ?? SyncConfiguration()
        self.contextBudget = try c.decodeIfPresent(ContextBudgetConfig.self, forKey: .contextBudget) ?? ContextBudgetConfig()
        self.toolPermissionRules = try c.decodeIfPresent([ToolPermissionRule].self, forKey: .toolPermissionRules) ?? ToolPermissionEngine.defaultRules()
        self.enableResearchSubagent = try c.decodeIfPresent(Bool.self, forKey: .enableResearchSubagent) ?? true
        self.enableMetalShaders = try c.decodeIfPresent(Bool.self, forKey: .enableMetalShaders) ?? true
        self.mcpGateway = try c.decodeIfPresent(MCPGatewayConfig.self, forKey: .mcpGateway) ?? MCPGatewayConfig()
    }

    public var activeBot: BotConfig {
        bots.first(where: { $0.id == selectedBotID })
            ?? bots.first
            ?? BotConfig.defaultGeneralBot()
    }

    public var bankingBot: BotConfig? {
        bots.first(where: { $0.kind == .banking })
    }

    public var mailBot: BotConfig? {
        bots.first(where: { $0.kind == .mail })
    }

    public var activeProfile: EndpointProfile {
        endpointProfiles.first(where: { $0.id == activeProfileID })
            ?? endpointProfiles.first
            ?? EndpointProfile.defaultMinillm()
    }

    public var defaultSystemPrompt: String {
        if let presetID = defaultSystemPromptPresetID,
           let preset = systemPromptPresets.first(where: { $0.id == presetID }) {
            return preset.prompt
        }
        return systemPromptPresets.first?.prompt ?? ""
    }

    public static func toolPermissionKey(serverName: String, toolName: String) -> String {
        "\(serverName)::\(toolName)"
    }

    /// Returns a copy of settings with all plaintext EndpointProfile API keys stripped.
    public func sanitizedForSync() -> AppSettings {
        var copy = self
        for idx in copy.endpointProfiles.indices {
            copy.endpointProfiles[idx].apiKey = ""
        }
        return copy
    }

    public mutating func applySyncedSnapshot(_ snapshot: SyncedSettingsSnapshot) {
        var profiles = snapshot.endpointProfiles.map { profile -> EndpointProfile in
            var cleaned = profile
            cleaned.apiKey = ""
            return cleaned
        }
        if profiles.isEmpty {
            profiles = EndpointProfile.defaultProfiles()
        }
        if !profiles.contains(where: { $0.providerKind == .appleFoundationModel }) {
            profiles.append(EndpointProfile.defaultAppleFoundationModel())
        }
        self.endpointProfiles = profiles
        self.activeProfileID = profiles.contains(where: { $0.id == snapshot.activeProfileID })
            ? snapshot.activeProfileID
            : profiles[0].id
        self.systemPromptPresets = snapshot.systemPromptPresets.isEmpty
            ? SystemPromptPreset.defaultPresets
            : snapshot.systemPromptPresets
        self.defaultSystemPromptPresetID = snapshot.defaultSystemPromptPresetID
        self.defaultGeneration = snapshot.defaultGeneration
        self.showThinkingBlocks = snapshot.showThinkingBlocks
        self.expandThinkingByDefault = snapshot.expandThinkingByDefault
        self.showServerStatusPill = snapshot.showServerStatusPill
        self.statusPollIntervalSeconds = snapshot.statusPollIntervalSeconds
        self.globalToolApprovalMode = snapshot.globalToolApprovalMode
        self.alwaysAllowedTools = snapshot.alwaysAllowedTools

        var loadedBots = snapshot.bots
        if !loadedBots.contains(where: { $0.kind == .general }) {
            loadedBots.insert(BotConfig.defaultGeneralBot(), at: 0)
        }
        if !loadedBots.contains(where: { $0.kind == .banking }) {
            loadedBots.append(BotConfig.defaultBankingBot())
        }
        if !loadedBots.contains(where: { $0.kind == .mail }) {
            loadedBots.append(BotConfig.defaultMailBot())
        }
        self.bots = loadedBots
        self.selectedBotID = loadedBots.contains(where: { $0.id == snapshot.selectedBotID })
            ? snapshot.selectedBotID
            : BotConfig.generalBotID
        self.gmailAccounts = snapshot.gmailAccounts
        self.contextBudget = snapshot.contextBudget
        self.toolPermissionRules = snapshot.toolPermissionRules
        self.enableResearchSubagent = snapshot.enableResearchSubagent
        self.enableMetalShaders = snapshot.enableMetalShaders
        self.mcpGateway = snapshot.mcpGateway
    }
}

// MARK: - SyncedSettingsSnapshot (Strictly Non-Secret, Device-Independent)

/// Sanitized subset of `AppSettings` serialized for cross-device sync.
/// Strictly strips any `EndpointProfile.apiKey` and omits device-local `syncConfig`.
public struct SyncedSettingsSnapshot: Codable, Hashable, Sendable {
    public var endpointProfiles: [EndpointProfile]
    public var activeProfileID: UUID
    public var systemPromptPresets: [SystemPromptPreset]
    public var defaultSystemPromptPresetID: UUID?
    public var defaultGeneration: GenerationParameters
    public var showThinkingBlocks: Bool
    public var expandThinkingByDefault: Bool
    public var showServerStatusPill: Bool
    public var statusPollIntervalSeconds: Double
    public var globalToolApprovalMode: ToolApprovalMode
    public var alwaysAllowedTools: Set<String>
    public var bots: [BotConfig]
    public var selectedBotID: UUID
    public var gmailAccounts: [GmailAccountConfig]
    public var contextBudget: ContextBudgetConfig
    public var toolPermissionRules: [ToolPermissionRule]
    public var enableResearchSubagent: Bool
    public var enableMetalShaders: Bool
    public var mcpGateway: MCPGatewayConfig

    public init(from settings: AppSettings) {
        let cleaned = settings.sanitizedForSync()
        self.endpointProfiles = cleaned.endpointProfiles
        self.activeProfileID = cleaned.activeProfileID
        self.systemPromptPresets = cleaned.systemPromptPresets
        self.defaultSystemPromptPresetID = cleaned.defaultSystemPromptPresetID
        self.defaultGeneration = cleaned.defaultGeneration
        self.showThinkingBlocks = cleaned.showThinkingBlocks
        self.expandThinkingByDefault = cleaned.expandThinkingByDefault
        self.showServerStatusPill = cleaned.showServerStatusPill
        self.statusPollIntervalSeconds = cleaned.statusPollIntervalSeconds
        self.globalToolApprovalMode = cleaned.globalToolApprovalMode
        self.alwaysAllowedTools = cleaned.alwaysAllowedTools
        self.bots = cleaned.bots
        self.selectedBotID = cleaned.selectedBotID
        self.gmailAccounts = cleaned.gmailAccounts
        self.contextBudget = cleaned.contextBudget
        self.toolPermissionRules = cleaned.toolPermissionRules
        self.enableResearchSubagent = cleaned.enableResearchSubagent
        self.enableMetalShaders = cleaned.enableMetalShaders
        self.mcpGateway = cleaned.mcpGateway
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.endpointProfiles = try c.decode([EndpointProfile].self, forKey: .endpointProfiles)
        self.activeProfileID = try c.decode(UUID.self, forKey: .activeProfileID)
        self.systemPromptPresets = try c.decode([SystemPromptPreset].self, forKey: .systemPromptPresets)
        self.defaultSystemPromptPresetID = try c.decodeIfPresent(UUID.self, forKey: .defaultSystemPromptPresetID)
        self.defaultGeneration = try c.decode(GenerationParameters.self, forKey: .defaultGeneration)
        self.showThinkingBlocks = try c.decode(Bool.self, forKey: .showThinkingBlocks)
        self.expandThinkingByDefault = try c.decode(Bool.self, forKey: .expandThinkingByDefault)
        self.showServerStatusPill = try c.decode(Bool.self, forKey: .showServerStatusPill)
        self.statusPollIntervalSeconds = try c.decode(Double.self, forKey: .statusPollIntervalSeconds)
        self.globalToolApprovalMode = try c.decode(ToolApprovalMode.self, forKey: .globalToolApprovalMode)
        self.alwaysAllowedTools = try c.decode(Set<String>.self, forKey: .alwaysAllowedTools)
        self.bots = try c.decode([BotConfig].self, forKey: .bots)
        self.selectedBotID = try c.decode(UUID.self, forKey: .selectedBotID)
        self.gmailAccounts = try c.decode([GmailAccountConfig].self, forKey: .gmailAccounts)
        self.contextBudget = try c.decodeIfPresent(ContextBudgetConfig.self, forKey: .contextBudget) ?? ContextBudgetConfig()
        self.toolPermissionRules = try c.decodeIfPresent([ToolPermissionRule].self, forKey: .toolPermissionRules) ?? ToolPermissionEngine.defaultRules()
        self.enableResearchSubagent = try c.decodeIfPresent(Bool.self, forKey: .enableResearchSubagent) ?? true
        self.enableMetalShaders = try c.decodeIfPresent(Bool.self, forKey: .enableMetalShaders) ?? true
        self.mcpGateway = try c.decodeIfPresent(MCPGatewayConfig.self, forKey: .mcpGateway) ?? MCPGatewayConfig()
    }
}
