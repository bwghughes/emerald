import Foundation

/// Priority levels for persistent agent action items.
public enum AgentTodoPriority: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case high
    case medium
    case low

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
        }
    }
}

/// A persistent action item tracked across chats, scheduled runs, and synced devices.
public struct AgentTodoItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var botID: UUID?
    public var title: String
    public var notes: String
    public var priority: AgentTodoPriority
    public var isCompleted: Bool
    public var dueDate: Date?
    public var sourceConversationID: UUID?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        botID: UUID? = nil,
        title: String,
        notes: String = "",
        priority: AgentTodoPriority = .medium,
        isCompleted: Bool = false,
        dueDate: Date? = nil,
        sourceConversationID: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.botID = botID
        self.title = title
        self.notes = notes
        self.priority = priority
        self.isCompleted = isCompleted
        self.dueDate = dueDate
        self.sourceConversationID = sourceConversationID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.botID = try c.decodeIfPresent(UUID.self, forKey: .botID)
        self.title = try c.decode(String.self, forKey: .title)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.priority = try c.decodeIfPresent(AgentTodoPriority.self, forKey: .priority) ?? .medium
        self.isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        self.dueDate = try c.decodeIfPresent(Date.self, forKey: .dueDate)
        self.sourceConversationID = try c.decodeIfPresent(UUID.self, forKey: .sourceConversationID)
        let now = Date()
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.createdAt
    }
}

/// Thread-safe JSON store for `AgentTodoItem` records under `<directory>/agent-todos.json`.
public final class AgentTodoStore: @unchecked Sendable {
    public let directory: URL

    private var fileURL: URL {
        directory.appendingPathComponent("agent-todos.json")
    }

    private let lock = NSLock()
    private let fm = FileManager.default

    public init(directory: URL) {
        self.directory = directory
    }

    public func loadTodos() -> [AgentTodoItem] {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([AgentTodoItem].self, from: data)) ?? []
    }

    public func saveTodos(_ todos: [AgentTodoItem]) throws {
        lock.lock()
        defer { lock.unlock() }

        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(todos)
        try data.write(to: fileURL, options: [.atomic])
    }
}

/// Builds compact, deterministic per-turn context addenda and extracts explicit `- [ ]` action items.
public enum TurnContextBuilder {
    /// Formats a prefix-stable per-turn context block placing static/slow-changing sections
    /// (standing orders, distilled memory bounded by `maxMemoryChars`, and top open todos)
    /// at the **start** and the dynamic current local / Europe/London timestamp at the **end**
    /// so KV and CLS-v2 prompt prefix caches are preserved across consecutive turns and minutes.
    public static func buildTurnAddendum(
        now: Date = Date(),
        timeZone: TimeZone = .current,
        globalStandingOrders: String?,
        globalMemory: String?,
        botStandingOrders: String?,
        botMemory: String?,
        openTodos: [AgentTodoItem],
        maxMemoryChars: Int = 3500
    ) -> String {
        var sections: [String] = []

        // 1. Standing Orders (authoritative rules — stable prefix)
        let cleanGlobalOrders = trimmedNonEmpty(globalStandingOrders)
        let cleanBotOrders = trimmedNonEmpty(botStandingOrders)
        if cleanGlobalOrders != nil || cleanBotOrders != nil {
            var orderBlocks = ["## Standing Orders"]
            if let global = cleanGlobalOrders {
                orderBlocks.append("### Global\n\(global)")
            }
            if let bot = cleanBotOrders {
                orderBlocks.append("### Bot-Specific\n\(bot)")
            }
            sections.append(orderBlocks.joined(separator: "\n\n"))
        }

        // 2. Distilled Memory (bounded by maxMemoryChars — stable prefix)
        let cleanGlobalMemory = trimmedNonEmpty(globalMemory)
        let cleanBotMemory = trimmedNonEmpty(botMemory)
        if cleanGlobalMemory != nil || cleanBotMemory != nil {
            var memoryBlocks: [String] = []
            if let global = cleanGlobalMemory {
                memoryBlocks.append("### Global Memory\n\(global)")
            }
            if let bot = cleanBotMemory {
                memoryBlocks.append("### Bot Memory\n\(bot)")
            }
            let combinedMemory = memoryBlocks.joined(separator: "\n\n")
            let bounded = truncate(combinedMemory, maxChars: max(200, maxMemoryChars))
            sections.append("## Distilled Memory\n\n\(bounded)")
        }

        // 3. Top Open Action Items
        let activeTodos = openTodos
            .filter { !$0.isCompleted }
            .sorted { lhs, rhs in
                if lhs.priority.sortOrder != rhs.priority.sortOrder {
                    return lhs.priority.sortOrder < rhs.priority.sortOrder
                }
                switch (lhs.dueDate, rhs.dueDate) {
                case (let l?, let r?) where l != r:
                    return l < r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.updatedAt > rhs.updatedAt
                }
            }

        if !activeTodos.isEmpty {
            let topItems = activeTodos.prefix(12)
            let dueFormatter = DateFormatter()
            dueFormatter.locale = Locale(identifier: "en_US_POSIX")
            dueFormatter.timeZone = timeZone
            dueFormatter.dateFormat = "yyyy-MM-dd"

            var todoLines = ["## Open Action Items (\(activeTodos.count))"]
            for item in topItems {
                let badge = "[\(item.priority.rawValue.uppercased())]"
                let dueSuffix = item.dueDate.map { " (due \(dueFormatter.string(from: $0)))" } ?? ""
                let noteSuffix = item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? ""
                    : " — \(item.notes.trimmingCharacters(in: .whitespacesAndNewlines))"
                todoLines.append("- \(badge) \(item.title)\(dueSuffix)\(noteSuffix)")
            }
            if activeTodos.count > topItems.count {
                todoLines.append("- _...and \(activeTodos.count - topItems.count) more open items_")
            }
            sections.append(todoLines.joined(separator: "\n"))
        }

        // 4. Dynamic Temporal Context placed at the END to avoid busting prompt prefix caches every minute
        let localStamp = formatTimestamp(now, timeZone: timeZone)
        let londonTZ = TimeZone(identifier: "Europe/London") ?? TimeZone(secondsFromGMT: 0)!
        let londonStamp = formatTimestamp(now, timeZone: londonTZ)

        var timeLines = [
            "## Current Date & Time",
            "- Local (\(timeZone.identifier)): \(localStamp)",
            "- Europe/London: \(londonStamp)"
        ]
        if timeZone.identifier == "Europe/London" {
            timeLines = [
                "## Current Date & Time",
                "- Local / Europe/London: \(londonStamp)"
            ]
        }
        sections.append(timeLines.joined(separator: "\n"))

        return sections.joined(separator: "\n\n")
    }

    /// Parses explicit Markdown checklist items (`- [ ] ...` or `* [ ] ...`) from assistant replies,
    /// skipping fenced code blocks and completed checkboxes (`- [x]`), and extracting optional
    /// priority hints (`[high]`, `[low]`) or ISO due dates (`due 2026-05-01`).
    public static func extractActionItems(
        from markdown: String,
        botID: UUID?,
        sourceConversationID: UUID?
    ) -> [AgentTodoItem] {
        var items: [AgentTodoItem] = []
        var seenTitles: Set<String> = []
        var inCodeBlock = false
        let now = Date()

        let dueRegex = try? NSRegularExpression(
            pattern: #"(?:\(\s*due:?\s*|\bdue:?\s+)(\d{4}-\d{2}-\d{2})\)?"#,
            options: [.caseInsensitive]
        )
        let priorityRegex = try? NSRegularExpression(
            pattern: #"^[\[\(]\s*(high|medium|low)\s*[\]\)]\s*"#,
            options: [.caseInsensitive]
        )

        let dateParser = DateFormatter()
        dateParser.locale = Locale(identifier: "en_US_POSIX")
        dateParser.timeZone = TimeZone(identifier: "Europe/London") ?? TimeZone(secondsFromGMT: 0)
        dateParser.dateFormat = "yyyy-MM-dd"

        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock { continue }

            guard let body = extractOpenCheckboxBody(from: trimmed) else {
                continue
            }

            var title = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            var priority: AgentTodoPriority = .medium
            if let regex = priorityRegex,
               let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
               let levelRange = Range(match.range(at: 1), in: title),
               let fullRange = Range(match.range, in: title) {
                let token = title[levelRange].lowercased()
                priority = AgentTodoPriority(rawValue: token) ?? .medium
                title.removeSubrange(fullRange)
                title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if title.hasPrefix("!!") {
                priority = .high
                title = String(title.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var dueDate: Date?
            if let regex = dueRegex,
               let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
               let dateRange = Range(match.range(at: 1), in: title),
               let fullRange = Range(match.range, in: title) {
                let isoDay = String(title[dateRange])
                dueDate = dateParser.date(from: isoDay)
                title.removeSubrange(fullRange)
                title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if title.hasSuffix("-") || title.hasSuffix("—") || title.hasSuffix(",") {
                    title.removeLast()
                    title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            guard !title.isEmpty else { continue }
            let dedupeKey = title.lowercased()
            guard !seenTitles.contains(dedupeKey) else { continue }
            seenTitles.insert(dedupeKey)

            items.append(
                AgentTodoItem(
                    botID: botID,
                    title: title,
                    notes: "",
                    priority: priority,
                    isCompleted: false,
                    dueDate: dueDate,
                    sourceConversationID: sourceConversationID,
                    createdAt: now,
                    updatedAt: now
                )
            )
        }

        return items
    }

    // MARK: - Private Helpers

    private static func extractOpenCheckboxBody(from trimmedLine: String) -> String? {
        let prefixes = ["- [ ] ", "* [ ] ", "• [ ] "]
        for prefix in prefixes {
            if trimmedLine.hasPrefix(prefix) {
                return String(trimmedLine.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private static func formatTimestamp(_ date: Date, timeZone: TimeZone) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "EEEE, yyyy-MM-dd HH:mm zzz"
        return df.string(from: date)
    }

    private static func trimmedNonEmpty(_ text: String?) -> String? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private static func truncate(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let suffix = "\n... [memory truncated]"
        guard maxChars > suffix.count + 20 else {
            return String(text.prefix(maxChars))
        }
        return String(text.prefix(maxChars - suffix.count)) + suffix
    }
}
