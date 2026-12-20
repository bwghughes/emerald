import Foundation

// MARK: - /v1/models

public struct OpenAIModelsResponse: Codable, Sendable {
    public struct ModelEntry: Codable, Sendable {
        public var id: String
        public var ownedBy: String?
        public var contextWindow: Int?
        public var maxModelLen: Int?

        enum CodingKeys: String, CodingKey {
            case id
            case ownedBy = "owned_by"
            case contextWindow = "context_window"
            case maxModelLen = "max_model_len"
        }
    }

    public var data: [ModelEntry]
}

// MARK: - /v1/status (minillm live telemetry)

public struct MinillmStatus: Codable, Equatable, Sendable {
    public struct Engine: Codable, Equatable, Sendable {
        public var model: String?
        public var ctxSize: Int?
        public var kvType: String?
        public var specMode: String?
        public var specAcceptRate: Double?
        public var avgTokensPerStep: Double?

        enum CodingKeys: String, CodingKey {
            case model
            case ctxSize = "ctx_size"
            case kvType = "kv_type"
            case specMode = "spec_mode"
            case specAcceptRate = "spec_accept_rate"
            case avgTokensPerStep = "avg_tokens_per_step"
        }
    }

    public struct Memory: Codable, Equatable, Sendable {
        public var physFootprintGiB: Double?
        public var peakPhysFootprintGiB: Double?
        public var hostRAMGiB: Double?
        public var budgetCapGiB: Double?

        enum CodingKeys: String, CodingKey {
            case physFootprintGiB = "phys_footprint_gib"
            case peakPhysFootprintGiB = "peak_phys_footprint_gib"
            case hostRAMGiB = "host_ram_gib"
            case budgetCapGiB = "budget_cap_gib"
        }
    }

    public struct Scheduler: Codable, Equatable, Sendable {
        public var slotsTotal: Int?
        public var slotsActive: Int?
        public var slotsPrefilling: Int?
        public var slotsDecoding: Int?
        public var queueLen: Int?
        public var aggDecodeTPS: Double?

        enum CodingKeys: String, CodingKey {
            case slotsTotal = "slots_total"
            case slotsActive = "slots_active"
            case slotsPrefilling = "slots_prefilling"
            case slotsDecoding = "slots_decoding"
            case queueLen = "queue_len"
            case aggDecodeTPS = "agg_decode_tps"
        }
    }

    public struct Cache: Codable, Equatable, Sendable {
        public var promptCacheHitRate: Double?
        public var rawTurnCacheEntries: Int?

        enum CodingKeys: String, CodingKey {
            case promptCacheHitRate = "prompt_cache_hit_rate"
            case rawTurnCacheEntries = "raw_turn_cache_entries"
        }
    }

    public struct RequestSummary: Codable, Equatable, Identifiable, Sendable {
        public var id: String { reqID }
        public var reqID: String
        public var endpoint: String?
        public var status: String?
        public var finishReason: String?
        public var promptTokens: Int?
        public var cachedTokens: Int?
        public var decodedTokens: Int?
        public var reasoningTokens: Int?
        public var toolCalls: Int?
        public var ttftMs: Double?
        public var prefillTPS: Double?
        public var decodeTPS: Double?
        public var durationMs: Double?

        enum CodingKeys: String, CodingKey {
            case reqID = "req_id"
            case endpoint
            case status
            case finishReason = "finish_reason"
            case promptTokens = "prompt_tokens"
            case cachedTokens = "cached_tokens"
            case decodedTokens = "decoded_tokens"
            case reasoningTokens = "reasoning_tokens"
            case toolCalls = "tool_calls"
            case ttftMs = "ttft_ms"
            case prefillTPS = "prefill_tps"
            case decodeTPS = "decode_tps"
            case durationMs = "duration_ms"
        }
    }

    public var status: String?
    public var state: String?
    public var uptimeSeconds: Int?
    public var model: String?
    public var engine: Engine?
    public var memory: Memory?
    public var scheduler: Scheduler?
    public var cache: Cache?
    public var activeRequests: [RequestSummary]?
    public var recentRequests: [RequestSummary]?

    enum CodingKeys: String, CodingKey {
        case status
        case state
        case uptimeSeconds = "uptime_s"
        case model
        case engine
        case memory
        case scheduler
        case cache
        case activeRequests = "active_requests"
        case recentRequests = "recent_requests"
    }

    public var latestDecodeTPS: Double? {
        if let active = scheduler?.aggDecodeTPS, active > 0 {
            return active
        }
        return recentRequests?.first?.decodeTPS
    }

    public var displayModelName: String {
        let raw = model ?? engine?.model ?? "Unknown"
        return raw.replacingOccurrences(of: ".gguf", with: "")
    }
}

public enum ServerTelemetryState: Equatable, Sendable {
    case unknown
    case minillmOnline(MinillmStatus)
    case genericOnline(modelCount: Int)
    case onDeviceOnline(modelName: String)
    case offline(String)
}
