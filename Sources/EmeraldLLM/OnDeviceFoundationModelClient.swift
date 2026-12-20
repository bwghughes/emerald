import Foundation
import EmeraldMCP
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum OnDeviceModelError: LocalizedError, Sendable {
    case unsupportedOS
    case unavailable(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "Apple On-Device Foundation Model requires macOS 26.0 or later."
        case .unavailable(let reason):
            return reason
        case .cancelled:
            return "Generation stopped."
        }
    }
}

public enum OnDeviceStreamEvent: Sendable {
    case contentDelta(String)
    case finished(durationMs: Double)
}

/// Callback invoked when Apple's on-device Foundation Model calls an MCP tool.
/// Receives `(MCPTool, argumentsJSON)` and returns the text result to feed back to the model.
public typealias OnDeviceMCPToolInvoker = @Sendable (MCPTool, String) async -> String

public enum OnDeviceFoundationModelClient {

    public static let modelDisplayName = "Apple On-Device Foundation Model"

    public static func checkAvailability() -> ServerTelemetryState {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .onDeviceOnline(modelName: modelDisplayName)
            case .unavailable(let reason):
                return .offline(describeUnavailable(reason))
            @unknown default:
                return .offline("Apple On-Device Foundation Model is currently unavailable.")
            }
        }
        #endif
        return .offline("Requires macOS 26.0 or later with Apple Intelligence.")
    }

    public static func streamChat(
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [MCPTool],
        generation: GenerationParameters,
        toolInvoker: @escaping OnDeviceMCPToolInvoker
    ) -> AsyncThrowingStream<OnDeviceStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                #if canImport(FoundationModels)
                if #available(macOS 26.0, iOS 26.0, *) {
                    do {
                        let model = SystemLanguageModel.default
                        if case .unavailable(let reason) = model.availability {
                            throw OnDeviceModelError.unavailable(describeUnavailable(reason))
                        }

                        // Bridge Emerald MCP tools into native FoundationModels.Tool instances
                        let bridgedTools: [any FoundationModels.Tool] = tools.compactMap { tool in
                            try? DynamicMCPFoundationTool(mcpTool: tool, invoker: toolInvoker)
                        }

                        let (instructions, latestPrompt) = buildInstructionsAndPrompt(
                            systemPrompt: systemPrompt,
                            messages: messages
                        )

                        let session = LanguageModelSession(
                            model: model,
                            tools: bridgedTools,
                            instructions: instructions
                        )

                        var options = GenerationOptions(
                            temperature: generation.temperature,
                            maximumResponseTokens: generation.maxTokens
                        )
                        if generation.temperature <= 0.05 {
                            options.sampling = .greedy
                        }

                        let start = Date()
                        let responseStream = session.streamResponse(to: latestPrompt, options: options)
                        var emittedSoFar = ""

                        for try await snapshot in responseStream {
                            try Task.checkCancellation()
                            let fullText = snapshot.content
                            if fullText.count > emittedSoFar.count && fullText.hasPrefix(emittedSoFar) {
                                let delta = String(fullText.dropFirst(emittedSoFar.count))
                                emittedSoFar = fullText
                                if !delta.isEmpty {
                                    continuation.yield(.contentDelta(delta))
                                }
                            } else if fullText != emittedSoFar {
                                // Fallback if snapshot adjusted prefix
                                emittedSoFar = fullText
                                continuation.yield(.contentDelta(fullText))
                            }
                        }

                        let elapsedMs = Date().timeIntervalSince(start) * 1000.0
                        continuation.yield(.finished(durationMs: elapsedMs))
                        continuation.finish()
                    } catch is CancellationError {
                        continuation.finish(throwing: OnDeviceModelError.cancelled)
                    } catch {
                        continuation.finish(throwing: error)
                    }
                    return
                }
                #endif
                continuation.finish(throwing: OnDeviceModelError.unsupportedOS)
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    // MARK: - Prompt & History Composition

    private static func buildInstructionsAndPrompt(
        systemPrompt: String,
        messages: [ChatMessage]
    ) -> (instructions: String, latestPrompt: String) {
        let userAndAssistant = messages.filter { $0.role == .user || $0.role == .assistant }
        let latestUser = userAndAssistant.last(where: { $0.role == .user })
        let latestPrompt = latestUser?.effectiveUserContentForModel ?? "Hello"

        var priorLines: [String] = []
        if let lastID = latestUser?.id {
            let priorMessages = userAndAssistant
                .filter { $0.id != lastID }
                .suffix(6) // Keep concise to respect Apple's on-device context window
            for msg in priorMessages {
                let roleLabel = msg.role == .user ? "User" : "Assistant"
                let text = msg.role == .user ? msg.effectiveUserContentForModel : msg.content
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let clipped = trimmed.count > 600 ? String(trimmed.prefix(600)) + "…" : trimmed
                priorLines.append("\(roleLabel): \(clipped)")
            }
        }

        var instructionParts: [String] = []
        let trimmedSys = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSys.isEmpty {
            instructionParts.append(trimmedSys)
        }
        if !priorLines.isEmpty {
            instructionParts.append("Recent conversation context:\n" + priorLines.joined(separator: "\n"))
        }

        return (instructionParts.joined(separator: "\n\n"), latestPrompt)
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, *)
    private static func describeUnavailable(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible:
            return "This Mac does not support Apple Intelligence on-device Foundation Models."
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is disabled. Enable it in System Settings → Apple Intelligence & Siri."
        case .modelNotReady:
            return "Apple's on-device Foundation Model is still downloading or preparing. Try again shortly."
        @unknown default:
            return "Apple On-Device Foundation Model is currently unavailable."
        }
    }
    #endif
}

// MARK: - Dynamic MCP Tool Bridge for Apple FoundationModels

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
public struct DynamicMCPFoundationTool: FoundationModels.Tool, Sendable {
    public typealias Arguments = GeneratedContent
    public typealias Output = String

    public let mcpTool: MCPTool
    public let parameters: GenerationSchema
    public let invoker: OnDeviceMCPToolInvoker

    public var name: String { mcpTool.qualifiedName }
    public var description: String {
        let raw = mcpTool.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return "MCP tool \(mcpTool.name) on \(mcpTool.serverName)" }
        return raw.count > 260 ? String(raw.prefix(260)) : raw
    }

    public init(mcpTool: MCPTool, invoker: @escaping OnDeviceMCPToolInvoker) throws {
        self.mcpTool = mcpTool
        self.invoker = invoker
        let root = Self.convertObjectSchema(name: mcpTool.qualifiedName, json: mcpTool.inputSchema)
        self.parameters = try GenerationSchema(root: root, dependencies: [])
    }

    public func call(arguments: GeneratedContent) async throws -> String {
        let argsJSON = arguments.jsonString
        let rawResult = await invoker(mcpTool, argsJSON)
        return Self.compactToolResultForOnDeviceContext(rawResult)
    }

    /// Compacts tool outputs for Apple's on-device context window:
    /// if a Starling tool returns `BankingToolReport`, strips the duplicate `jsonPayload`
    /// while preserving the exact `headline`, `adviceLine`, and `summaryMarkdown`.
    private static func compactToolResultForOnDeviceContext(_ text: String) -> String {
        struct BankingReportSlim: Decodable {
            var headline: String
            var adviceLine: String
            var summaryMarkdown: String
        }
        if let data = text.data(using: .utf8),
           let report = try? JSONDecoder().decode(BankingReportSlim.self, from: data) {
            let combined = """
            Headline: \(report.headline)
            Advice: \(report.adviceLine)

            \(report.summaryMarkdown)
            """
            return combined.count > 4500 ? String(combined.prefix(4500)) + "\n…(truncated)" : combined
        }
        return text.count > 4500 ? String(text.prefix(4500)) + "\n…(truncated)" : text
    }

    private static func convertObjectSchema(name: String, json: JSONValue) -> DynamicGenerationSchema {
        guard case .object(let dict) = json else {
            return DynamicGenerationSchema(name: name, properties: [])
        }
        let desc = dict["description"]?.stringValue
        let requiredNames = Set(dict["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let propsDict = dict["properties"]?.objectValue ?? [:]

        let properties: [DynamicGenerationSchema.Property] = propsDict
            .sorted { $0.key < $1.key }
            .map { key, propSchema in
                let propDesc = propSchema.objectValue?["description"]?.stringValue
                let child = convertValueSchema(name: "\(name)_\(key)", json: propSchema)
                return DynamicGenerationSchema.Property(
                    name: key,
                    description: propDesc,
                    schema: child,
                    isOptional: !requiredNames.contains(key)
                )
            }

        return DynamicGenerationSchema(name: name, description: desc, properties: properties)
    }

    private static func convertValueSchema(name: String, json: JSONValue) -> DynamicGenerationSchema {
        guard case .object(let dict) = json else {
            return DynamicGenerationSchema(type: String.self)
        }

        if let enumVals = dict["enum"]?.arrayValue {
            let stringChoices = enumVals.compactMap(\.stringValue)
            if !stringChoices.isEmpty {
                return DynamicGenerationSchema(
                    name: name,
                    description: dict["description"]?.stringValue,
                    anyOf: stringChoices
                )
            }
        }

        // Handle JSON Schema `type` as string or array (e.g. ["string", "null"])
        let typeName: String
        if let t = dict["type"]?.stringValue {
            typeName = t
        } else if let arr = dict["type"]?.arrayValue {
            typeName = arr.compactMap(\.stringValue).first(where: { $0 != "null" }) ?? "string"
        } else if dict["properties"] != nil {
            typeName = "object"
        } else {
            typeName = "string"
        }

        switch typeName {
        case "integer":
            return DynamicGenerationSchema(type: Int.self)
        case "number":
            return DynamicGenerationSchema(type: Double.self)
        case "boolean":
            return DynamicGenerationSchema(type: Bool.self)
        case "array":
            let itemSchema = dict["items"].map { convertValueSchema(name: "\(name)_item", json: $0) }
                ?? DynamicGenerationSchema(type: String.self)
            return DynamicGenerationSchema(arrayOf: itemSchema)
        case "object":
            return convertObjectSchema(name: name, json: json)
        default:
            return DynamicGenerationSchema(type: String.self)
        }
    }
}
#endif
