import Foundation

/// Persists recurring bill rules (F7) in ~/Library/Application Support/Emerald/starling_rules.json.
public actor BillRulesStore {
    public nonisolated let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let custom = fileURL {
            self.fileURL = custom
        } else {
            #if os(macOS)
            let fallbackDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            #else
            let fallbackDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            #endif
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fallbackDir
            let dir = appSupport.appendingPathComponent("Emerald", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("starling_rules.json")
        }
    }

    public func loadRules() -> [BillRule] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        if let direct = try? JSONDecoder().decode([BillRule].self, from: data) {
            return direct
        }
        struct Wrapper: Decodable { var rules: [BillRule] }
        if let wrapped = try? JSONDecoder().decode(Wrapper.self, from: data) {
            return wrapped.rules
        }
        return []
    }

    public func saveRules(_ rules: [BillRule]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(rules)
        try data.write(to: fileURL, options: .atomic)
    }

    public func upsertRule(_ rule: BillRule) throws -> [BillRule] {
        var rules = loadRules()
        if let idx = rules.firstIndex(where: { $0.id == rule.id || $0.payee.localizedCaseInsensitiveCompare(rule.payee) == .orderedSame }) {
            rules[idx] = rule
        } else {
            rules.append(rule)
        }
        try saveRules(rules)
        return rules
    }

    public func setRuleActive(idOrPayee: String, active: Bool) throws -> BillRule? {
        var rules = loadRules()
        guard let idx = rules.firstIndex(where: {
            $0.id == idOrPayee || $0.payee.localizedCaseInsensitiveCompare(idOrPayee) == .orderedSame
        }) else {
            return nil
        }
        rules[idx].active = active
        try saveRules(rules)
        return rules[idx]
    }

    public func importJSON(_ jsonString: String) throws -> [BillRule] {
        guard let data = jsonString.data(using: .utf8) else {
            throw NSError(domain: "StarlingPotEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 JSON"])
        }
        if let direct = try? JSONDecoder().decode([BillRule].self, from: data) {
            try saveRules(direct)
            return direct
        }
        struct Wrapper: Decodable { var rules: [BillRule] }
        let wrapped = try JSONDecoder().decode(Wrapper.self, from: data)
        try saveRules(wrapped.rules)
        return wrapped.rules
    }
}
