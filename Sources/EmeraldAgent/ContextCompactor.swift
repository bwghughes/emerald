import Foundation
import EmeraldLLM

/// Configuration controlling context-window compaction and verbose tool output trimming.
public struct ContextBudgetConfig: Codable, Hashable, Sendable {
    public var autoCompactEnabled: Bool
    public var defaultContextWindowTokens: Int
    public var compactTriggerRatio: Double
    public var keepRecentMessages: Int
    public var maxToolResultChars: Int

    public init(
        autoCompactEnabled: Bool = true,
        defaultContextWindowTokens: Int = 32768,
        compactTriggerRatio: Double = 0.72,
        keepRecentMessages: Int = 8,
        maxToolResultChars: Int = 4000
    ) {
        self.autoCompactEnabled = autoCompactEnabled
        self.defaultContextWindowTokens = defaultContextWindowTokens
        self.compactTriggerRatio = compactTriggerRatio
        self.keepRecentMessages = keepRecentMessages
        self.maxToolResultChars = maxToolResultChars
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.autoCompactEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoCompactEnabled) ?? true
        self.defaultContextWindowTokens = try c.decodeIfPresent(Int.self, forKey: .defaultContextWindowTokens) ?? 32768
        self.compactTriggerRatio = try c.decodeIfPresent(Double.self, forKey: .compactTriggerRatio) ?? 0.72
        self.keepRecentMessages = try c.decodeIfPresent(Int.self, forKey: .keepRecentMessages) ?? 8
        self.maxToolResultChars = try c.decodeIfPresent(Int.self, forKey: .maxToolResultChars) ?? 4000
    }
}

/// Result of running context compaction on a conversation's message history.
public struct CompactionResult: Equatable, Hashable, Sendable {
    public var compactedMessages: [ChatMessage]
    public var summaryText: String
    public var didCompact: Bool
    public var estimatedTokensBefore: Int
    public var estimatedTokensAfter: Int
    public var compactedTurnCount: Int

    public init(
        compactedMessages: [ChatMessage],
        summaryText: String,
        didCompact: Bool,
        estimatedTokensBefore: Int,
        estimatedTokensAfter: Int,
        compactedTurnCount: Int
    ) {
        self.compactedMessages = compactedMessages
        self.summaryText = summaryText
        self.didCompact = didCompact
        self.estimatedTokensBefore = estimatedTokensBefore
        self.estimatedTokensAfter = estimatedTokensAfter
        self.compactedTurnCount = compactedTurnCount
    }
}

/// Estimates token usage, trims oversized MCP tool outputs, and compacts older turns into a
/// clean summary message so long sessions fit reliably inside local `minillm` or cloud context windows.
public enum ContextCompactor {
    public static let summaryHeader = "[Compacted Conversation Summary]"

    /// Fast, deterministic UTF-8 token estimator (~4 UTF-8 bytes per token).
    public static func estimateTokens(text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let byteCount = text.utf8.count
        return max(1, (byteCount + 3) / 4)
    }

    /// Estimates total prompt tokens across the system prompt and all chat messages,
    /// including user attachments and serialized tool-call payloads.
    public static func estimateTokens(systemPrompt: String, messages: [ChatMessage]) -> Int {
        var total = 0
        let trimmedSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSystem.isEmpty {
            total += 4 + estimateTokens(text: trimmedSystem)
        }

        for msg in messages {
            total += 4 // Per-message role/framing overhead
            switch msg.role {
            case .user:
                total += estimateTokens(text: msg.effectiveUserContentForModel)
            case .system:
                total += estimateTokens(text: msg.content)
            case .assistant:
                total += estimateTokens(text: msg.content)
                for call in msg.toolCalls {
                    total += 8
                    total += estimateTokens(text: call.qualifiedName)
                    total += estimateTokens(text: call.argumentsJSON)
                }
            case .tool:
                if let name = msg.toolName {
                    total += estimateTokens(text: name)
                }
                total += estimateTokens(text: msg.content)
            }
        }
        return total
    }

    /// Returns the live context window reported by `minillm` `/v1/status` (`engine.ctx_size`)
    /// when available and positive, otherwise falls back to `fallback`.
    public static func effectiveContextWindow(telemetry: ServerTelemetryState, fallback: Int) -> Int {
        if case .minillmOnline(let status) = telemetry,
           let ctxSize = status.engine?.ctxSize,
           ctxSize > 0 {
            return ctxSize
        }
        return fallback > 0 ? fallback : ContextBudgetConfig().defaultContextWindowTokens
    }

    /// Returns a CLS-aware budget configuration when `minillm` is online with Hybrid CLS-v2 active
    /// (`mode == "auto"` or `"force"`): relaxes `maxToolResultChars` (at least 16,000 chars so
    /// Gmail threads & Starling dumps reach CLS-v2 intact) and raises `compactTriggerRatio`
    /// (at least 0.90, relying on fail-closed HTTP 422 recovery if capacity is exceeded).
    /// Non-CLS and cloud endpoints return `base` unchanged.
    public static func effectiveBudgetConfig(
        for telemetry: ServerTelemetryState,
        base: ContextBudgetConfig
    ) -> ContextBudgetConfig {
        guard case .minillmOnline(let status) = telemetry,
              status.cls?.isActive == true else {
            return base
        }
        var adjusted = base
        adjusted.maxToolResultChars = max(base.maxToolResultChars, 16_000)
        adjusted.compactTriggerRatio = max(base.compactTriggerRatio, 0.90)
        return adjusted
    }

    /// Trims verbose MCP JSON or Markdown tool outputs while preserving both head and tail
    /// and inserting a line-count / omitted-character marker.
    public static func trimToolOutput(_ text: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        let totalChars = text.count
        guard totalChars > maxChars else { return text }

        let totalLines = text.split(separator: "\n", omittingEmptySubsequences: false).count

        func buildMarker(omittedChars: Int) -> String {
            "\n\n... [trimmed \(omittedChars) chars from \(totalLines) total lines — head & tail preserved] ...\n\n"
        }

        let probeMarker = buildMarker(omittedChars: totalChars)
        guard maxChars > probeMarker.count + 24 else {
            return String(text.prefix(maxChars))
        }

        let available = maxChars - probeMarker.count
        let headCount = max(12, (available * 65) / 100)
        var tailCount = max(12, available - headCount)

        let head = String(text.prefix(headCount))
        var tail = String(text.suffix(tailCount))
        var omitted = max(0, totalChars - head.count - tail.count)
        var marker = buildMarker(omittedChars: omitted)

        let overflow = (head.count + marker.count + tail.count) - maxChars
        if overflow > 0 && tailCount > overflow {
            tailCount -= overflow
            tail = String(text.suffix(tailCount))
            omitted = max(0, totalChars - head.count - tail.count)
            marker = buildMarker(omittedChars: omitted)
        }

        return head + marker + tail
    }

    /// Returns `true` when auto-compaction is enabled and the estimated prompt tokens meet or exceed
    /// `contextWindowTokens * config.compactTriggerRatio`.
    public static func needsCompaction(
        systemPrompt: String,
        messages: [ChatMessage],
        contextWindowTokens: Int,
        config: ContextBudgetConfig
    ) -> Bool {
        guard config.autoCompactEnabled, !messages.isEmpty else { return false }
        let window = max(512, contextWindowTokens > 0 ? contextWindowTokens : config.defaultContextWindowTokens)
        let ratio = min(max(config.compactTriggerRatio, 0.0), 0.98)
        let threshold = Int(Double(window) * ratio)
        let estimated = estimateTokens(systemPrompt: systemPrompt, messages: messages)
        return estimated >= threshold
    }

    /// Compacts older turns when the conversation exceeds the configured budget threshold (or whenever
    /// `force == true`, e.g. manual compaction or HTTP 422 `cls_spill_capacity_exceeded` recovery),
    /// trimming verbose tool outputs, summarizing older turns via an optional LLM `summarizer`
    /// with deterministic extractive fallback, keeping recent turns intact, and prepending a
    /// clean `[Compacted Conversation Summary]` system context message.
    public static func compactMessages(
        systemPrompt: String,
        messages: [ChatMessage],
        contextWindowTokens: Int,
        config: ContextBudgetConfig,
        force: Bool = false,
        summarizer: (@Sendable (String) async throws -> String)? = nil
    ) async -> CompactionResult {
        let tokensBefore = estimateTokens(systemPrompt: systemPrompt, messages: messages)

        let shouldCompact = force
            ? !messages.isEmpty
            : needsCompaction(
                systemPrompt: systemPrompt,
                messages: messages,
                contextWindowTokens: contextWindowTokens,
                config: config
            )

        guard shouldCompact else {
            return CompactionResult(
                compactedMessages: messages,
                summaryText: "",
                didCompact: false,
                estimatedTokensBefore: tokensBefore,
                estimatedTokensAfter: tokensBefore,
                compactedTurnCount: 0
            )
        }

        let configuredKeep = max(1, config.keepRecentMessages)
        let keepCount: Int = {
            if force && messages.count <= configuredKeep && messages.count > 1 {
                return max(1, messages.count / 2)
            }
            return configuredKeep
        }()
        let splitIndex = safeSplitIndex(for: messages, keepRecent: keepCount)

        let older = Array(messages[..<splitIndex])
        var recent = Array(messages[splitIndex...])

        let recentMaxToolChars = force
            ? min(max(200, config.maxToolResultChars), 4000)
            : max(200, config.maxToolResultChars)
        let trimmedRecentCount = trimToolOutputs(in: &recent, maxChars: recentMaxToolChars)

        if older.isEmpty {
            guard trimmedRecentCount > 0 else {
                return CompactionResult(
                    compactedMessages: messages,
                    summaryText: "",
                    didCompact: false,
                    estimatedTokensBefore: tokensBefore,
                    estimatedTokensAfter: tokensBefore,
                    compactedTurnCount: 0
                )
            }
            let tokensAfter = estimateTokens(systemPrompt: systemPrompt, messages: recent)
            return CompactionResult(
                compactedMessages: recent,
                summaryText: "",
                didCompact: true,
                estimatedTokensBefore: tokensBefore,
                estimatedTokensAfter: tokensAfter,
                compactedTurnCount: 0
            )
        }

        var trimmedOlder = older
        _ = trimToolOutputs(in: &trimmedOlder, maxChars: min(max(200, config.maxToolResultChars), 1200))

        let transcript = renderTranscript(from: trimmedOlder)
        let summaryPrompt = buildSummarizationPrompt(transcript: transcript)

        var chosenSummary = ""
        if let summarizer {
            if let llmOutput = try? await summarizer(summaryPrompt) {
                chosenSummary = sanitizeSummaryOutput(llmOutput)
            }
        }
        if chosenSummary.isEmpty {
            chosenSummary = extractiveSummary(from: trimmedOlder, maxChars: 2400)
        }

        let summaryMessage = ChatMessage(
            role: .system,
            content: "\(summaryHeader)\n\n\(chosenSummary)"
        )

        let compacted = [summaryMessage] + recent
        let tokensAfter = estimateTokens(systemPrompt: systemPrompt, messages: compacted)
        let compactedTurns = older.filter { !isSummaryMessage($0) }.count

        return CompactionResult(
            compactedMessages: compacted,
            summaryText: chosenSummary,
            didCompact: true,
            estimatedTokensBefore: tokensBefore,
            estimatedTokensAfter: tokensAfter,
            compactedTurnCount: compactedTurns
        )
    }

    // MARK: - Private Helpers

    private static func isSummaryMessage(_ message: ChatMessage) -> Bool {
        message.role == .system && message.content.hasPrefix(summaryHeader)
    }

    /// Computes a split index that preserves the last `keepRecent` messages while never leaving
    /// an orphaned `.tool` message at the start of the kept recent slice.
    private static func safeSplitIndex(for messages: [ChatMessage], keepRecent: Int) -> Int {
        guard messages.count > keepRecent else { return 0 }
        var splitIndex = messages.count - keepRecent

        if splitIndex > 0, splitIndex < messages.count, messages[splitIndex].role == .tool {
            var back = splitIndex
            while back > 0 && messages[back].role == .tool {
                back -= 1
            }
            if back > 0 && messages[back].role == .assistant && !messages[back].toolCalls.isEmpty {
                splitIndex = back
            } else {
                while splitIndex < messages.count && messages[splitIndex].role == .tool {
                    splitIndex += 1
                }
            }
        }

        return min(max(0, splitIndex), messages.count)
    }

    @discardableResult
    private static func trimToolOutputs(in messages: inout [ChatMessage], maxChars: Int) -> Int {
        var modifiedCount = 0
        for idx in messages.indices {
            if messages[idx].role == .tool && messages[idx].content.count > maxChars {
                messages[idx].content = trimToolOutput(messages[idx].content, maxChars: maxChars)
                modifiedCount += 1
            }
            if !messages[idx].toolCalls.isEmpty {
                for callIdx in messages[idx].toolCalls.indices {
                    if let resultText = messages[idx].toolCalls[callIdx].resultText,
                       resultText.count > maxChars {
                        messages[idx].toolCalls[callIdx].resultText = trimToolOutput(resultText, maxChars: maxChars)
                        modifiedCount += 1
                    }
                }
            }
        }
        return modifiedCount
    }

    private static func renderTranscript(from messages: [ChatMessage]) -> String {
        var lines: [String] = []
        for msg in messages {
            switch msg.role {
            case .system:
                let body = stripSummaryHeader(msg.content)
                if !body.isEmpty {
                    lines.append("[Prior Summary]\n\(body)")
                }
            case .user:
                let body = msg.effectiveUserContentForModel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    lines.append("User: \(body)")
                }
            case .assistant:
                let body = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    lines.append("Assistant: \(body)")
                }
                if !msg.toolCalls.isEmpty {
                    let names = msg.toolCalls.map(\.toolName).joined(separator: ", ")
                    lines.append("Assistant invoked tools: \(names)")
                }
            case .tool:
                let label = msg.toolName ?? "tool"
                let body = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    lines.append("Tool(\(label)): \(body)")
                }
            }
        }
        let joined = lines.joined(separator: "\n\n")
        return trimToolOutput(joined, maxChars: 12_000)
    }

    private static func buildSummarizationPrompt(transcript: String) -> String {
        """
        Summarize the earlier conversation turns below into a compact, factual brief for continuing the chat.
        Preserve:
        - User goals, preferences, and constraints
        - Concrete numbers, dates, account/pot names, email subjects, and tool findings
        - Decisions made and open follow-up items

        Keep the summary concise (plain Markdown bullet points, under 250 words). Do not invent facts.

        ---
        \(transcript)
        """
    }

    private static func sanitizeSummaryOutput(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(summaryHeader) {
            text = stripSummaryHeader(text)
        }
        if text.hasPrefix("```") {
            var lines = text.components(separatedBy: "\n")
            if let first = lines.first, first.hasPrefix("```") {
                lines.removeFirst()
            }
            if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" {
                lines.removeLast()
            }
            text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func stripSummaryHeader(_ content: String) -> String {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(summaryHeader) {
            text = String(text.dropFirst(summaryHeader.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func extractiveSummary(from messages: [ChatMessage], maxChars: Int) -> String {
        var bullets: [String] = []
        var usedChars = 0

        func appendBullet(_ line: String) {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let formatted = clean.hasPrefix("- ") ? clean : "- \(clean)"
            guard usedChars + formatted.count + 1 <= maxChars else { return }
            bullets.append(formatted)
            usedChars += formatted.count + 1
        }

        for msg in messages {
            switch msg.role {
            case .system:
                let prior = stripSummaryHeader(msg.content)
                for line in prior.components(separatedBy: "\n") {
                    appendBullet(line)
                }
            case .user:
                let snippet = singleLineSnippet(msg.effectiveUserContentForModel, limit: 220)
                if !snippet.isEmpty {
                    appendBullet("User asked: \(snippet)")
                }
            case .assistant:
                let snippet = singleLineSnippet(msg.content, limit: 240)
                if !snippet.isEmpty {
                    appendBullet("Assistant noted: \(snippet)")
                }
                if !msg.toolCalls.isEmpty {
                    let tools = msg.toolCalls.map(\.toolName).joined(separator: ", ")
                    appendBullet("Tools called: \(tools)")
                }
            case .tool:
                let label = msg.toolName ?? "tool"
                let snippet = singleLineSnippet(msg.content, limit: 160)
                if !snippet.isEmpty {
                    appendBullet("Tool \(label) result: \(snippet)")
                }
            }
        }

        if bullets.isEmpty {
            return "- Earlier conversation turns were compacted to preserve context budget."
        }
        return bullets.joined(separator: "\n")
    }

    private static func singleLineSnippet(_ text: String, limit: Int) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(max(1, limit - 1))) + "…"
    }
}
