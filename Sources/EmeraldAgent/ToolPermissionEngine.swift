import Foundation

/// Execution context in which an MCP tool call is being evaluated.
public enum ToolExecutionContext: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case interactive
    case scheduled
    case remoteRelay

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .interactive: return "Interactive Chat"
        case .scheduled: return "Scheduled Task"
        case .remoteRelay: return "Remote Relay"
        }
    }
}

/// Decision produced by `ToolPermissionEngine`.
public enum ToolPermissionAction: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case allow
    case ask
    case deny

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allow: return "Allow"
        case .ask: return "Ask"
        case .deny: return "Deny"
        }
    }
}

/// Declarative rule matching an MCP server, tool name, optional argument regex, and execution contexts.
public struct ToolPermissionRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var serverPattern: String
    public var toolPattern: String
    public var argumentRegex: String?
    public var contexts: [ToolExecutionContext]
    public var action: ToolPermissionAction

    public init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        serverPattern: String = "*",
        toolPattern: String = "*",
        argumentRegex: String? = nil,
        contexts: [ToolExecutionContext] = [],
        action: ToolPermissionAction = .ask
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.serverPattern = serverPattern
        self.toolPattern = toolPattern
        self.argumentRegex = argumentRegex
        self.contexts = contexts
        self.action = action
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Rule"
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.serverPattern = try c.decodeIfPresent(String.self, forKey: .serverPattern) ?? "*"
        self.toolPattern = try c.decodeIfPresent(String.self, forKey: .toolPattern) ?? "*"
        self.argumentRegex = try c.decodeIfPresent(String.self, forKey: .argumentRegex)
        self.contexts = try c.decodeIfPresent([ToolExecutionContext].self, forKey: .contexts) ?? []
        self.action = try c.decodeIfPresent(ToolPermissionAction.self, forKey: .action) ?? .ask
    }
}

/// Outcome of evaluating a tool call against a list of `ToolPermissionRule` entries.
public struct ToolPermissionEvaluation: Equatable, Hashable, Sendable {
    public var action: ToolPermissionAction
    public var matchedRule: ToolPermissionRule?
    public var reason: String

    public init(
        action: ToolPermissionAction,
        matchedRule: ToolPermissionRule? = nil,
        reason: String
    ) {
        self.action = action
        self.matchedRule = matchedRule
        self.reason = reason
    }
}

/// Evaluates MCP tool calls against ordered declarative permission rules across interactive,
/// scheduled, and remote-relay execution contexts.
public enum ToolPermissionEngine {
    /// Sensible default rule set:
    /// - Deny `send_gmail_message` and `modify_gmail_labels` in `.scheduled` and `.remoteRelay`
    /// - Ask before `create_gmail_draft` in `.interactive`
    /// - Allow read-only Starling, Gmail, and research subagent tools across all contexts
    public static func defaultRules() -> [ToolPermissionRule] {
        [
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A001")!,
                name: "Deny sending Gmail in unattended runs",
                isEnabled: true,
                serverPattern: "*",
                toolPattern: "send_gmail_message",
                argumentRegex: nil,
                contexts: [.scheduled, .remoteRelay],
                action: .deny
            ),
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A002")!,
                name: "Deny modifying Gmail labels in unattended runs",
                isEnabled: true,
                serverPattern: "*",
                toolPattern: "modify_gmail_labels",
                argumentRegex: nil,
                contexts: [.scheduled, .remoteRelay],
                action: .deny
            ),
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A003")!,
                name: "Ask before creating Gmail drafts interactively",
                isEnabled: true,
                serverPattern: "*",
                toolPattern: "create_gmail_draft",
                argumentRegex: nil,
                contexts: [.interactive],
                action: .ask
            ),
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A004")!,
                name: "Allow read-only Research Subagent",
                isEnabled: true,
                serverPattern: ResearchSubagent.virtualServerName,
                toolPattern: ResearchSubagent.virtualToolName,
                argumentRegex: nil,
                contexts: [],
                action: .allow
            ),
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A005")!,
                name: "Allow read-only get_* tools",
                isEnabled: true,
                serverPattern: "*",
                toolPattern: "get_*",
                argumentRegex: nil,
                contexts: [],
                action: .allow
            ),
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A006")!,
                name: "Allow read-only list_* tools",
                isEnabled: true,
                serverPattern: "*",
                toolPattern: "list_*",
                argumentRegex: nil,
                contexts: [],
                action: .allow
            ),
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A007")!,
                name: "Allow read-only search_* tools",
                isEnabled: true,
                serverPattern: "*",
                toolPattern: "search_*",
                argumentRegex: nil,
                contexts: [],
                action: .allow
            ),
            ToolPermissionRule(
                id: UUID(uuidString: "00000000-0000-4000-8000-00000000A008")!,
                name: "Allow read-only check_* tools",
                isEnabled: true,
                serverPattern: "*",
                toolPattern: "check_*",
                argumentRegex: nil,
                contexts: [],
                action: .allow
            )
        ]
    }

    /// Evaluates the first matching enabled rule using case-insensitive glob matching (`*`, `?`)
    /// on `serverPattern` and `toolPattern`, plus optional case-insensitive regex matching on
    /// `argumentsJSON`. Falls back to `.ask` in `.interactive` and `.deny` in `.scheduled` / `.remoteRelay`.
    public static func evaluate(
        serverName: String,
        toolName: String,
        argumentsJSON: String,
        context: ToolExecutionContext,
        rules: [ToolPermissionRule]
    ) -> ToolPermissionEvaluation {
        for rule in rules where rule.isEnabled {
            if !rule.contexts.isEmpty && !rule.contexts.contains(context) {
                continue
            }

            let serverPat = rule.serverPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            let toolPat = rule.toolPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard matchesGlob(serverName, pattern: serverPat.isEmpty ? "*" : serverPat) else {
                continue
            }
            guard matchesGlob(toolName, pattern: toolPat.isEmpty ? "*" : toolPat) else {
                continue
            }

            if let regexPattern = rule.argumentRegex?.trimmingCharacters(in: .whitespacesAndNewlines),
               !regexPattern.isEmpty {
                guard matchesRegex(argumentsJSON, pattern: regexPattern) else {
                    continue
                }
            }

            return ToolPermissionEvaluation(
                action: rule.action,
                matchedRule: rule,
                reason: "Matched rule '\(rule.name)' (\(rule.action.rawValue))"
            )
        }

        switch context {
        case .interactive:
            return ToolPermissionEvaluation(
                action: .ask,
                matchedRule: nil,
                reason: "No matching rule; interactive execution requires user confirmation."
            )
        case .scheduled, .remoteRelay:
            return ToolPermissionEvaluation(
                action: .deny,
                matchedRule: nil,
                reason: "No matching rule; unattended \(context.displayName.lowercased()) execution defaults to deny."
            )
        }
    }

    /// Case-insensitive wildcard matcher supporting `*` (zero or more chars) and `?` (single char).
    public static func matchesGlob(_ value: String, pattern: String) -> Bool {
        let s = Array(value.lowercased())
        let p = Array(pattern.lowercased())

        var si = 0
        var pi = 0
        var starIdx: Int? = nil
        var matchIdx = 0

        while si < s.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == s[si]) {
                si += 1
                pi += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi
                matchIdx = si
                pi += 1
            } else if let star = starIdx {
                pi = star + 1
                matchIdx += 1
                si = matchIdx
            } else {
                return false
            }
        }

        while pi < p.count && p[pi] == "*" {
            pi += 1
        }

        return pi == p.count
    }

    private static func matchesRegex(_ text: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return false
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}
