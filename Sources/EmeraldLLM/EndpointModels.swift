import Foundation

// MARK: - URL Normalization

public enum EndpointURLNormalizer {
    /// Normalizes a user-entered server URL such as:
    /// - `http://192.168.0.59:8080/status`
    /// - `http://192.168.0.59:8080/v1/chat/completions`
    /// - `https://generativelanguage.googleapis.com/v1beta/openai`
    /// - `https://openrouter.ai/api/v1`
    /// - `https://api.anthropic.com/v1/messages`
    /// into a clean normalized base URL.
    public static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }

        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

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

    /// Returns `true` when this profile targets a `minillm` / local OpenAI-compatible server
    /// that accepts `minillm`-specific extensions (`X-Session-Id`, `cls_mode`), while explicitly
    /// excluding cloud OpenAI/Gemini/OpenRouter/Anthropic endpoints so unknown fields are never sent.
    public var supportsMinillmExtensions: Bool {
        guard providerKind == .openAICompatible, pollMinillmStatus else {
            return false
        }
        if let host = URL(string: normalizedBaseURL)?.host?.lowercased() {
            let cloudHosts = [
                "api.openai.com",
                "generativelanguage.googleapis.com",
                "openrouter.ai",
                "api.anthropic.com",
                "api.groq.com",
                "api.together.xyz",
                "api.mistral.ai",
                "api.deepseek.com"
            ]
            if cloudHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                return false
            }
        }
        return true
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

// MARK: - System Prompt Presets, Generation & Approval Settings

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
