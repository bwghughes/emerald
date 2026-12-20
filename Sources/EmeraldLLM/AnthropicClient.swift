import Foundation
import EmeraldMCP

// MARK: - Anthropic Messages API Request DTOs

struct AnthropicMessagesRequest: Encodable, Sendable {
    struct MessagePayload: Encodable, Sendable {
        var role: String
        var content: [ContentBlockPayload]
    }

    enum ContentBlockPayload: Encodable, Sendable {
        case text(String)
        case toolUse(id: String, name: String, input: JSONValue)
        case toolResult(toolUseID: String, content: String)

        enum CodingKeys: String, CodingKey {
            case type
            case text
            case id
            case name
            case input
            case toolUseID = "tool_use_id"
            case content
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .text(let s):
                try c.encode("text", forKey: .type)
                try c.encode(s, forKey: .text)
            case .toolUse(let id, let name, let input):
                try c.encode("tool_use", forKey: .type)
                try c.encode(id, forKey: .id)
                try c.encode(name, forKey: .name)
                try c.encode(input, forKey: .input)
            case .toolResult(let toolUseID, let content):
                try c.encode("tool_result", forKey: .type)
                try c.encode(toolUseID, forKey: .toolUseID)
                try c.encode(content, forKey: .content)
            }
        }
    }

    struct ToolPayload: Encodable, Sendable {
        var name: String
        var description: String
        var inputSchema: JSONValue

        enum CodingKeys: String, CodingKey {
            case name
            case description
            case inputSchema = "input_schema"
        }
    }

    var model: String
    var maxTokens: Int
    var system: String?
    var messages: [MessagePayload]
    var tools: [ToolPayload]?
    var temperature: Double?
    var topP: Double?
    var stream: Bool = true

    enum CodingKeys: String, CodingKey {
        case model
        case maxTokens = "max_tokens"
        case system
        case messages
        case tools
        case temperature
        case topP = "top_p"
        case stream
    }
}

// MARK: - Anthropic SSE Stream Accumulator

public struct AnthropicSSEAccumulator: Sendable {
    private var toolCallsByBlockIndex: [Int: StreamedToolCall] = [:]
    private var currentEventType: String = ""
    public private(set) var finishReason: String?
    public private(set) var metrics: MessageMetrics = MessageMetrics()

    public init() {}

    public var orderedToolCalls: [StreamedToolCall] {
        toolCallsByBlockIndex.keys.sorted().compactMap { toolCallsByBlockIndex[$0] }
    }

    public mutating func processSSELine(_ rawLine: String) -> [LLMStreamEvent] {
        let line = rawLine.trimmingCharacters(in: CharacterSet.newlines)
        guard !line.isEmpty else { return [] }
        if line.hasPrefix(":") { return [] }

        if line.hasPrefix("event:") {
            currentEventType = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            return []
        }

        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let obj = json.objectValue else {
            return []
        }

        let eventType = obj["type"]?.stringValue ?? currentEventType

        switch eventType {
        case "message_start":
            if let usage = obj["message"]?.objectValue?["usage"]?.objectValue {
                metrics.promptTokens = usage["input_tokens"]?.intValue ?? metrics.promptTokens
                metrics.cachedTokens = usage["cache_read_input_tokens"]?.intValue ?? metrics.cachedTokens
                return [.metricsUpdated(metrics)]
            }
            return []

        case "content_block_start":
            let blockIdx = obj["index"]?.intValue ?? toolCallsByBlockIndex.count
            if let block = obj["content_block"]?.objectValue,
               block["type"]?.stringValue == "tool_use" {
                let id = block["id"]?.stringValue ?? "toolu_\(blockIdx)"
                let name = block["name"]?.stringValue ?? ""
                toolCallsByBlockIndex[blockIdx] = StreamedToolCall(
                    index: blockIdx,
                    id: id,
                    name: name,
                    arguments: ""
                )
                return [.toolCallsUpdated(orderedToolCalls)]
            }
            return []

        case "content_block_delta":
            let blockIdx = obj["index"]?.intValue ?? 0
            guard let delta = obj["delta"]?.objectValue else { return [] }
            let deltaType = delta["type"]?.stringValue ?? ""

            switch deltaType {
            case "text_delta":
                if let text = delta["text"]?.stringValue, !text.isEmpty {
                    return [.contentDelta(text)]
                }
            case "thinking_delta":
                if let thinking = delta["thinking"]?.stringValue, !thinking.isEmpty {
                    return [.reasoningDelta(thinking)]
                }
            case "input_json_delta":
                if let partial = delta["partial_json"]?.stringValue, !partial.isEmpty,
                   var tc = toolCallsByBlockIndex[blockIdx] {
                    tc.arguments += partial
                    toolCallsByBlockIndex[blockIdx] = tc
                    return [.toolCallsUpdated(orderedToolCalls)]
                }
            default:
                break
            }
            return []

        case "message_delta":
            var events: [LLMStreamEvent] = []
            if let stop = obj["delta"]?.objectValue?["stop_reason"]?.stringValue {
                finishReason = (stop == "tool_use") ? "tool_calls" : stop
            }
            if let usage = obj["usage"]?.objectValue {
                metrics.completionTokens = usage["output_tokens"]?.intValue ?? metrics.completionTokens
                events.append(.metricsUpdated(metrics))
            }
            return events

        case "message_stop":
            return [.finished(finishReason: finishReason, toolCalls: orderedToolCalls, metrics: metrics)]

        default:
            return []
        }
    }
}

// MARK: - Native Anthropic Messages API Client

public final class AnthropicClient: Sendable {
    private let apiVersion = "2023-06-01"

    public init() {}

    public func fetchModels(profile: EndpointProfile, apiKey: String) async throws -> [String] {
        guard let url = EndpointURLNormalizer.modelsURL(baseURL: profile.baseURL) else {
            throw LLMClientError.invalidURL(profile.baseURL)
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw LLMClientError.httpError(statusCode: 401, body: "Missing Anthropic API key. Save your API key in Settings → Models & Endpoints.")
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: cfg)

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw LLMClientError.decodingError("Non-HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMClientError.httpError(statusCode: http.statusCode, body: body)
        }

        struct AnthropicModelsResp: Decodable {
            struct Entry: Decodable { var id: String }
            var data: [Entry]
        }
        let decoded = try JSONDecoder().decode(AnthropicModelsResp.self, from: data)
        return decoded.data.map(\.id)
    }

    public func streamChatCompletion(
        profile: EndpointProfile,
        apiKey: String,
        model: String,
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [MCPTool],
        generation: GenerationParameters,
        requestTimeoutSeconds: Double? = nil
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = EndpointURLNormalizer.anthropicMessagesURL(baseURL: profile.baseURL) else {
                        throw LLMClientError.invalidURL(profile.baseURL)
                    }
                    let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else {
                        throw LLMClientError.httpError(statusCode: 401, body: "Missing Anthropic API key. Save your key in Settings → Models & Endpoints.")
                    }

                    let payloadMessages = Self.buildAnthropicMessages(from: messages)
                    let toolPayloads: [AnthropicMessagesRequest.ToolPayload]? = tools.isEmpty
                        ? nil
                        : tools.map { tool in
                            let schema: JSONValue
                            if case .object = tool.inputSchema {
                                schema = tool.inputSchema
                            } else {
                                schema = .object(["type": .string("object"), "properties": .object([:])])
                            }
                            return .init(
                                name: tool.qualifiedName,
                                description: "[\(tool.serverName)] \(tool.description)",
                                inputSchema: schema
                            )
                        }

                    let trimmedSys = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    let body = AnthropicMessagesRequest(
                        model: model,
                        maxTokens: generation.maxTokens ?? 4096,
                        system: trimmedSys.isEmpty ? nil : trimmedSys,
                        messages: payloadMessages,
                        tools: toolPayloads,
                        temperature: generation.temperature,
                        topP: nil,
                        stream: true
                    )

                    let cfg = URLSessionConfiguration.default
                    cfg.timeoutIntervalForRequest = requestTimeoutSeconds ?? 120
                    cfg.timeoutIntervalForResource = 3600
                    let session = URLSession(configuration: cfg)

                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue(key, forHTTPHeaderField: "x-api-key")
                    req.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
                    req.httpBody = try JSONEncoder().encode(body)

                    let start = Date()
                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw LLMClientError.decodingError("Invalid HTTP response")
                    }

                    guard (200...299).contains(http.statusCode) else {
                        var errBytes: [UInt8] = []
                        for try await b in bytes {
                            errBytes.append(b)
                            if errBytes.count > 16_384 { break }
                        }
                        let errBody = String(bytes: errBytes, encoding: .utf8) ?? ""
                        throw LLMClientError.httpError(statusCode: http.statusCode, body: errBody)
                    }

                    var acc = AnthropicSSEAccumulator()
                    var emittedFinished = false

                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        let events = acc.processSSELine(line)
                        for ev in events {
                            if case .finished(let reason, let tcs, var m) = ev {
                                emittedFinished = true
                                var finalMetrics = m ?? acc.metrics
                                finalMetrics.durationMs = Date().timeIntervalSince(start) * 1000.0
                                m = finalMetrics
                                continuation.yield(.finished(finishReason: reason, toolCalls: tcs, metrics: finalMetrics))
                            } else {
                                continuation.yield(ev)
                            }
                        }
                    }

                    if !emittedFinished {
                        var finalMetrics = acc.metrics
                        finalMetrics.durationMs = Date().timeIntervalSince(start) * 1000.0
                        continuation.yield(.finished(
                            finishReason: acc.finishReason,
                            toolCalls: acc.orderedToolCalls,
                            metrics: finalMetrics
                        ))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: LLMClientError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    /// Converts Emerald's ChatMessage array into Anthropic's strict alternating `user`/`assistant` message list,
    /// coalescing consecutive `.tool` results into a single `user` turn of `tool_result` blocks.
    static func buildAnthropicMessages(from messages: [ChatMessage]) -> [AnthropicMessagesRequest.MessagePayload] {
        var result: [AnthropicMessagesRequest.MessagePayload] = []

        func appendTurn(role: String, blocks: [AnthropicMessagesRequest.ContentBlockPayload]) {
            guard !blocks.isEmpty else { return }
            if let last = result.last, last.role == role {
                result[result.count - 1].content.append(contentsOf: blocks)
            } else {
                result.append(.init(role: role, content: blocks))
            }
        }

        for msg in messages {
            switch msg.role {
            case .system:
                continue
            case .user:
                let content = msg.effectiveUserContentForModel
                if !content.isEmpty {
                    appendTurn(role: "user", blocks: [.text(content)])
                }
            case .assistant:
                var blocks: [AnthropicMessagesRequest.ContentBlockPayload] = []
                if !msg.content.isEmpty {
                    blocks.append(.text(msg.content))
                }
                for tc in msg.toolCalls {
                    let parsedInput = JSONValue.parse(tc.argumentsJSON) ?? .object([:])
                    let inputObj: JSONValue = (parsedInput.objectValue != nil) ? parsedInput : .object([:])
                    blocks.append(.toolUse(id: tc.id, name: tc.qualifiedName, input: inputObj))
                }
                appendTurn(role: "assistant", blocks: blocks)
            case .tool:
                if let tcID = msg.toolCallID {
                    appendTurn(role: "user", blocks: [.toolResult(toolUseID: tcID, content: msg.content)])
                }
            }
        }
        return result
    }
}
