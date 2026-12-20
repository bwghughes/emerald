import Foundation

public enum MessageRole: String, Codable, Hashable, Sendable {
    case system
    case user
    case assistant
    case tool
}

public enum AttachmentKind: String, Codable, Hashable, Sendable {
    case localFile
    case mcpResource
}

public struct ChatAttachment: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: AttachmentKind
    public var name: String
    public var source: String // file path or MCP URI
    public var serverName: String?
    public var mimeType: String?
    public var content: String
    public var byteCount: Int

    public init(
        id: UUID = UUID(),
        kind: AttachmentKind,
        name: String,
        source: String,
        serverName: String? = nil,
        mimeType: String? = nil,
        content: String
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.source = source
        self.serverName = serverName
        self.mimeType = mimeType
        self.content = content
        self.byteCount = content.utf8.count
    }

    public func renderedForModel() -> String {
        let header: String
        switch kind {
        case .localFile:
            header = "[Attached File: \(name) (\(source))]"
        case .mcpResource:
            let server = serverName.map { " from \($0)" } ?? ""
            header = "[MCP Resource: \(name)\(server) (\(source))]"
        }
        return "\(header)\n```\n\(content)\n```"
    }
}

public enum ToolCallStatus: String, Codable, Hashable, Sendable {
    case awaitingApproval
    case running
    case completed
    case denied
    case failed
}

public struct ToolCallRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String // OpenAI tool_call id
    public var qualifiedName: String // e.g. server__tool
    public var serverName: String
    public var toolName: String
    public var argumentsJSON: String
    public var status: ToolCallStatus
    public var resultText: String?
    public var isError: Bool
    public var durationMs: Double?

    public init(
        id: String,
        qualifiedName: String,
        serverName: String,
        toolName: String,
        argumentsJSON: String,
        status: ToolCallStatus = .awaitingApproval,
        resultText: String? = nil,
        isError: Bool = false,
        durationMs: Double? = nil
    ) {
        self.id = id
        self.qualifiedName = qualifiedName
        self.serverName = serverName
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.status = status
        self.resultText = resultText
        self.isError = isError
        self.durationMs = durationMs
    }
}

public struct MessageMetrics: Codable, Hashable, Sendable {
    public var promptTokens: Int?
    public var cachedTokens: Int?
    public var completionTokens: Int?
    public var reasoningTokens: Int?
    public var decodeTokensPerSecond: Double?
    public var prefillTokensPerSecond: Double?
    public var durationMs: Double?

    public init(
        promptTokens: Int? = nil,
        cachedTokens: Int? = nil,
        completionTokens: Int? = nil,
        reasoningTokens: Int? = nil,
        decodeTokensPerSecond: Double? = nil,
        prefillTokensPerSecond: Double? = nil,
        durationMs: Double? = nil
    ) {
        self.promptTokens = promptTokens
        self.cachedTokens = cachedTokens
        self.completionTokens = completionTokens
        self.reasoningTokens = reasoningTokens
        self.decodeTokensPerSecond = decodeTokensPerSecond
        self.prefillTokensPerSecond = prefillTokensPerSecond
        self.durationMs = durationMs
    }
}

public struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var role: MessageRole
    public var content: String
    public var reasoning: String
    public var attachments: [ChatAttachment]
    public var toolCalls: [ToolCallRecord]
    public var toolCallID: String?
    public var toolName: String?
    public var createdAt: Date
    public var modelUsed: String?
    public var metrics: MessageMetrics?
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        role: MessageRole,
        content: String = "",
        reasoning: String = "",
        attachments: [ChatAttachment] = [],
        toolCalls: [ToolCallRecord] = [],
        toolCallID: String? = nil,
        toolName: String? = nil,
        createdAt: Date = Date(),
        modelUsed: String? = nil,
        metrics: MessageMetrics? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.createdAt = createdAt
        self.modelUsed = modelUsed
        self.metrics = metrics
        self.errorMessage = errorMessage
    }

    public var effectiveUserContentForModel: String {
        guard !attachments.isEmpty else { return content }
        let renderedAttachments = attachments.map { $0.renderedForModel() }.joined(separator: "\n\n")
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return renderedAttachments
        }
        return "\(content)\n\n\(renderedAttachments)"
    }
}

public struct Conversation: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var botID: UUID?
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var messages: [ChatMessage]
    public var systemPrompt: String
    public var systemPromptPresetID: UUID?
    public var endpointProfileID: UUID?
    public var modelOverride: String?
    public var generationOverride: GenerationParameters?
    public var disabledMCPServers: Set<String>

    public init(
        id: UUID = UUID(),
        botID: UUID? = nil,
        title: String = "New Chat",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [ChatMessage] = [],
        systemPrompt: String = "",
        systemPromptPresetID: UUID? = nil,
        endpointProfileID: UUID? = nil,
        modelOverride: String? = nil,
        generationOverride: GenerationParameters? = nil,
        disabledMCPServers: Set<String> = []
    ) {
        self.id = id
        self.botID = botID
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.systemPrompt = systemPrompt
        self.systemPromptPresetID = systemPromptPresetID
        self.endpointProfileID = endpointProfileID
        self.modelOverride = modelOverride
        self.generationOverride = generationOverride
        self.disabledMCPServers = disabledMCPServers
    }

    public func exportMarkdown() -> String {
        var lines: [String] = []
        lines.append("# \(title)")
        lines.append("")
        lines.append("_Exported from Emerald on \(ISO8601DateFormatter().string(from: Date()))_")
        lines.append("")
        if !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("> **System Prompt:** \(systemPrompt)")
            lines.append("")
        }

        for msg in messages {
            switch msg.role {
            case .system:
                continue
            case .user:
                lines.append("## User")
                lines.append("")
                if !msg.content.isEmpty {
                    lines.append(msg.content)
                    lines.append("")
                }
                for att in msg.attachments {
                    lines.append("- Attachment: `\(att.name)` (`\(att.source)`)")
                }
                if !msg.attachments.isEmpty { lines.append("") }
            case .assistant:
                let modelTag = msg.modelUsed.map { " (\($0))" } ?? ""
                lines.append("## Assistant\(modelTag)")
                lines.append("")
                if !msg.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("<details><summary>Thinking</summary>")
                    lines.append("")
                    lines.append(msg.reasoning)
                    lines.append("")
                    lines.append("</details>")
                    lines.append("")
                }
                if !msg.content.isEmpty {
                    lines.append(msg.content)
                    lines.append("")
                }
                for call in msg.toolCalls {
                    lines.append("### Tool Call: `\(call.serverName)/\(call.toolName)` (\(call.status.rawValue))")
                    lines.append("```json")
                    lines.append(call.argumentsJSON)
                    lines.append("```")
                    if let result = call.resultText {
                        lines.append("**Result:**")
                        lines.append("```")
                        lines.append(result)
                        lines.append("```")
                    }
                    lines.append("")
                }
            case .tool:
                continue
            }
        }
        return lines.joined(separator: "\n")
    }
}
