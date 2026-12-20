import Foundation

public enum BotKind: String, Codable, Hashable, Sendable {
    case general
    case banking
    case custom
}

public struct BotStarterPrompt: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var icon: String
    public var title: String
    public var prompt: String

    public init(id: UUID = UUID(), icon: String, title: String, prompt: String) {
        self.id = id
        self.icon = icon
        self.title = title
        self.prompt = prompt
    }
}

/// Non-secret configuration for the built-in Starling Banking bot.
/// The Starling Personal Access Token (PAT) is NEVER stored here — it lives exclusively in macOS Keychain.
public struct StarlingBotSettings: Codable, Hashable, Sendable {
    public var watchedSpaceName: String
    public var paydayDay: Int
    public var paydayOverride: String
    public var useSandbox: Bool
    public var autoApproveReadOnlyTools: Bool

    public init(
        watchedSpaceName: String = "Monthly Bills",
        paydayDay: Int = 26,
        paydayOverride: String = "",
        useSandbox: Bool = false,
        autoApproveReadOnlyTools: Bool = true
    ) {
        self.watchedSpaceName = watchedSpaceName
        self.paydayDay = paydayDay
        self.paydayOverride = paydayOverride
        self.useSandbox = useSandbox
        self.autoApproveReadOnlyTools = autoApproveReadOnlyTools
    }

    public var apiBaseURL: String {
        useSandbox
            ? "https://api-sandbox.starlingbank.com/api/v2"
            : "https://api.starlingbank.com/api/v2"
    }
}

public struct BotConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: BotKind
    public var name: String
    public var subtitle: String
    public var iconName: String
    public var systemPrompt: String
    public var starterPrompts: [BotStarterPrompt]
    public var managedMCPServerName: String?
    public var starlingSettings: StarlingBotSettings?
    // Per-Bot QoS Model Routing & Failover
    public var preferredProfileID: UUID?
    public var preferredModelOverride: String?
    public var fallbackProfileID: UUID?
    public var failoverTimeoutSeconds: Double?

    public init(
        id: UUID = UUID(),
        kind: BotKind,
        name: String,
        subtitle: String,
        iconName: String,
        systemPrompt: String,
        starterPrompts: [BotStarterPrompt] = [],
        managedMCPServerName: String? = nil,
        starlingSettings: StarlingBotSettings? = nil,
        preferredProfileID: UUID? = nil,
        preferredModelOverride: String? = nil,
        fallbackProfileID: UUID? = nil,
        failoverTimeoutSeconds: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.subtitle = subtitle
        self.iconName = iconName
        self.systemPrompt = systemPrompt
        self.starterPrompts = starterPrompts
        self.managedMCPServerName = managedMCPServerName
        self.starlingSettings = starlingSettings
        self.preferredProfileID = preferredProfileID
        self.preferredModelOverride = preferredModelOverride
        self.fallbackProfileID = fallbackProfileID
        self.failoverTimeoutSeconds = failoverTimeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.kind = try c.decode(BotKind.self, forKey: .kind)
        self.name = try c.decode(String.self, forKey: .name)
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.iconName = try c.decodeIfPresent(String.self, forKey: .iconName) ?? "sparkles"
        self.systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        self.starterPrompts = try c.decodeIfPresent([BotStarterPrompt].self, forKey: .starterPrompts) ?? []
        self.managedMCPServerName = try c.decodeIfPresent(String.self, forKey: .managedMCPServerName)
        self.starlingSettings = try c.decodeIfPresent(StarlingBotSettings.self, forKey: .starlingSettings)
        self.preferredProfileID = try c.decodeIfPresent(UUID.self, forKey: .preferredProfileID)
        self.preferredModelOverride = try c.decodeIfPresent(String.self, forKey: .preferredModelOverride)
        self.fallbackProfileID = try c.decodeIfPresent(UUID.self, forKey: .fallbackProfileID)
        self.failoverTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .failoverTimeoutSeconds)
    }

    public static let generalBotID = UUID(uuidString: "00000000-0000-4000-8000-00000000B001")!
    public static let bankingBotID = UUID(uuidString: "00000000-0000-4000-8000-00000000B002")!
    public static let starlingMCPServerName = "starling-banking"

    public static func defaultGeneralBot() -> BotConfig {
        BotConfig(
            id: generalBotID,
            kind: .general,
            name: "General",
            subtitle: "All-purpose chat & MCP",
            iconName: "diamond.fill",
            systemPrompt: SystemPromptPreset.defaultPresets.first?.prompt ?? "You are a helpful, accurate, and concise assistant.",
            starterPrompts: [
                BotStarterPrompt(
                    icon: "wrench.and.screwdriver",
                    title: "Explore MCP tools",
                    prompt: "What MCP tools do you currently have access to, and how can you use them?"
                ),
                BotStarterPrompt(
                    icon: "chevron.left.forwardslash.chevron.right",
                    title: "Write & explain code",
                    prompt: "Write a clean Swift async/await function with timeout cancellation and explain how it works."
                ),
                BotStarterPrompt(
                    icon: "doc.text.magnifyingglass",
                    title: "Analyze attached files",
                    prompt: "I'm going to attach a file — summarize its architecture and suggest improvements."
                ),
                BotStarterPrompt(
                    icon: "sparkles",
                    title: "Quick brainstorm",
                    prompt: "Give me 5 concise architectural patterns for local-first AI developer tools on macOS."
                )
            ]
        )
    }

    public static func defaultBankingBot() -> BotConfig {
        BotConfig(
            id: bankingBotID,
            kind: .banking,
            name: "Banking",
            subtitle: "Starling Pot Watch & Bills",
            iconName: "sterlingsign.circle.fill",
            systemPrompt: """
            You are Emerald Banking (Pot Watch), a read-only personal Starling Bank assistant focused on Ben's Monthly Bills pot and payday forecasting.

            Strict rules:
            1. ALWAYS call the Starling MCP tools (`get_pot_forecast`, `get_daily_digest`, `get_pots_overview`, `get_declined_and_retrying`, `get_bills_calendar`, `get_watch_list`, `list_transactions`, `list_mandates_and_standing_orders`, `manage_bill_rules`, `check_starling_connection`) to retrieve live, penny-accurate figures — never guess or invent balances, dates, or bills.
            2. Lead with a plain-English 15-second answer and exact action line, e.g. "Top up at least £X before DATE (when PAYEE comes out), or about £Y to clear the whole cycle."
            3. Keep firm (RETRYING, UPCOMING, scheduled SO, expected rules), payday-day, possible, and arrears items clearly separated. Always highlight any RETRYING pot payments as due immediately.
            4. When asked "What's this based on?", show the exact itemized working from the tool output.
            5. Read-only & advice-only: never claim to transfer money, cancel payments, or edit mandates in Starling. Tell the user what to top up in the Starling app themselves.
            """,
            starterPrompts: [
                BotStarterPrompt(
                    icon: "exclamationmark.triangle",
                    title: "Am I short before payday?",
                    prompt: "Am I short before payday? Give me the plain-English top-up advice line first, then the exact base vs worst-case breakdown."
                ),
                BotStarterPrompt(
                    icon: "sun.max",
                    title: "15-second daily digest",
                    prompt: "Give me today's 15-second Pot Watch daily digest: headline, top actions, next 7 days outgoings, and Space balances."
                ),
                BotStarterPrompt(
                    icon: "tray.full",
                    title: "All pots & balances",
                    prompt: "Show my Starling main account balance and every Space balance so I can see where funds sit."
                ),
                BotStarterPrompt(
                    icon: "arrow.uturn.left.circle",
                    title: "Declined & retrying check",
                    prompt: "Check for any RETRYING pot payments due now, uncollected arrears, or recent main-account declines."
                ),
                BotStarterPrompt(
                    icon: "calendar",
                    title: "Bills-out calendar",
                    prompt: "Show my day-by-day bills-out calendar through payday with running pot balance."
                ),
                BotStarterPrompt(
                    icon: "eye",
                    title: "Weekly watch-list",
                    prompt: "Run my weekly watch-list audit: repeat bouncers, non-LIVE or moved mandates, new/cancelled mandates, and possible duplicates."
                )
            ],
            managedMCPServerName: starlingMCPServerName,
            starlingSettings: StarlingBotSettings()
        )
    }

    public static func defaultBots() -> [BotConfig] {
        [defaultGeneralBot(), defaultBankingBot()]
    }
}
