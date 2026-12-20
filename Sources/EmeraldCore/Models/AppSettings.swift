import Foundation

// MARK: - URL Normalization

public enum EndpointURLNormalizer {
    /// Normalizes a user-entered server URL such as:
    /// - `http://192.168.0.59:8080/status`
    /// - `http://192.168.0.59:8080/v1/chat/completions`
    /// - `http://192.168.0.59:8080/v1/`
    /// - `192.168.0.59:8080`
    /// into a clean base origin/prefix (`http://192.168.0.59:8080`).
    public static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }

        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        // Preserve explicit versioned prefixes like OpenRouter (/api/v1) and Gemini (/v1beta/openai)
        let preservedPrefixes = ["/v1beta/openai", "/api/v1"]
        for prefix in preservedPrefixes {
            if trimmed.lowercased().hasSuffix(prefix) {
                return trimmed
            }
            for leaf in ["/chat/completions", "/models"] {
                if trimmed.lowercased().hasSuffix(prefix + leaf) {
                    return String(trimmed.dropLast(leaf.count))
                }
            }
        }

        let suffixesToStrip = [
            "/v1/chat/completions",
            "/v1/completions",
            "/v1/messages",
            "/v1/models",
            "/v1/status",
            "/chat/completions",
            "/messages",
            "/status",
            "/v1"
        ]

        for suffix in suffixesToStrip {
            if trimmed.lowercased().hasSuffix(suffix) {
                trimmed = String(trimmed.dropLast(suffix.count))
                while trimmed.hasSuffix("/") {
                    trimmed.removeLast()
                }
                break
            }
        }

        return trimmed
    }

    private static func hasVersionedOpenAIPrefix(_ base: String) -> Bool {
        let lower = base.lowercased()
        return lower.hasSuffix("/v1beta/openai") || lower.hasSuffix("/api/v1")
    }

    public static func apiURL(baseURL: String, path: String) -> URL? {
        let cleanBase = normalizeBaseURL(baseURL)
        guard !cleanBase.isEmpty else { return nil }
        let normalizedPath = path.hasPrefix("/") ? path : "/" + path
        return URL(string: cleanBase + normalizedPath)
    }

    public static func chatCompletionsURL(baseURL: String) -> URL? {
        let cleanBase = normalizeBaseURL(baseURL)
        guard !cleanBase.isEmpty else { return nil }
        let path = hasVersionedOpenAIPrefix(cleanBase) ? "/chat/completions" : "/v1/chat/completions"
        return URL(string: cleanBase + path)
    }

    public static func anthropicMessagesURL(baseURL: String) -> URL? {
        apiURL(baseURL: baseURL, path: "/v1/messages")
    }

    public static func modelsURL(baseURL: String) -> URL? {
        let cleanBase = normalizeBaseURL(baseURL)
        guard !cleanBase.isEmpty else { return nil }
        let path = hasVersionedOpenAIPrefix(cleanBase) ? "/models" : "/v1/models"
        return URL(string: cleanBase + path)
    }

    public static func statusAPIURL(baseURL: String) -> URL? {
        apiURL(baseURL: baseURL, path: "/v1/status")
    }

    public static func statusWebURL(baseURL: String) -> URL? {
        apiURL(baseURL: baseURL, path: "/status")
    }
}

// MARK: - Endpoint Profiles

public enum EndpointProviderKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case openAICompatible = "openai"
    case anthropic = "anthropic"
    case appleFoundationModel = "apple_foundation_model"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAICompatible: return "OpenAI-Compatible (minillm / OpenAI / Gemini / OpenRouter)"
        case .anthropic: return "Anthropic Claude (Messages API)"
        case .appleFoundationModel: return "Apple Foundation Model (On-Device)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .openAICompatible: return "OpenAI API"
        case .anthropic: return "Anthropic"
        case .appleFoundationModel: return "On-Device"
        }
    }
}

public struct EndpointProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var providerKind: EndpointProviderKind
    public var baseURL: String
    public var apiKey: String
    public var selectedModel: String
    public var availableModels: [String]
    public var pollMinillmStatus: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        providerKind: EndpointProviderKind = .openAICompatible,
        baseURL: String = "",
        apiKey: String = "",
        selectedModel: String = "",
        availableModels: [String] = [],
        pollMinillmStatus: Bool = true
    ) {
        self.id = id
        self.name = name
        self.providerKind = providerKind
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.selectedModel = selectedModel
        self.availableModels = availableModels
        self.pollMinillmStatus = pollMinillmStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.providerKind = try c.decodeIfPresent(EndpointProviderKind.self, forKey: .providerKind) ?? .openAICompatible
        self.baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        self.apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        self.selectedModel = try c.decodeIfPresent(String.self, forKey: .selectedModel) ?? ""
        self.availableModels = try c.decodeIfPresent([String].self, forKey: .availableModels) ?? []
        self.pollMinillmStatus = try c.decodeIfPresent(Bool.self, forKey: .pollMinillmStatus) ?? true
    }

    public var isOnDevice: Bool {
        providerKind == .appleFoundationModel
    }

    public var normalizedBaseURL: String {
        isOnDevice ? "on-device://apple-intelligence" : EndpointURLNormalizer.normalizeBaseURL(baseURL)
    }

    public static let defaultMinillmID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    public static let defaultAppleFoundationID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!

    public static func defaultMinillm() -> EndpointProfile {
        EndpointProfile(
            id: defaultMinillmID,
            name: "minillm (Local LAN)",
            providerKind: .openAICompatible,
            baseURL: "http://192.168.0.59:8080",
            apiKey: "",
            selectedModel: "Qwen4-35B-A3B-UD-IQ1_M-00001-of-00002.gguf",
            availableModels: ["Qwen4-35B-A3B-UD-IQ1_M-00001-of-00002.gguf"],
            pollMinillmStatus: true
        )
    }

    public static func defaultAppleFoundationModel() -> EndpointProfile {
        EndpointProfile(
            id: defaultAppleFoundationID,
            name: "Apple Foundation Model (On-Device)",
            providerKind: .appleFoundationModel,
            baseURL: "",
            apiKey: "",
            selectedModel: "Apple On-Device Foundation Model",
            availableModels: ["Apple On-Device Foundation Model"],
            pollMinillmStatus: false
        )
    }

    public static func presetAnthropic() -> EndpointProfile {
        EndpointProfile(
            name: "Anthropic Claude",
            providerKind: .anthropic,
            baseURL: "https://api.anthropic.com",
            apiKey: "",
            selectedModel: "claude-sonnet-4-6",
            availableModels: ["claude-sonnet-4-6", "claude-opus-4-6", "claude-haiku-4-5-20251001"],
            pollMinillmStatus: false
        )
    }

    public static func presetOpenAI() -> EndpointProfile {
        EndpointProfile(
            name: "OpenAI",
            providerKind: .openAICompatible,
            baseURL: "https://api.openai.com",
            apiKey: "",
            selectedModel: "gpt-4o",
            availableModels: ["gpt-4o", "gpt-4o-mini", "o3-mini"],
            pollMinillmStatus: false
        )
    }

    public static func presetGoogleGemini() -> EndpointProfile {
        EndpointProfile(
            name: "Google Gemini",
            providerKind: .openAICompatible,
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            apiKey: "",
            selectedModel: "gemini-2.5-flash",
            availableModels: ["gemini-2.5-flash", "gemini-2.5-pro"],
            pollMinillmStatus: false
        )
    }

    public static func presetOpenRouter() -> EndpointProfile {
        EndpointProfile(
            name: "OpenRouter",
            providerKind: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            apiKey: "",
            selectedModel: "anthropic/claude-sonnet-4-6",
            availableModels: ["anthropic/claude-sonnet-4-6", "google/gemini-2.5-flash", "openai/gpt-4o"],
            pollMinillmStatus: false
        )
    }

    public static func defaultProfiles() -> [EndpointProfile] {
        [defaultMinillm(), defaultAppleFoundationModel()]
    }
}

// MARK: - System Prompt Presets & Generation Settings

public struct SystemPromptPreset: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var prompt: String

    public init(id: UUID = UUID(), name: String, prompt: String) {
        self.id = id
        self.name = name
        self.prompt = prompt
    }

    public static let defaultPresets: [SystemPromptPreset] = [
        SystemPromptPreset(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000101")!,
            name: "Helpful Assistant",
            prompt: "You are a helpful, accurate, and concise assistant. Use available MCP tools when they help answer the user's request."
        ),
        SystemPromptPreset(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000102")!,
            name: "Software Engineer",
            prompt: "You are a senior software engineer. Write clean, idiomatic, well-tested code, explain trade-offs clearly, and use available tools to inspect files or verify facts before making claims."
        ),
        SystemPromptPreset(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000103")!,
            name: "Concise Researcher",
            prompt: "You are a precise technical researcher. Answer directly with structured bullet points, cite tool outputs accurately, and clearly state uncertainty when present."
        )
    ]
}

public struct GenerationParameters: Codable, Hashable, Sendable {
    public var temperature: Double
    public var topP: Double
    public var maxTokens: Int?
    public var maxToolIterations: Int

    public init(
        temperature: Double = 0.7,
        topP: Double = 0.95,
        maxTokens: Int? = nil,
        maxToolIterations: Int = 12
    ) {
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.maxToolIterations = maxToolIterations
    }
}

public enum ToolApprovalMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case askEveryTime = "ask"
    case autoApproveAll = "auto"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .askEveryTime: return "Ask before running (with Always Allow per tool)"
        case .autoApproveAll: return "Auto-approve all MCP tools"
        }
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
        selectedBotID: UUID = BotConfig.generalBotID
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
        self.bots = loadedBots
        self.selectedBotID = try c.decodeIfPresent(UUID.self, forKey: .selectedBotID) ?? BotConfig.generalBotID
    }

    public var activeBot: BotConfig {
        bots.first(where: { $0.id == selectedBotID })
            ?? bots.first
            ?? BotConfig.defaultGeneralBot()
    }

    public var bankingBot: BotConfig? {
        bots.first(where: { $0.kind == .banking })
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
