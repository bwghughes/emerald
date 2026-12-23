import Foundation
@_exported import EmeraldLLM
@_exported import EmeraldMCP
@_exported import EmeraldScheduler
@_exported import EmeraldUI
@_exported import GmailEngine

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
    /// OAuth secrets & refresh tokens live exclusively in device-only macOS Keychain).
    public var gmailAccounts: [GmailAccountConfig]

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
        gmailAccounts: [GmailAccountConfig] = []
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
}
