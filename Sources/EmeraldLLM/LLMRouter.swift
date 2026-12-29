import Foundation
import EmeraldMCP

/// Reusable multi-provider LLM router supporting OpenAI-compatible servers (minillm, OpenAI,
/// Google Gemini, OpenRouter), native Anthropic Claude, and Apple On-Device Foundation Models,
/// with standardized QoS failover classification.
public final class LLMRouter: Sendable {
    public let openAIClient: LLMClient
    public let anthropicClient: AnthropicClient

    public init(
        openAIClient: LLMClient = LLMClient(),
        anthropicClient: AnthropicClient = AnthropicClient()
    ) {
        self.openAIClient = openAIClient
        self.anthropicClient = anthropicClient
    }

    public func fetchModels(profile: EndpointProfile, apiKey: String) async throws -> [String] {
        switch profile.providerKind {
        case .appleFoundationModel:
            let state = OnDeviceFoundationModelClient.checkAvailability()
            if case .offline(let reason) = state {
                throw OnDeviceModelError.unavailable(reason)
            }
            return [OnDeviceFoundationModelClient.modelDisplayName]
        case .anthropic:
            return try await anthropicClient.fetchModels(profile: profile, apiKey: apiKey)
        case .openAICompatible:
            return try await openAIClient.fetchModels(profile: profile, apiKeyOverride: apiKey)
        }
    }

    public func fetchTelemetry(profile: EndpointProfile, apiKey: String) async -> ServerTelemetryState {
        switch profile.providerKind {
        case .appleFoundationModel:
            return OnDeviceFoundationModelClient.checkAvailability()
        case .anthropic:
            if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .offline("Anthropic API key not set. Save your key in Settings → Models & Endpoints.")
            }
            return .genericOnline(modelCount: max(1, profile.availableModels.count))
        case .openAICompatible:
            return await openAIClient.fetchServerTelemetry(profile: profile, apiKeyOverride: apiKey)
        }
    }

    public func streamHTTPCompletion(
        profile: EndpointProfile,
        apiKey: String,
        model: String,
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [MCPTool],
        generation: GenerationParameters,
        requestTimeoutSeconds: Double? = nil,
        sessionID: String? = nil,
        clsMode: String? = nil
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        switch profile.providerKind {
        case .anthropic:
            return anthropicClient.streamChatCompletion(
                profile: profile,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                messages: messages,
                tools: tools,
                generation: generation,
                requestTimeoutSeconds: requestTimeoutSeconds
            )
        case .openAICompatible:
            return openAIClient.streamChatCompletion(
                profile: profile,
                apiKeyOverride: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                messages: messages,
                tools: tools,
                generation: generation,
                requestTimeoutSeconds: requestTimeoutSeconds,
                sessionID: sessionID,
                clsMode: clsMode
            )
        case .appleFoundationModel:
            return AsyncThrowingStream { cont in
                cont.finish(throwing: OnDeviceModelError.unavailable("Use OnDeviceFoundationModelClient.streamChat for on-device profiles."))
            }
        }
    }

    public static func isFailoverEligibleError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let llmErr = error as? LLMClientError {
            switch llmErr {
            case .cancelled, .clsSpillCapacityExceeded:
                return false
            case .localNetworkBlocked:
                return true
            case .httpError(let code, _):
                return code == 408 || code == 429 || (500...599).contains(code)
            case .invalidURL, .decodingError:
                return true
            }
        }
        if let onDeviceErr = error as? OnDeviceModelError {
            switch onDeviceErr {
            case .cancelled: return false
            case .unsupportedOS, .unavailable: return true
            }
        }
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            return nsErr.code != NSURLErrorCancelled
        }
        return true
    }
}
