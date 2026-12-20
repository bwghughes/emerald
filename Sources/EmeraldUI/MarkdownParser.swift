import Foundation

public struct OrderedListItem: Equatable, Sendable {
    public var number: Int
    public var text: String

    public init(number: Int, text: String) {
        self.number = number
        self.text = text
    }
}

public struct ChecklistItem: Equatable, Sendable {
    public var isChecked: Bool
    public var text: String

    public init(isChecked: Bool, text: String) {
        self.isChecked = isChecked
        self.text = text
    }
}

public enum MarkdownColumnAlignment: String, Equatable, Sendable {
    case leading
    case center
    case trailing
}

public enum MarkdownBlock: Equatable, Identifiable, Sendable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case codeBlock(id: Int, language: String, code: String)
    case bulletList(id: Int, items: [String])
    case checklist(id: Int, items: [ChecklistItem])
    case orderedList(id: Int, items: [OrderedListItem])
    case blockquote(id: Int, text: String)
    case table(id: Int, headers: [String], alignments: [MarkdownColumnAlignment], rows: [[String]])
    case thematicBreak(id: Int)

    public var id: Int {
        switch self {
        case .heading(let id, _, _): return id
        case .paragraph(let id, _): return id
        case .codeBlock(let id, _, _): return id
        case .bulletList(let id, _): return id
        case .checklist(let id, _): return id
        case .orderedList(let id, _): return id
        case .blockquote(let id, _): return id
        case .table(let id, _, _, _): return id
        case .thematicBreak(let id): return id
        }
    }
}

public enum MarkdownBlockParser {
    public static func parse(_ input: String) -> [MarkdownBlock] {
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var i = 0
        var nextID = 0

        func allocID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(id: allocID(), language: lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Thematic break
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.thematicBreak(id: allocID()))
                i += 1
                continue
            }

            // Heading
            if let (level, text) = parseHeading(trimmed) {
                blocks.append(.heading(id: allocID(), level: level, text: text))
                i += 1
                continue
            }

            // Table (header | separator | rows)
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(line)
                let alignments = parseTableAlignments(lines[i + 1], columnCount: headers.count)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") { break }
                    rows.append(splitTableRow(lines[i]))
                    i += 1
                }
                blocks.append(.table(id: allocID(), headers: headers, alignments: alignments, rows: rows))
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qt.hasPrefix(">") else { break }
                    var content = String(qt.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    i += 1
                }
                blocks.append(.blockquote(id: allocID(), text: quoteLines.joined(separator: "\n")))
                continue
            }

            // Checklist (- [ ] / - [x])
            if parseChecklistItem(trimmed) != nil {
                var items: [ChecklistItem] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if let item = parseChecklistItem(t) {
                        items.append(item)
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.checklist(id: allocID(), items: items))
                continue
            }

            // Bullet list
            if isBulletItem(trimmed) != nil {
                var items: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if parseChecklistItem(t) != nil { break }
                    if let itemText = isBulletItem(t) {
                        items.append(itemText)
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.bulletList(id: allocID(), items: items))
                continue
            }

            // Ordered list
            if parseOrderedItem(trimmed) != nil {
                var items: [OrderedListItem] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if let parsed = parseOrderedItem(t) {
                        items.append(OrderedListItem(number: parsed.0, text: parsed.1))
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.orderedList(id: allocID(), items: items))
                continue
            }

            // Paragraph
            var paraLines: [String] = []
            while i < lines.count {
                let cur = lines[i]
                let ct = cur.trimmingCharacters(in: .whitespaces)
                if ct.isEmpty || ct.hasPrefix("```") || ct.hasPrefix(">")
                    || parseHeading(ct) != nil || parseChecklistItem(ct) != nil
                    || isBulletItem(ct) != nil || parseOrderedItem(ct) != nil
                    || ct == "---" || ct == "***" || ct == "___" {
                    break
                }
                if ct.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                    break
                }
                paraLines.append(cur)
                i += 1
            }
            blocks.append(.paragraph(id: allocID(), text: paraLines.joined(separator: "\n")))
        }

        return blocks
    }

    private static func parseHeading(_ line: String) -> (Int, String)? {
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        return (hashes, String(rest.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    private static func parseChecklistItem(_ line: String) -> ChecklistItem? {
        let prefixes: [(String, Bool)] = [
            ("- [x] ", true), ("- [X] ", true), ("* [x] ", true), ("* [X] ", true),
            ("- [ ] ", false), ("* [ ] ", false)
        ]
        for (prefix, checked) in prefixes {
            if line.hasPrefix(prefix) {
                return ChecklistItem(isChecked: checked, text: String(line.dropFirst(prefix.count)))
            }
        }
        return nil
    }

    private static func isBulletItem(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            return String(line.dropFirst(2))
        }
        return nil
    }

    private static func parseOrderedItem(_ line: String) -> (Int, String)? {
        guard let dotIdx = line.firstIndex(of: ".") else { return nil }
        let numPart = line[..<dotIdx]
        guard !numPart.isEmpty, let num = Int(numPart) else { return nil }
        let afterDot = line.index(after: dotIdx)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let textStart = line.index(after: afterDot)
        return (num, String(line[textStart...]))
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func parseTableAlignments(_ separatorLine: String, columnCount: Int) -> [MarkdownColumnAlignment] {
        let parts = splitTableRow(separatorLine)
        return (0..<max(columnCount, parts.count)).map { idx in
            guard idx < parts.count else { return .leading }
            let token = parts[idx].trimmingCharacters(in: .whitespaces)
            let startsColon = token.hasPrefix(":")
            let endsColon = token.hasSuffix(":")
            if startsColon && endsColon { return .center }
            if endsColon { return .trailing }
            return .leading
        }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
