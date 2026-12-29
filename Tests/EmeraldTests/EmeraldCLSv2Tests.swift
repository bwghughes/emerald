import Foundation
import Testing
@testable import EmeraldAgent
@testable import EmeraldCore
@testable import EmeraldLLM
@testable import EmeraldMCP

@Suite("Emerald Hybrid CLS-v2 Integration Tests")
struct EmeraldCLSv2Tests {

    // MARK: - 1. MinillmStatus.CLS Decoding

    @Test("MinillmStatus decodes full 15-field /v1/status cls telemetry block")
    func minillmStatusDecodesFullCLSPayload() throws {
        let json = """
        {
          "status": "ok",
          "state": "idle",
          "uptime_s": 4200,
          "model": "Qwen4-35B.gguf",
          "engine": {
            "model": "Qwen4-35B.gguf",
            "ctx_size": 65536
          },
          "cls": {
            "mode": "auto",
            "salience_mode": "hybrid",
            "neocortex_mode": "deltanet",
            "threshold_tokens": 32768,
            "max_hippo_tokens": 1536,
            "budget_bytes": 33554432,
            "active_sessions": 3,
            "total_cls_requests": 27,
            "cold_prefills": 5,
            "warm_hits": 14,
            "diff_updates": 8,
            "escalations_to_standard_kv": 2,
            "fail_closed_spills": 1,
            "avg_noise_shed_ratio": 0.64,
            "total_register_bytes": 12960
          }
        }
        """

        let status = try JSONDecoder().decode(MinillmStatus.self, from: Data(json.utf8))
        let cls = try #require(status.cls)
        #expect(cls.mode == "auto")
        #expect(cls.salienceMode == "hybrid")
        #expect(cls.neocortexMode == "deltanet")
        #expect(cls.thresholdTokens == 32768)
        #expect(cls.maxHippoTokens == 1536)
        #expect(cls.budgetBytes == 33554432)
        #expect(cls.activeSessions == 3)
        #expect(cls.totalCLSRequests == 27)
        #expect(cls.coldPrefills == 5)
        #expect(cls.warmHits == 14)
        #expect(cls.diffUpdates == 8)
        #expect(cls.escalationsToStandardKV == 2)
        #expect(cls.failClosedSpills == 1)
        #expect(abs((cls.avgNoiseShedRatio ?? 0) - 0.64) < 0.0001)
        #expect(cls.totalRegisterBytes == 12960)
        #expect(cls.isActive == true)
    }

    @Test("MinillmStatus remains backwards compatible when /v1/status omits cls")
    func minillmStatusDecodesLegacyPayloadWithoutCLS() throws {
        let legacyJSON = """
        {
          "status": "ok",
          "state": "idle",
          "model": "Qwen4-35B.gguf",
          "engine": { "model": "Qwen4-35B.gguf", "ctx_size": 32768 }
        }
        """

        let status = try JSONDecoder().decode(MinillmStatus.self, from: Data(legacyJSON.utf8))
        #expect(status.model == "Qwen4-35B.gguf")
        #expect(status.engine?.ctxSize == 32768)
        #expect(status.cls == nil)
    }

    // MARK: - 2. ChatCompletionChunk timings.cls -> MessageMetrics

    @Test("SSEStreamAccumulator decodes timings.cls into MessageMetrics and formats CLS badges")
    func sseAccumulatorDecodesTimingsCLS() throws {
        var acc = SSEStreamAccumulator()
        var finalMetrics: MessageMetrics?

        let sseLines = [
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Summary ready.\"},\"finish_reason\":null}]}",
            """
            data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":16384,"completion_tokens":128,"prompt_tokens_details":{"cached_tokens":14000}},"timings":{"predicted_per_second":52.4,"prompt_per_second":920.0,"prompt_ms":110.0,"predicted_ms":2440.0,"cls":{"route":"cls_v2_warm","neocortex_mode":"deltanet","salience_mode":"hybrid","source_tokens":16384,"hippo_tokens":1024,"register_bytes":4320,"noise_shed_ratio":0.62,"deltanet_chunks_fed":18,"deltanet_chunks_skipped":46,"spill_outcome":"noise_shed","should_escalate":false,"escalated":false}}}
            """,
            "data: [DONE]"
        ]

        for line in sseLines {
            for ev in acc.processSSELine(line) {
                if case .finished(_, _, let m) = ev {
                    finalMetrics = m
                }
            }
        }

        let metrics = try #require(finalMetrics)
        let cls = try #require(metrics.cls)
        #expect(cls.route == "cls_v2_warm")
        #expect(cls.neocortexMode == "deltanet")
        #expect(cls.salienceMode == "hybrid")
        #expect(cls.sourceTokens == 16384)
        #expect(cls.hippoTokens == 1024)
        #expect(cls.registerBytes == 4320)
        #expect(abs((cls.noiseShedRatio ?? 0) - 0.62) < 0.0001)
        #expect(cls.deltanetChunksFed == 18)
        #expect(cls.deltanetChunksSkipped == 46)
        #expect(cls.spillOutcome == "noise_shed")
        #expect(cls.shouldEscalate == false)
        #expect(cls.escalated == false)
        #expect(cls.isCLSRoute == true)
        #expect(cls.compactBadgeText == "CLS warm")

        // Verify badge formatting for other routes
        #expect(CLSMetrics(route: "standard_kv").compactBadgeText == nil)
        #expect(CLSMetrics(route: "cls_v2_diff").compactBadgeText == "CLS diff")
        #expect(CLSMetrics(route: "cls_v2_cold", noiseShedRatio: 0.88).compactBadgeText == "CLS 88% shed")
        #expect(CLSMetrics(route: "escalated_standard_kv").compactBadgeText == "CLS escalated")
        #expect(CLSMetrics(route: "fail_closed_spill").compactBadgeText == "CLS spill")

        // Backwards compatibility: older persisted MessageMetrics JSON without `cls` still decodes cleanly
        let legacyMetricsJSON = Data(#"{"promptTokens":500,"completionTokens":60,"decodeTokensPerSecond":41.2}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(MessageMetrics.self, from: legacyMetricsJSON)
        #expect(decodedLegacy.promptTokens == 500)
        #expect(decodedLegacy.cls == nil)
    }

    // MARK: - 3. HTTP 422 cls_spill_capacity_exceeded Parsing

    @Test("HTTP 422 cls_spill_capacity_exceeded parses into dedicated error while generic 422 stays httpError")
    func http422SpillCapacityParsingVsGeneric422() throws {
        let spillBody = """
        {
          "error": {
            "type": "cls_spill_capacity_exceeded",
            "code": "cls_spill_capacity_exceeded",
            "message": "CLS-v2 fail-closed spill boundary triggered: 48120 source tokens exceed safe hippo budget.",
            "cls": {
              "route": "fail_closed_spill",
              "neocortex_mode": "deltanet",
              "salience_mode": "hybrid",
              "source_tokens": 48120,
              "hippo_tokens": 1536,
              "register_bytes": 8192,
              "noise_shed_ratio": 0.14,
              "deltanet_chunks_fed": 64,
              "deltanet_chunks_skipped": 4,
              "spill_outcome": "capacity_exceeded",
              "should_escalate": true,
              "escalated": false
            }
          }
        }
        """

        let parsed = LLMClient.parseHTTPError(statusCode: 422, body: spillBody)
        guard case .clsSpillCapacityExceeded(let message, let clsMetrics) = parsed else {
            Issue.record("Expected .clsSpillCapacityExceeded, got \(parsed)")
            return
        }
        #expect(message.contains("48120 source tokens"))
        #expect(clsMetrics?.route == "fail_closed_spill")
        #expect(clsMetrics?.sourceTokens == 48120)
        #expect(clsMetrics?.spillOutcome == "capacity_exceeded")
        #expect(LLMRouter.isFailoverEligibleError(parsed) == false)

        // Generic HTTP 422 (non-CLS validation error) remains .httpError
        let generic422Body = #"{"error":{"type":"invalid_request_error","code":"invalid_model","message":"Unknown model"}}"#
        let genericParsed = LLMClient.parseHTTPError(statusCode: 422, body: generic422Body)
        guard case .httpError(let statusCode, let body) = genericParsed else {
            Issue.record("Expected .httpError for generic 422, got \(genericParsed)")
            return
        }
        #expect(statusCode == 422)
        #expect(body == generic422Body)
    }

    // MARK: - 4. CLS-Aware ContextCompactor & Forced Compaction

    @Test("ContextCompactor.effectiveBudgetConfig relaxes limits only when minillm CLS-v2 is active")
    func effectiveBudgetConfigCLSAware() throws {
        let base = ContextBudgetConfig(
            autoCompactEnabled: true,
            defaultContextWindowTokens: 32768,
            compactTriggerRatio: 0.72,
            keepRecentMessages: 8,
            maxToolResultChars: 4000
        )

        // CLS mode = "auto" -> relaxed
        let autoJSON = Data(#"{"status":"ok","model":"Qwen4-35B.gguf","cls":{"mode":"auto","neocortex_mode":"deltanet"}}"#.utf8)
        let autoStatus = try JSONDecoder().decode(MinillmStatus.self, from: autoJSON)
        let autoEffective = ContextCompactor.effectiveBudgetConfig(for: .minillmOnline(autoStatus), base: base)
        #expect(autoEffective.maxToolResultChars == 16_000)
        #expect(abs(autoEffective.compactTriggerRatio - 0.90) < 0.0001)

        // CLS mode = "force" -> relaxed
        let forceJSON = Data(#"{"status":"ok","model":"Qwen4-35B.gguf","cls":{"mode":"force"}}"#.utf8)
        let forceStatus = try JSONDecoder().decode(MinillmStatus.self, from: forceJSON)
        let forceEffective = ContextCompactor.effectiveBudgetConfig(for: .minillmOnline(forceStatus), base: base)
        #expect(forceEffective.maxToolResultChars == 16_000)
        #expect(abs(forceEffective.compactTriggerRatio - 0.90) < 0.0001)

        // CLS mode = "off" -> unchanged
        let offJSON = Data(#"{"status":"ok","model":"Qwen4-35B.gguf","cls":{"mode":"off"}}"#.utf8)
        let offStatus = try JSONDecoder().decode(MinillmStatus.self, from: offJSON)
        #expect(ContextCompactor.effectiveBudgetConfig(for: .minillmOnline(offStatus), base: base) == base)

        // Legacy minillm without cls field -> unchanged
        let noCLSJSON = Data(#"{"status":"ok","model":"Qwen4-35B.gguf"}"#.utf8)
        let noCLSStatus = try JSONDecoder().decode(MinillmStatus.self, from: noCLSJSON)
        #expect(ContextCompactor.effectiveBudgetConfig(for: .minillmOnline(noCLSStatus), base: base) == base)

        // Cloud / generic / on-device / offline -> unchanged
        #expect(ContextCompactor.effectiveBudgetConfig(for: .genericOnline(modelCount: 5), base: base) == base)
        #expect(ContextCompactor.effectiveBudgetConfig(for: .onDeviceOnline(modelName: "Apple"), base: base) == base)
        #expect(ContextCompactor.effectiveBudgetConfig(for: .offline("down"), base: base) == base)
    }

    @Test("compactMessages with force: true compacts even below compactTriggerRatio and shrinks oversized tool results")
    func compactMessagesForceTrueCompactsBelowThreshold() async {
        let config = ContextBudgetConfig(
            autoCompactEnabled: false, // Even if auto-compact is disabled, force: true must still compact
            defaultContextWindowTokens: 65536,
            compactTriggerRatio: 0.95,
            keepRecentMessages: 8,
            maxToolResultChars: 16_000
        )

        let messages: [ChatMessage] = [
            ChatMessage(role: .user, content: "Check my January Starling bills."),
            ChatMessage(role: .assistant, content: "January bills totaled £1,420."),
            ChatMessage(role: .user, content: "Check my February Starling bills."),
            ChatMessage(role: .assistant, content: "February bills totaled £1,380."),
            ChatMessage(role: .user, content: "Fetch latest inbox threads."),
            ChatMessage(
                role: .tool,
                content: String(repeating: "email_body_content_line\n", count: 400),
                toolCallID: "tc_big",
                toolName: "gmail__get_gmail_thread"
            )
        ]

        // Without force: no-op because estimated tokens are far below 95% of 65k (and autoCompactEnabled is false)
        let normalResult = await ContextCompactor.compactMessages(
            systemPrompt: "System",
            messages: messages,
            contextWindowTokens: 65536,
            config: config,
            force: false
        )
        #expect(normalResult.didCompact == false)
        #expect(normalResult.compactedMessages == messages)

        // With force: true -> compacts older turns AND trims huge tool result down to <= 4000 chars
        let forcedResult = await ContextCompactor.compactMessages(
            systemPrompt: "System",
            messages: messages,
            contextWindowTokens: 65536,
            config: config,
            force: true
        )
        #expect(forcedResult.didCompact == true)
        #expect(forcedResult.compactedMessages.first?.role == .system)
        #expect(forcedResult.compactedMessages.first?.content.hasPrefix(ContextCompactor.summaryHeader) == true)
        #expect(forcedResult.estimatedTokensAfter < forcedResult.estimatedTokensBefore)
        if let keptTool = forcedResult.compactedMessages.first(where: { $0.role == .tool }) {
            #expect(keptTool.content.count <= 4000)
        }
    }

    // MARK: - 5. TurnContextBuilder Prefix Stability

    @Test("TurnContextBuilder keeps standing orders, memory, and todos as an identical prefix across consecutive minutes")
    func turnContextBuilderPrefixStabilityAcrossMinutes() throws {
        let londonTZ = TimeZone(identifier: "Europe/London")!
        let minuteOne = Date(timeIntervalSince1970: 1_776_000_000)
        let minuteTwo = minuteOne.addingTimeInterval(60)

        let todos = [
            AgentTodoItem(title: "Review Octopus Energy invoice", priority: .high, isCompleted: false),
            AgentTodoItem(title: "Archive March receipts", priority: .low, isCompleted: false)
        ]

        let turn1 = TurnContextBuilder.buildTurnAddendum(
            now: minuteOne,
            timeZone: londonTZ,
            globalStandingOrders: "Always format amounts in GBP.",
            globalMemory: "- Payday is the 25th.",
            botStandingOrders: "Prioritize RETRYING payments.",
            botMemory: "- Bills pot target is £1,800.",
            openTodos: todos
        )
        let turn2 = TurnContextBuilder.buildTurnAddendum(
            now: minuteTwo,
            timeZone: londonTZ,
            globalStandingOrders: "Always format amounts in GBP.",
            globalMemory: "- Payday is the 25th.",
            botStandingOrders: "Prioritize RETRYING payments.",
            botMemory: "- Bills pot target is £1,800.",
            openTodos: todos
        )

        // Dynamic date/time section MUST sit at the end, after standing orders, memory, and todos
        let ordersIdx = try #require(turn1.range(of: "## Standing Orders")?.lowerBound)
        let memoryIdx = try #require(turn1.range(of: "## Distilled Memory")?.lowerBound)
        let todosIdx = try #require(turn1.range(of: "## Open Action Items")?.lowerBound)
        let timeIdx1 = try #require(turn1.range(of: "## Current Date & Time")?.lowerBound)
        let timeIdx2 = try #require(turn2.range(of: "## Current Date & Time")?.lowerBound)

        #expect(ordersIdx < memoryIdx)
        #expect(memoryIdx < todosIdx)
        #expect(todosIdx < timeIdx1)

        // Entire prefix before "## Current Date & Time" is 100% byte-identical across consecutive minutes
        let prefix1 = String(turn1[..<timeIdx1])
        let prefix2 = String(turn2[..<timeIdx2])
        #expect(prefix1 == prefix2)
        #expect(!prefix1.isEmpty)

        // Exact current minute timestamp is still present and updated at the end
        #expect(turn1 != turn2)
        #expect(String(turn1[timeIdx1...]).contains("Europe/London"))
        #expect(String(turn2[timeIdx2...]).contains("Europe/London"))
    }

    // MARK: - 6. X-Session-Id & cls_mode Request Construction

    @Test("LLMClient attaches X-Session-Id and optional cls_mode for minillm and omits both for cloud endpoints")
    func requestConstructionSessionIDAndCLSModeGating() throws {
        let client = LLMClient()
        let messages = [ChatMessage(role: .user, content: "Hello")]
        let generation = GenerationParameters()

        // 1) minillm profile with sessionID and nil clsMode -> sends X-Session-Id, omits cls_mode
        let minillm = EndpointProfile.defaultMinillm()
        let defaultReq = try client.buildChatCompletionURLRequest(
            profile: minillm,
            model: "Qwen4-35B.gguf",
            systemPrompt: "Be helpful.",
            messages: messages,
            tools: [],
            generation: generation,
            sessionID: "conv-1234",
            clsMode: nil
        )
        #expect(defaultReq.value(forHTTPHeaderField: "X-Session-Id") == "conv-1234")
        let defaultBody = try #require(defaultReq.httpBody)
        let defaultJSON = try #require(
            try JSONSerialization.jsonObject(with: defaultBody) as? [String: Any]
        )
        #expect(defaultJSON["cls_mode"] == nil)

        // 2) minillm profile with explicit clsMode: "off" -> sends both X-Session-Id and cls_mode="off"
        let offReq = try client.buildChatCompletionURLRequest(
            profile: minillm,
            model: "Qwen4-35B.gguf",
            systemPrompt: "Summarize.",
            messages: messages,
            tools: [],
            generation: generation,
            sessionID: "subagent-abc",
            clsMode: "off"
        )
        #expect(offReq.value(forHTTPHeaderField: "X-Session-Id") == "subagent-abc")
        let offBody = try #require(offReq.httpBody)
        let offJSON = try #require(
            try JSONSerialization.jsonObject(with: offBody) as? [String: Any]
        )
        #expect(offJSON["cls_mode"] as? String == "off")

        // 3) Cloud OpenAI, Google Gemini, OpenRouter profiles -> NEVER send X-Session-Id or cls_mode
        let cloudProfiles = [
            EndpointProfile.presetOpenAI(),
            EndpointProfile.presetGoogleGemini(),
            EndpointProfile.presetOpenRouter()
        ]
        for cloud in cloudProfiles {
            #expect(cloud.supportsMinillmExtensions == false)
            let cloudReq = try client.buildChatCompletionURLRequest(
                profile: cloud,
                model: cloud.selectedModel,
                systemPrompt: "Be helpful.",
                messages: messages,
                tools: [],
                generation: generation,
                sessionID: "conv-1234",
                clsMode: "off"
            )
            #expect(cloudReq.value(forHTTPHeaderField: "X-Session-Id") == nil)
            let cloudBody = try #require(cloudReq.httpBody)
            let cloudJSON = try #require(
                try JSONSerialization.jsonObject(with: cloudBody) as? [String: Any]
            )
            #expect(cloudJSON["cls_mode"] == nil)
        }
    }
}
