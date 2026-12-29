import Foundation
import EmeraldMCP

// MARK: - LLM Streaming Events & Errors

public enum LLMClientError: LocalizedError, Sendable {
    case invalidURL(String)
    case httpError(statusCode: Int, body: String)
    case clsSpillCapacityExceeded(message: String, metrics: CLSMetrics?)
    case decodingError(String)
    case localNetworkBlocked(host: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid endpoint URL: \(raw)"
        case .httpError(let code, let body):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Server returned HTTP \(code)"
            }
            return "Server returned HTTP \(code): \(trimmed.prefix(400))"
        case .clsSpillCapacityExceeded(let message, _):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Context exceeded CLS-v2 capacity (HTTP 422 fail-closed spill)."
            }
            return trimmed
        case .decodingError(let msg):
            return "Failed to decode server response: \(msg)"
        case .localNetworkBlocked(let host):
            return "macOS blocked local network access to \(host). Enable Emerald in System Settings → Privacy & Security → Local Network, then retry."
        case .cancelled:
            return "Generation stopped."
        }
    }
}

public struct StreamedToolCall: Equatable, Sendable {
    public var index: Int
    public var id: String
    public var name: String
    public var arguments: String

    public init(index: Int, id: String, name: String, arguments: String) {
        self.index = index
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public enum LLMStreamEvent: Sendable {
    case contentDelta(String)
    case reasoningDelta(String)
    case toolCallsUpdated([StreamedToolCall])
    case metricsUpdated(MessageMetrics)
    case finished(finishReason: String?, toolCalls: [StreamedToolCall], metrics: MessageMetrics?)
}

// MARK: - OpenAI Chat Completions Request DTOs

struct ChatCompletionRequest: Encodable, Sendable {
    struct MessagePayload: Encodable, Sendable {
        struct ToolCallPayload: Encodable, Sendable {
            struct FunctionPayload: Encodable, Sendable {
                var name: String
                var arguments: String
            }
            var id: String
            var type: String = "function"
            var function: FunctionPayload
        }

        var role: String
        var content: String?
        var toolCalls: [ToolCallPayload]?
        var toolCallID: String?
        var name: String?

        enum CodingKeys: String, CodingKey {
            case role
            case content
            case toolCalls = "tool_calls"
            case toolCallID = "tool_call_id"
            case name
        }
    }

    struct ToolDefinitionPayload: Encodable, Sendable {
        struct FunctionDef: Encodable, Sendable {
            var name: String
            var description: String
            var parameters: JSONValue
        }
        var type: String = "function"
        var function: FunctionDef
    }

    struct StreamOptions: Encodable, Sendable {
        var includeUsage: Bool = true
        enum CodingKeys: String, CodingKey {
            case includeUsage = "include_usage"
        }
    }

    var model: String
    var messages: [MessagePayload]
    var stream: Bool = true
    var streamOptions: StreamOptions? = StreamOptions()
    var temperature: Double?
    var topP: Double?
    var maxTokens: Int?
    var tools: [ToolDefinitionPayload]?
    var clsMode: String?

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case stream
        case streamOptions = "stream_options"
        case temperature
        case topP = "top_p"
        case maxTokens = "max_tokens"
        case tools
        case clsMode = "cls_mode"
    }
}

// MARK: - OpenAI SSE Chunk DTOs & Stateful Parser

struct ChatCompletionChunk: Decodable, Sendable {
    struct Choice: Decodable, Sendable {
        struct Delta: Decodable, Sendable {
            struct ToolCallDelta: Decodable, Sendable {
                struct FunctionDelta: Decodable, Sendable {
                    var name: String?
                    var arguments: String?
                }
                var index: Int?
                var id: String?
                var type: String?
                var function: FunctionDelta?
            }

            var role: String?
            var content: String?
            var reasoningContent: String?
            var reasoning: String?
            var toolCalls: [ToolCallDelta]?

            enum CodingKeys: String, CodingKey {
                case role
                case content
                case reasoningContent = "reasoning_content"
                case reasoning
                case toolCalls = "tool_calls"
            }
        }

        var index: Int?
        var delta: Delta?
        var finishReason: String?

        enum CodingKeys: String, CodingKey {
            case index
            case delta
            case finishReason = "finish_reason"
        }
    }

    struct Usage: Decodable, Sendable {
        struct PromptDetails: Decodable, Sendable {
            var cachedTokens: Int?
            enum CodingKeys: String, CodingKey { case cachedTokens = "cached_tokens" }
        }
        struct CompletionDetails: Decodable, Sendable {
            var reasoningTokens: Int?
            enum CodingKeys: String, CodingKey { case reasoningTokens = "reasoning_tokens" }
        }

        var promptTokens: Int?
        var completionTokens: Int?
        var totalTokens: Int?
        var promptTokensDetails: PromptDetails?
        var completionTokensDetails: CompletionDetails?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case totalTokens = "total_tokens"
            case promptTokensDetails = "prompt_tokens_details"
            case completionTokensDetails = "completion_tokens_details"
        }
    }

    struct Timings: Decodable, Sendable {
        var promptN: Int?
        var promptMs: Double?
        var promptPerSecond: Double?
        var predictedN: Int?
        var predictedMs: Double?
        var predictedPerSecond: Double?
        var reusedTokens: Int?
        var cls: CLSMetrics?

        enum CodingKeys: String, CodingKey {
            case promptN = "prompt_n"
            case promptMs = "prompt_ms"
            case promptPerSecond = "prompt_per_second"
            case predictedN = "predicted_n"
            case predictedMs = "predicted_ms"
            case predictedPerSecond = "predicted_per_second"
            case reusedTokens = "reused_tokens"
            case cls
        }
    }

    var id: String?
    var choices: [Choice]?
    var usage: Usage?
    var timings: Timings?
}

/// Stateful SSE line parser that handles:
/// - `reasoning_content` / `reasoning` deltas
/// - Inline `<think>...</think>` tags inside `content` deltas
/// - Indexed `tool_calls` delta accumulation
/// - `usage` and `minillm` `timings` extraction
public struct SSEStreamAccumulator: Sendable {
    private var toolCallsByIndex: [Int: StreamedToolCall] = [:]
    private var inThinkTag: Bool = false
    private var tagBuffer: String = ""
    public private(set) var finishReason: String?
    public private(set) var metrics: MessageMetrics?

    public init() {}

    public var orderedToolCalls: [StreamedToolCall] {
        toolCallsByIndex.keys.sorted().compactMap { toolCallsByIndex[$0] }
    }

    public mutating func processSSELine(_ rawLine: String) -> [LLMStreamEvent] {
        let line = rawLine.trimmingCharacters(in: CharacterSet.newlines)
        guard !line.isEmpty else { return [] }
        // Ignore SSE comments like `: admitted slot=0`
        if line.hasPrefix(":") { return [] }
        guard line.hasPrefix("data:") else { return [] }

        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            var events = flushTagBuffer()
            events.append(.finished(finishReason: finishReason, toolCalls: orderedToolCalls, metrics: metrics))
            return events
        }

        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(ChatCompletionChunk.self, from: data) else {
            return []
        }

        var events: [LLMStreamEvent] = []

        if let choice = chunk.choices?.first {
            if let reason = choice.finishReason, !reason.isEmpty {
                self.finishReason = reason
            }

            if let delta = choice.delta {
                if let reasoning = delta.reasoningContent ?? delta.reasoning, !reasoning.isEmpty {
                    events.append(.reasoningDelta(reasoning))
                }

                if let content = delta.content, !content.isEmpty {
                    events.append(contentsOf: processContentWithThinkTags(content))
                }

                if let tcDeltas = delta.toolCalls, !tcDeltas.isEmpty {
                    for tc in tcDeltas {
                        let idx = tc.index ?? toolCallsByIndex.count
                        var existing = toolCallsByIndex[idx] ?? StreamedToolCall(
                            index: idx,
                            id: tc.id ?? "call_\(idx)_\(UUID().uuidString.prefix(8))",
                            name: "",
                            arguments: ""
                        )
                        if let id = tc.id, !id.isEmpty {
                            existing.id = id
                        }
                        if let namePart = tc.function?.name, !namePart.isEmpty {
                            existing.name += namePart
                        }
                        if let argPart = tc.function?.arguments, !argPart.isEmpty {
                            existing.arguments += argPart
                        }
                        toolCallsByIndex[idx] = existing
                    }
                    events.append(.toolCallsUpdated(orderedToolCalls))
                }
            }
        }

        if chunk.usage != nil || chunk.timings != nil {
            var m = metrics ?? MessageMetrics()
            if let u = chunk.usage {
                m.promptTokens = u.promptTokens ?? m.promptTokens
                m.completionTokens = u.completionTokens ?? m.completionTokens
                m.cachedTokens = u.promptTokensDetails?.cachedTokens ?? m.cachedTokens
                m.reasoningTokens = u.completionTokensDetails?.reasoningTokens ?? m.reasoningTokens
            }
            if let t = chunk.timings {
                m.decodeTokensPerSecond = t.predictedPerSecond ?? m.decodeTokensPerSecond
                m.prefillTokensPerSecond = t.promptPerSecond ?? m.prefillTokensPerSecond
                if let pMs = t.promptMs, let gMs = t.predictedMs {
                    m.durationMs = pMs + gMs
                }
                if m.cachedTokens == nil, let reused = t.reusedTokens {
                    m.cachedTokens = reused
                }
                if let cls = t.cls {
                    m.cls = cls
                }
            }
            metrics = m
            events.append(.metricsUpdated(m))
        }

        return events
    }

    public mutating func flushTagBuffer() -> [LLMStreamEvent] {
        guard !tagBuffer.isEmpty else { return [] }
        let leftover = tagBuffer
        tagBuffer = ""
        return [inThinkTag ? .reasoningDelta(leftover) : .contentDelta(leftover)]
    }

    private mutating func processContentWithThinkTags(_ text: String) -> [LLMStreamEvent] {
        tagBuffer += text
        var events: [LLMStreamEvent] = []

        while !tagBuffer.isEmpty {
            if !inThinkTag {
                if let openRange = tagBuffer.range(of: "<think>") {
                    let before = String(tagBuffer[..<openRange.lowerBound])
                    if !before.isEmpty { events.append(.contentDelta(before)) }
                    tagBuffer = String(tagBuffer[openRange.upperBound...])
                    inThinkTag = true
                    continue
                }
                // Hold back potential partial `<think>` prefix at tail
                if let partialLen = trailingPartialTagLength(in: tagBuffer, tag: "<think>") {
                    let safeEnd = tagBuffer.index(tagBuffer.endIndex, offsetBy: -partialLen)
                    let safe = String(tagBuffer[..<safeEnd])
                    if !safe.isEmpty { events.append(.contentDelta(safe)) }
                    tagBuffer = String(tagBuffer[safeEnd...])
                    break
                } else {
                    events.append(.contentDelta(tagBuffer))
                    tagBuffer = ""
                    break
                }
            } else {
                if let closeRange = tagBuffer.range(of: "</think>") {
                    let thought = String(tagBuffer[..<closeRange.lowerBound])
                    if !thought.isEmpty { events.append(.reasoningDelta(thought)) }
                    tagBuffer = String(tagBuffer[closeRange.upperBound...])
                    inThinkTag = false
                    continue
                }
                if let partialLen = trailingPartialTagLength(in: tagBuffer, tag: "</think>") {
                    let safeEnd = tagBuffer.index(tagBuffer.endIndex, offsetBy: -partialLen)
                    let safe = String(tagBuffer[..<safeEnd])
                    if !safe.isEmpty { events.append(.reasoningDelta(safe)) }
                    tagBuffer = String(tagBuffer[safeEnd...])
                    break
                } else {
                    events.append(.reasoningDelta(tagBuffer))
                    tagBuffer = ""
                    break
                }
            }
        }

        return events
    }

    private func trailingPartialTagLength(in text: String, tag: String) -> Int? {
        let maxLen = min(text.count, tag.count - 1)
        guard maxLen > 0 else { return nil }
        for len in stride(from: maxLen, through: 1, by: -1) {
            if text.hasSuffix(tag.prefix(len)) {
                return len
            }
        }
        return nil
    }
}

// MARK: - LLMClient

public final class LLMClient: Sendable {
    private let session: URLSession
    private let telemetrySession: URLSession

    public init() {
        let chatConfig = URLSessionConfiguration.default
        chatConfig.timeoutIntervalForRequest = 300
        chatConfig.timeoutIntervalForResource = 3600
        self.session = URLSession(configuration: chatConfig)

        let statusConfig = URLSessionConfiguration.ephemeral
        statusConfig.timeoutIntervalForRequest = 4
        statusConfig.timeoutIntervalForResource = 5
        self.telemetrySession = URLSession(configuration: statusConfig)
    }

    // MARK: - Fetch Models

    public func fetchModels(profile: EndpointProfile, apiKeyOverride: String? = nil) async throws -> [String] {
        guard let url = EndpointURLNormalizer.modelsURL(baseURL: profile.baseURL) else {
            throw LLMClientError.invalidURL(profile.baseURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        applyAuth(to: &req, apiKey: apiKeyOverride ?? profile.apiKey)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await telemetrySession.data(for: req)
        } catch {
            throw Self.mapNetworkError(error, url: url)
        }
        guard let http = response as? HTTPURLResponse else {
            throw LLMClientError.decodingError("Non-HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMClientError.httpError(statusCode: http.statusCode, body: body)
        }

        let decoded = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
        return decoded.data.map(\.id)
    }

    // MARK: - Fetch Telemetry (/v1/status with fallback to /v1/models)

    public func fetchServerTelemetry(profile: EndpointProfile, apiKeyOverride: String? = nil) async -> ServerTelemetryState {
        let effectiveKey = apiKeyOverride ?? profile.apiKey
        if profile.pollMinillmStatus,
           let statusURL = EndpointURLNormalizer.statusAPIURL(baseURL: profile.baseURL) {
            var req = URLRequest(url: statusURL)
            req.httpMethod = "GET"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            applyAuth(to: &req, apiKey: effectiveKey)

            do {
                let (data, response) = try await telemetrySession.data(for: req)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let status = try? JSONDecoder().decode(MinillmStatus.self, from: data),
                   (status.model != nil || status.engine != nil || status.status != nil) {
                    return .minillmOnline(status)
                }
            } catch {
                let mapped = Self.mapNetworkError(error, url: statusURL)
                if case .localNetworkBlocked = mapped as? LLMClientError {
                    return .offline(mapped.localizedDescription)
                }
                if (error as NSError).code == NSURLErrorCannotConnectToHost ||
                    (error as NSError).code == NSURLErrorTimedOut ||
                    (error as NSError).code == NSURLErrorNotConnectedToInternet {
                    return .offline(mapped.localizedDescription)
                }
            }
        }

        // Generic OpenAI-compatible fallback
        do {
            let models = try await fetchModels(profile: profile, apiKeyOverride: effectiveKey)
            return .genericOnline(modelCount: models.count)
        } catch {
            return .offline(error.localizedDescription)
        }
    }

    // MARK: - Request Construction & Error Parsing

    private struct CLSSpillErrorEnvelope: Decodable {
        struct ErrorDetail: Decodable {
            var type: String?
            var code: String?
            var message: String?
            var cls: CLSMetrics?
        }
        var error: ErrorDetail?
    }

    /// Classifies HTTP error responses, parsing `minillm`'s fail-closed HTTP 422
    /// `cls_spill_capacity_exceeded` payload into `.clsSpillCapacityExceeded`.
    public static func parseHTTPError(statusCode: Int, body: String) -> LLMClientError {
        if statusCode == 422,
           let data = body.data(using: .utf8),
           let envelope = try? JSONDecoder().decode(CLSSpillErrorEnvelope.self, from: data),
           let detail = envelope.error,
           (detail.code == "cls_spill_capacity_exceeded" || detail.type == "cls_spill_capacity_exceeded") {
            let message = detail.message ?? "CLS-v2 fail-closed spill boundary triggered."
            return .clsSpillCapacityExceeded(message: message, metrics: detail.cls)
        }
        return .httpError(statusCode: statusCode, body: body)
    }

    /// Builds the `POST /v1/chat/completions` `URLRequest`, attaching `X-Session-Id` and optional
    /// `"cls_mode"` strictly for `minillm` / local OpenAI-compatible endpoints (omitting both for cloud endpoints).
    public func buildChatCompletionURLRequest(
        profile: EndpointProfile,
        apiKeyOverride: String? = nil,
        model: String,
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [MCPTool],
        generation: GenerationParameters,
        requestTimeoutSeconds: Double? = nil,
        sessionID: String? = nil,
        clsMode: String? = nil
    ) throws -> URLRequest {
        guard let url = EndpointURLNormalizer.chatCompletionsURL(baseURL: profile.baseURL) else {
            throw LLMClientError.invalidURL(profile.baseURL)
        }

        var payloadMessages: [ChatCompletionRequest.MessagePayload] = []
        let trimmedSys = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSys.isEmpty {
            payloadMessages.append(.init(role: "system", content: trimmedSys))
        }

        for msg in messages {
            switch msg.role {
            case .system:
                payloadMessages.append(.init(role: "system", content: msg.content))
            case .user:
                payloadMessages.append(.init(role: "user", content: msg.effectiveUserContentForModel))
            case .assistant:
                let tcPayloads: [ChatCompletionRequest.MessagePayload.ToolCallPayload]? = msg.toolCalls.isEmpty
                    ? nil
                    : msg.toolCalls.map { tc in
                        .init(
                            id: tc.id,
                            function: .init(name: tc.qualifiedName, arguments: tc.argumentsJSON)
                        )
                    }
                payloadMessages.append(.init(
                    role: "assistant",
                    content: msg.content.isEmpty && tcPayloads != nil ? nil : msg.content,
                    toolCalls: tcPayloads
                ))
            case .tool:
                payloadMessages.append(.init(
                    role: "tool",
                    content: msg.content,
                    toolCallID: msg.toolCallID,
                    name: msg.toolName
                ))
            }
        }

        let toolPayloads: [ChatCompletionRequest.ToolDefinitionPayload]? = tools.isEmpty
            ? nil
            : tools.map { tool in
                let schema: JSONValue
                if case .object = tool.inputSchema {
                    schema = tool.inputSchema
                } else {
                    schema = .object(["type": .string("object"), "properties": .object([:])])
                }
                return .init(
                    function: .init(
                        name: tool.qualifiedName,
                        description: "[\(tool.serverName)] \(tool.description)",
                        parameters: schema
                    )
                )
            }

        let supportsMinillm = profile.supportsMinillmExtensions
        let effectiveCLSMode: String? = {
            guard supportsMinillm,
                  let raw = clsMode?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            return raw
        }()

        let body = ChatCompletionRequest(
            model: model,
            messages: payloadMessages,
            stream: true,
            streamOptions: .init(includeUsage: true),
            temperature: generation.temperature,
            topP: generation.topP,
            maxTokens: generation.maxTokens,
            tools: toolPayloads,
            clsMode: effectiveCLSMode
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if supportsMinillm,
           let trimmedSession = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedSession.isEmpty {
            req.setValue(trimmedSession, forHTTPHeaderField: "X-Session-Id")
        }
        if let timeout = requestTimeoutSeconds {
            req.timeoutInterval = timeout
        }
        applyAuth(to: &req, apiKey: apiKeyOverride ?? profile.apiKey)
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }

    // MARK: - Stream Chat Completion

    public func streamChatCompletion(
        profile: EndpointProfile,
        apiKeyOverride: String? = nil,
        model: String,
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [MCPTool],
        generation: GenerationParameters,
        requestTimeoutSeconds: Double? = nil,
        sessionID: String? = nil,
        clsMode: String? = nil
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = try buildChatCompletionURLRequest(
                        profile: profile,
                        apiKeyOverride: apiKeyOverride,
                        model: model,
                        systemPrompt: systemPrompt,
                        messages: messages,
                        tools: tools,
                        generation: generation,
                        requestTimeoutSeconds: requestTimeoutSeconds,
                        sessionID: sessionID,
                        clsMode: clsMode
                    )
                    guard let url = req.url else {
                        throw LLMClientError.invalidURL(profile.baseURL)
                    }

                    let bytes: URLSession.AsyncBytes
                    let response: URLResponse
                    do {
                        (bytes, response) = try await session.bytes(for: req)
                    } catch {
                        throw Self.mapNetworkError(error, url: url)
                    }
                    guard let http = response as? HTTPURLResponse else {
                        throw LLMClientError.decodingError("Invalid HTTP response")
                    }

                    guard (200...299).contains(http.statusCode) else {
                        var errorBytes: [UInt8] = []
                        for try await byte in bytes {
                            errorBytes.append(byte)
                            if errorBytes.count > 16_384 { break }
                        }
                        let errorBody = String(bytes: errorBytes, encoding: .utf8) ?? ""
                        throw Self.parseHTTPError(statusCode: http.statusCode, body: errorBody)
                    }

                    var accumulator = SSEStreamAccumulator()
                    var emittedFinished = false

                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        let events = accumulator.processSSELine(line)
                        for ev in events {
                            if case .finished = ev { emittedFinished = true }
                            continuation.yield(ev)
                        }
                    }

                    if !emittedFinished {
                        for ev in accumulator.flushTagBuffer() {
                            continuation.yield(ev)
                        }
                        continuation.yield(.finished(
                            finishReason: accumulator.finishReason,
                            toolCalls: accumulator.orderedToolCalls,
                            metrics: accumulator.metrics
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

    private func applyAuth(to request: inout URLRequest, apiKey: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        }
    }

    public static func isLocalNetworkHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h.hasSuffix(".local") { return true }
        if h.hasPrefix("192.168.") || h.hasPrefix("10.") { return true }
        if h.hasPrefix("172.") {
            let parts = h.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    private static func mapNetworkError(_ error: Error, url: URL) -> Error {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain,
           nsErr.code == NSURLErrorNotConnectedToInternet,
           let host = url.host,
           isLocalNetworkHost(host) {
            return LLMClientError.localNetworkBlocked(host: host)
        }
        return error
    }
}
