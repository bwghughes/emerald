import Foundation

/// Distinguishes durable agent memory notes from explicit behavioral standing orders.
public enum MemoryDocumentKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case memory
    case standingOrders

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .memory: return "Memory"
        case .standingOrders: return "Standing Orders"
        }
    }

    public var fileStem: String {
        switch self {
        case .memory: return "memory"
        case .standingOrders: return "standing-orders"
        }
    }
}

/// Plain-Markdown memory or standing-orders document scoped globally or to a specific bot.
public struct MemoryDocument: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var botID: UUID?
    public var kind: MemoryDocumentKind
    public var title: String
    public var markdown: String
    public var updatedAt: Date

    public init(
        id: String,
        botID: UUID? = nil,
        kind: MemoryDocumentKind,
        title: String,
        markdown: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.botID = botID
        self.kind = kind
        self.title = title
        self.markdown = markdown
        self.updatedAt = updatedAt
    }

    public init(
        botID: UUID? = nil,
        kind: MemoryDocumentKind,
        title: String? = nil,
        markdown: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = Self.makeID(botID: botID, kind: kind)
        self.botID = botID
        self.kind = kind
        self.title = title ?? Self.defaultTitle(botID: botID, kind: kind)
        self.markdown = markdown
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let botID = try c.decodeIfPresent(UUID.self, forKey: .botID)
        let kind = try c.decodeIfPresent(MemoryDocumentKind.self, forKey: .kind) ?? .memory
        self.botID = botID
        self.kind = kind
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? Self.makeID(botID: botID, kind: kind)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? Self.defaultTitle(botID: botID, kind: kind)
        self.markdown = try c.decodeIfPresent(String.self, forKey: .markdown) ?? ""
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public static func makeID(botID: UUID?, kind: MemoryDocumentKind) -> String {
        if let botID {
            return "bot:\(botID.uuidString.lowercased()):\(kind.rawValue)"
        }
        return "global:\(kind.rawValue)"
    }

    public static func defaultTitle(botID: UUID?, kind: MemoryDocumentKind) -> String {
        let scope = botID == nil ? "Global" : "Bot"
        return "\(scope) \(kind.displayName)"
    }
}

/// Persists `MemoryDocument` values as human-readable `.md` files under `<directory>/memory/`
/// alongside a lightweight JSON metadata index.
public final class AgentMemoryStore: @unchecked Sendable {
    private struct MetadataEntry: Codable {
        var id: String
        var botID: UUID?
        var kind: MemoryDocumentKind
        var title: String
        var fileName: String
        var updatedAt: Date
    }

    private struct MetadataIndex: Codable {
        var version: Int = 1
        var entries: [MetadataEntry] = []
    }

    public let directory: URL
    public var memoryDirectory: URL {
        directory.appendingPathComponent("memory", isDirectory: true)
    }

    private var indexURL: URL {
        memoryDirectory.appendingPathComponent("index.json")
    }

    private let lock = NSLock()
    private let fm = FileManager.default

    public init(directory: URL) {
        self.directory = directory
    }

    /// Returns the human-readable `.md` file URL on disk for a given document ID.
    public func markdownFileURL(for id: String) -> URL {
        memoryDirectory.appendingPathComponent(Self.fileName(for: id))
    }

    public func loadAllDocuments() -> [MemoryDocument] {
        lock.lock()
        defer { lock.unlock() }

        guard fm.fileExists(atPath: memoryDirectory.path) else { return [] }

        let index = readIndexLocked()
        var docsByID: [String: MemoryDocument] = [:]

        for entry in index.entries {
            let fileURL = memoryDirectory.appendingPathComponent(entry.fileName)
            guard let markdown = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }
            let diskModDate = (try? fm.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date)
            let updatedAt = max(entry.updatedAt, diskModDate ?? entry.updatedAt)
            docsByID[entry.id] = MemoryDocument(
                id: entry.id,
                botID: entry.botID,
                kind: entry.kind,
                title: entry.title,
                markdown: markdown,
                updatedAt: updatedAt
            )
        }

        // Also discover any manually edited/added standard .md files not listed in index.json.
        if let files = try? fm.contentsOfDirectory(at: memoryDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in files where url.pathExtension.lowercased() == "md" {
                guard let parsed = Self.parseStandardFileName(url.lastPathComponent),
                      docsByID[parsed.id] == nil,
                      let markdown = try? String(contentsOf: url, encoding: .utf8) else {
                    continue
                }
                let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                docsByID[parsed.id] = MemoryDocument(
                    id: parsed.id,
                    botID: parsed.botID,
                    kind: parsed.kind,
                    title: MemoryDocument.defaultTitle(botID: parsed.botID, kind: parsed.kind),
                    markdown: markdown,
                    updatedAt: modDate
                )
            }
        }

        return docsByID.values.sorted { lhs, rhs in
            if (lhs.botID == nil) != (rhs.botID == nil) {
                return lhs.botID == nil
            }
            if lhs.id != rhs.id {
                return lhs.id < rhs.id
            }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    public func saveDocument(_ doc: MemoryDocument) throws {
        lock.lock()
        defer { lock.unlock() }

        try fm.createDirectory(at: memoryDirectory, withIntermediateDirectories: true)

        let fileName = Self.fileName(for: doc.id)
        let fileURL = memoryDirectory.appendingPathComponent(fileName)
        guard let data = doc.markdown.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try data.write(to: fileURL, options: [.atomic])

        var index = readIndexLocked()
        let entry = MetadataEntry(
            id: doc.id,
            botID: doc.botID,
            kind: doc.kind,
            title: doc.title,
            fileName: fileName,
            updatedAt: doc.updatedAt
        )
        if let existingIdx = index.entries.firstIndex(where: { $0.id == doc.id }) {
            index.entries[existingIdx] = entry
        } else {
            index.entries.append(entry)
        }
        try writeIndexLocked(index)
    }

    public func deleteDocument(id: String) {
        lock.lock()
        defer { lock.unlock() }

        var index = readIndexLocked()
        let matchedFileName = index.entries.first(where: { $0.id == id })?.fileName ?? Self.fileName(for: id)
        let fileURL = memoryDirectory.appendingPathComponent(matchedFileName)
        try? fm.removeItem(at: fileURL)

        index.entries.removeAll { $0.id == id }
        try? writeIndexLocked(index)
    }

    // MARK: - Private Helpers

    private func readIndexLocked() -> MetadataIndex {
        guard let data = try? Data(contentsOf: indexURL) else {
            return MetadataIndex()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(MetadataIndex.self, from: data)) ?? MetadataIndex()
    }

    private func writeIndexLocked(_ index: MetadataIndex) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(index)
        try data.write(to: indexURL, options: [.atomic])
    }

    private static func fileName(for id: String) -> String {
        let lower = id.lowercased()
        if lower == "global:memory" {
            return "global-memory.md"
        }
        if lower == "global:standingorders" {
            return "global-standing-orders.md"
        }
        let parts = id.split(separator: ":")
        if parts.count == 3, parts[0].lowercased() == "bot", let uuid = UUID(uuidString: String(parts[1])) {
            let kindRaw = String(parts[2])
            let stem = (kindRaw.lowercased() == "standingorders") ? "standing-orders" : "memory"
            return "bot-\(uuid.uuidString.lowercased())-\(stem).md"
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let base = String(sanitized).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "\(base.isEmpty ? "memory" : base).md"
    }

    private static func parseStandardFileName(_ fileName: String) -> (id: String, botID: UUID?, kind: MemoryDocumentKind)? {
        let lower = fileName.lowercased()
        if lower == "global-memory.md" {
            return (MemoryDocument.makeID(botID: nil, kind: .memory), nil, .memory)
        }
        if lower == "global-standing-orders.md" {
            return (MemoryDocument.makeID(botID: nil, kind: .standingOrders), nil, .standingOrders)
        }
        if lower.hasPrefix("bot-"), lower.hasSuffix("-memory.md") {
            let uuidPart = String(fileName.dropFirst(4).dropLast("-memory.md".count))
            if let uuid = UUID(uuidString: uuidPart) {
                return (MemoryDocument.makeID(botID: uuid, kind: .memory), uuid, .memory)
            }
        }
        if lower.hasPrefix("bot-"), lower.hasSuffix("-standing-orders.md") {
            let uuidPart = String(fileName.dropFirst(4).dropLast("-standing-orders.md".count))
            if let uuid = UUID(uuidString: uuidPart) {
                return (MemoryDocument.makeID(botID: uuid, kind: .standingOrders), uuid, .standingOrders)
            }
        }
        return nil
    }
}

/// Builds prompts for nightly "dreaming" memory consolidation jobs and merges Markdown updates cleanly.
public enum MemoryConsolidator {
    /// Builds a concise prompt for a local `minillm` consolidation pass that distills durable
    /// user preferences, VIP contacts, recurring bill notes, and long-lived facts without
    /// duplicating existing memory or fabricating details.
    public static func buildDreamingPrompt(
        botName: String,
        existingMemory: String,
        existingStandingOrders: String,
        recentTranscripts: String
    ) -> String {
        let cleanBot = botName.trimmingCharacters(in: .whitespacesAndNewlines)
        let botLabel = cleanBot.isEmpty ? "Assistant" : cleanBot
        let standingBlock = existingStandingOrders.trimmingCharacters(in: .whitespacesAndNewlines)
        let memoryBlock = existingMemory.trimmingCharacters(in: .whitespacesAndNewlines)
        let transcriptBlock = trimForPrompt(recentTranscripts.trimmingCharacters(in: .whitespacesAndNewlines), maxChars: 14_000)

        var sections: [String] = []
        sections.append("""
        You are running the nightly memory consolidation ("dreaming") pass for **\(botLabel)**.
        Review the recent transcripts and distill ONLY durable, high-value facts worth remembering across future sessions:
        - User preferences, formatting habits, and recurring workflows
        - VIP contacts, roles, and communication preferences
        - Recurring bill notes, Starling pot mappings, merchant quirks, and household reminders
        - Confirmed decisions or ongoing projects

        Strict rules:
        1. Do NOT invent, speculate, or extrapolate anything not explicitly grounded in the transcripts or existing memory.
        2. Do NOT duplicate entries already present in Existing Memory.
        3. Do NOT rewrite or contradict Standing Orders.
        4. Never store API keys, passwords, bearer tokens, account numbers, or transient one-off chatter.
        5. Output clean, concise plain Markdown grouped under short `##` headings with `- ` bullet points only (no preamble or code fences).
        """)

        if !standingBlock.isEmpty {
            sections.append("## Existing Standing Orders (Read-Only Reference)\n\(standingBlock)")
        }

        if !memoryBlock.isEmpty {
            sections.append("## Existing Memory\n\(memoryBlock)")
        } else {
            sections.append("## Existing Memory\n_(empty)_")
        }

        sections.append("## Recent Transcripts\n\(transcriptBlock.isEmpty ? "_(no recent transcripts)_" : transcriptBlock)")

        return sections.joined(separator: "\n\n")
    }

    /// Deterministically merges proposed consolidated Markdown into existing Markdown,
    /// preserving section headings and deduplicating repeated bullet items case-insensitively.
    public static func mergeConsolidatedMarkdown(existing: String, proposed: String) -> String {
        let cleanExisting = stripCodeFences(existing)
        let cleanProposed = stripCodeFences(proposed)

        if cleanProposed.isEmpty {
            return cleanExisting
        }

        struct Section {
            var heading: String?
            var normalizedKey: String
            var lines: [String]
            var seenLines: Set<String>
        }

        var sections: [Section] = []
        var sectionIndexByKey: [String: Int] = [:]

        func ensureSection(heading: String?) -> Int {
            let key = heading.map { normalizeLine($0) } ?? "__root__"
            if let idx = sectionIndexByKey[key] {
                return idx
            }
            let idx = sections.count
            sections.append(Section(heading: heading, normalizedKey: key, lines: [], seenLines: []))
            sectionIndexByKey[key] = idx
            return idx
        }

        func ingest(_ markdown: String) {
            var currentIdx = ensureSection(heading: nil)
            for rawLine in markdown.components(separatedBy: .newlines) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                if isHeading(trimmed) {
                    currentIdx = ensureSection(heading: trimmed)
                } else {
                    let norm = normalizeLine(trimmed)
                    if !norm.isEmpty && !sections[currentIdx].seenLines.contains(norm) {
                        sections[currentIdx].seenLines.insert(norm)
                        sections[currentIdx].lines.append(trimmed)
                    }
                }
            }
        }

        if !cleanExisting.isEmpty {
            ingest(cleanExisting)
        }
        ingest(cleanProposed)

        var renderedBlocks: [String] = []
        for section in sections {
            if section.heading == nil && section.lines.isEmpty { continue }
            var blockLines: [String] = []
            if let heading = section.heading {
                blockLines.append(heading)
            }
            blockLines.append(contentsOf: section.lines)
            if !blockLines.isEmpty {
                renderedBlocks.append(blockLines.joined(separator: "\n"))
            }
        }

        return renderedBlocks.joined(separator: "\n\n")
    }

    // MARK: - Private Helpers

    private static func isHeading(_ line: String) -> Bool {
        guard line.hasPrefix("#") else { return false }
        let afterHashes = line.drop(while: { $0 == "#" })
        return afterHashes.first == " "
    }

    private static func normalizeLine(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("- ") || s.hasPrefix("* ") {
            s = String(s.dropFirst(2))
        }
        return s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func stripCodeFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") else { return text }
        var lines = text.components(separatedBy: .newlines)
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeLast()
        }
        text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    private static func trimForPrompt(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars, maxChars > 80 else { return text }
        let suffixLen = maxChars - 64
        return "... [earlier transcript lines omitted]\n\n" + String(text.suffix(suffixLen))
    }
}
