import Foundation
import EmeraldAgent
import EmeraldLLM
import EmeraldMCP
import EmeraldSync

// MARK: - AppState Agent Brain (Memory, Todos, Compaction, Research Subagent & Mac mini Relay)

extension AppState {

    // MARK: - Pattern #3: Plain-Markdown Memory & Standing Orders

    public static func memoryDocumentID(botID: UUID?, kind: MemoryDocumentKind) -> String {
        if let botID {
            return "bot:\(botID.uuidString):\(kind.rawValue)"
        }
        return "global:\(kind.rawValue)"
    }

    public func memoryDocument(botID: UUID?, kind: MemoryDocumentKind) -> MemoryDocument {
        let docID = Self.memoryDocumentID(botID: botID, kind: kind)
        if let existing = memoryDocuments.first(where: { $0.id == docID }) {
            return existing
        }
        let scopeName: String
        if let botID, let bot = settings.bots.first(where: { $0.id == botID }) {
            scopeName = bot.name
        } else {
            scopeName = "Global"
        }
        let kindLabel = kind == .standingOrders ? "Standing Orders" : "Memory"
        return MemoryDocument(
            id: docID,
            botID: botID,
            kind: kind,
            title: "\(scopeName) \(kindLabel)",
            markdown: "",
            updatedAt: Date()
        )
    }

    public func upsertMemoryDocument(_ doc: MemoryDocument) {
        var updated = doc
        updated.updatedAt = Date()
        if let idx = memoryDocuments.firstIndex(where: { $0.id == updated.id }) {
            memoryDocuments[idx] = updated
        } else {
            memoryDocuments.append(updated)
            memoryDocuments.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        try? memoryStore.saveDocument(updated)
        if !isApplyingRemoteSync {
            store.removeTombstone(id: updated.id, kind: .memoryDoc)
            scheduleDebouncedSync()
        }
    }

    public func deleteMemoryDocument(id: String) {
        memoryDocuments.removeAll { $0.id == id }
        memoryStore.deleteDocument(id: id)
        if !isApplyingRemoteSync {
            store.recordTombstone(id: id, kind: .memoryDoc)
            scheduleDebouncedSync()
        }
    }

    /// Runs the nightly "Dreaming" memory consolidation job on `minillm` (or active profile)
    /// for either a specific bot or global scope, distilling recent conversations into plain Markdown.
    public func runMemoryConsolidationNow(for botID: UUID?) async -> Result<String, Error> {
        let targetBot = botID.flatMap { id in settings.bots.first(where: { $0.id == id }) }
        let scopeLabel = targetBot?.name ?? "Global"

        let relevantConvs: [Conversation]
        if let bot = targetBot {
            relevantConvs = Array(conversationsForBot(bot).prefix(6))
        } else {
            relevantConvs = Array(conversations.prefix(8))
        }

        let recentTranscripts = relevantConvs.compactMap { conv -> String? in
            let snippet = conv.messages.suffix(8).compactMap { msg -> String? in
                guard msg.role == .user || msg.role == .assistant else { return nil }
                let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return "\(msg.role.rawValue.uppercased()): \(String(trimmed.prefix(500)))"
            }.joined(separator: "\n")
            guard !snippet.isEmpty else { return nil }
            return "## \(conv.title)\n\(snippet)"
        }.joined(separator: "\n\n")

        guard !recentTranscripts.isEmpty else {
            return .success("No recent conversations found to consolidate for \(scopeLabel).")
        }

        let existingMemDoc = memoryDocument(botID: botID, kind: .memory)
        let existingOrdersDoc = memoryDocument(botID: botID, kind: .standingOrders)
        let prompt = MemoryConsolidator.buildDreamingPrompt(
            botName: scopeLabel,
            existingMemory: existingMemDoc.markdown,
            existingStandingOrders: existingOrdersDoc.markdown,
            recentTranscripts: recentTranscripts
        )

        // Prefer local minillm profile for zero-cost nightly consolidation, falling back to activeProfile
        let profile = settings.endpointProfiles.first(where: { $0.id == EndpointProfile.defaultMinillmID })
            ?? settings.activeProfile
        let model = effectiveModel(for: nil, profile: profile)

        do {
            let proposed: String
            if profile.isOnDevice {
                var acc = ""
                let stream = OnDeviceFoundationModelClient.streamChat(
                    systemPrompt: "You consolidate personal assistant memory into concise, factual plain Markdown bullet points.",
                    messages: [ChatMessage(role: .user, content: prompt)],
                    tools: [],
                    generation: GenerationParameters(temperature: 0.2, topP: 0.9, maxTokens: 1024, maxToolIterations: 1)
                ) { _, _ in "" }
                for try await ev in stream {
                    if case .contentDelta(let d) = ev { acc += d }
                }
                proposed = acc
            } else {
                let apiKey = resolvedAPIKey(for: profile)
                var acc = ""
                let stream = router.streamHTTPCompletion(
                    profile: profile,
                    apiKey: apiKey,
                    model: model,
                    systemPrompt: "You consolidate personal assistant memory into concise, factual plain Markdown bullet points.",
                    messages: [ChatMessage(role: .user, content: prompt)],
                    tools: [],
                    generation: GenerationParameters(temperature: 0.2, topP: 0.9, maxTokens: 1024, maxToolIterations: 1),
                    requestTimeoutSeconds: 60,
                    clsMode: "off"
                )
                for try await ev in stream {
                    if case .contentDelta(let d) = ev { acc += d }
                }
                proposed = acc
            }

            let merged = MemoryConsolidator.mergeConsolidatedMarkdown(
                existing: existingMemDoc.markdown,
                proposed: proposed
            )
            var updatedDoc = existingMemDoc
            updatedDoc.markdown = merged
            upsertMemoryDocument(updatedDoc)
            return .success("Consolidated \(scopeLabel) memory (\(merged.count) chars) using \(model).")
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Pattern #4: Action Todos

    public func upsertTodo(_ todo: AgentTodoItem) {
        var updated = todo
        updated.updatedAt = Date()
        if let idx = agentTodos.firstIndex(where: { $0.id == updated.id }) {
            agentTodos[idx] = updated
        } else {
            agentTodos.insert(updated, at: 0)
        }
        sortTodos()
        try? todoStore.saveTodos(agentTodos)
        if !isApplyingRemoteSync {
            store.removeTombstone(id: updated.id.uuidString, kind: .todoItem)
            scheduleDebouncedSync()
        }
    }

    public func toggleTodoCompleted(id: UUID) {
        guard let idx = agentTodos.firstIndex(where: { $0.id == id }) else { return }
        agentTodos[idx].isCompleted.toggle()
        agentTodos[idx].updatedAt = Date()
        sortTodos()
        try? todoStore.saveTodos(agentTodos)
        if !isApplyingRemoteSync {
            store.removeTombstone(id: id.uuidString, kind: .todoItem)
            scheduleDebouncedSync()
        }
    }

    public func deleteTodo(id: UUID) {
        agentTodos.removeAll { $0.id == id }
        try? todoStore.saveTodos(agentTodos)
        if !isApplyingRemoteSync {
            store.recordTombstone(id: id.uuidString, kind: .todoItem)
            scheduleDebouncedSync()
        }
    }

    internal func extractAndMergeTodosIfAny(from markdown: String, botID: UUID?, conversationID: UUID?) {
        guard markdown.contains("- [ ]") || markdown.contains("* [ ]") else { return }
        let extracted = TurnContextBuilder.extractActionItems(
            from: markdown,
            botID: botID,
            sourceConversationID: conversationID
        )
        guard !extracted.isEmpty else { return }

        let existingNormalizedTitles = Set(
            agentTodos.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        var addedAny = false
        for item in extracted {
            let key = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, !existingNormalizedTitles.contains(key) else { continue }
            agentTodos.insert(item, at: 0)
            store.removeTombstone(id: item.id.uuidString, kind: .todoItem)
            addedAny = true
        }
        if addedAny {
            sortTodos()
            try? todoStore.saveTodos(agentTodos)
            if !isApplyingRemoteSync {
                scheduleDebouncedSync()
            }
        }
    }

    private func sortTodos() {
        agentTodos.sort { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    // MARK: - Pattern #2: Context-Window Compaction

    internal func effectiveContextBudgetConfig(for profile: EndpointProfile) -> ContextBudgetConfig {
        guard profile.supportsMinillmExtensions else {
            return settings.contextBudget
        }
        return ContextCompactor.effectiveBudgetConfig(
            for: telemetryState,
            base: settings.contextBudget
        )
    }

    public func compactSelectedConversationNow() async {
        guard let idx = selectedConversationIndex else { return }
        let conv = conversations[idx]
        let systemPrompt = effectiveSystemPrompt(for: conv)
        let profile = effectiveProfile(for: conv)
        let apiKey = resolvedAPIKey(for: profile)
        let model = effectiveModel(for: conv, profile: profile)
        let ctxWindow = ContextCompactor.effectiveContextWindow(
            telemetry: telemetryState,
            fallback: settings.contextBudget.defaultContextWindowTokens
        )

        let summarizer = makeCompactionSummarizer(profile: profile, apiKey: apiKey, model: model)
        let result = await ContextCompactor.compactMessages(
            systemPrompt: systemPrompt,
            messages: conv.messages,
            contextWindowTokens: ctxWindow,
            config: settings.contextBudget,
            force: true,
            summarizer: summarizer
        )
        guard result.didCompact else {
            setLastCompactionSummary("Conversation is already concise (\(result.estimatedTokensBefore) est. tokens).")
            return
        }
        guard let currentIdx = conversations.firstIndex(where: { $0.id == conv.id }) else { return }
        conversations[currentIdx].messages = result.compactedMessages
        conversations[currentIdx].updatedAt = Date()
        persistConversationByID(conv.id)
        setLastCompactionSummary(
            "Compacted \(result.compactedTurnCount) turns (\(result.estimatedTokensBefore) → \(result.estimatedTokensAfter) est. tokens)."
        )
    }

    internal func prepareMessagesForRequest(
        systemPrompt: String,
        messages: [ChatMessage],
        profile: EndpointProfile,
        apiKey: String,
        model: String
    ) async -> [ChatMessage] {
        let effectiveBudget = effectiveContextBudgetConfig(for: profile)
        guard effectiveBudget.autoCompactEnabled else { return messages }
        let ctxWindow = ContextCompactor.effectiveContextWindow(
            telemetry: telemetryState,
            fallback: effectiveBudget.defaultContextWindowTokens
        )
        guard ContextCompactor.needsCompaction(
            systemPrompt: systemPrompt,
            messages: messages,
            contextWindowTokens: ctxWindow,
            config: effectiveBudget
        ) else {
            return messages
        }

        let summarizer = makeCompactionSummarizer(profile: profile, apiKey: apiKey, model: model)
        let result = await ContextCompactor.compactMessages(
            systemPrompt: systemPrompt,
            messages: messages,
            contextWindowTokens: ctxWindow,
            config: effectiveBudget,
            summarizer: summarizer
        )
        if result.didCompact {
            setLastCompactionSummary(
                "Auto-compacted \(result.compactedTurnCount) turns (\(result.estimatedTokensBefore) → \(result.estimatedTokensAfter) est. tokens)."
            )
            return result.compactedMessages
        }
        return messages
    }

    /// Force-compacts a conversation after `minillm` triggers an HTTP 422 `cls_spill_capacity_exceeded`
    /// fail-closed boundary, persisting the compacted history while keeping the trailing assistant shell intact.
    internal func forceCompactForCLSSpill(
        conversationID: UUID,
        trailingAssistantMsgID: UUID,
        systemPrompt: String,
        messages: [ChatMessage],
        profile: EndpointProfile,
        apiKey: String,
        model: String
    ) async -> [ChatMessage]? {
        let ctxWindow = ContextCompactor.effectiveContextWindow(
            telemetry: telemetryState,
            fallback: settings.contextBudget.defaultContextWindowTokens
        )
        let summarizer = makeCompactionSummarizer(profile: profile, apiKey: apiKey, model: model)
        let result = await ContextCompactor.compactMessages(
            systemPrompt: systemPrompt,
            messages: messages,
            contextWindowTokens: ctxWindow,
            config: settings.contextBudget,
            force: true,
            summarizer: summarizer
        )
        guard result.didCompact else { return nil }

        if let cIdx = conversations.firstIndex(where: { $0.id == conversationID }) {
            let placeholder = conversations[cIdx].messages.first(where: { $0.id == trailingAssistantMsgID })
            conversations[cIdx].messages = placeholder.map { result.compactedMessages + [$0] } ?? result.compactedMessages
            conversations[cIdx].updatedAt = Date()
            persistConversationByID(conversationID)
        }
        setLastCompactionSummary(
            "CLS-v2 spill recovery: compacted \(result.compactedTurnCount) turns (\(result.estimatedTokensBefore) → \(result.estimatedTokensAfter) est. tokens)."
        )
        return result.compactedMessages
    }

    private func makeCompactionSummarizer(
        profile: EndpointProfile,
        apiKey: String,
        model: String
    ) -> (@Sendable (String) async throws -> String)? {
        guard !profile.isOnDevice else { return nil }
        let routerRef = self.router
        return { transcript in
            var summary = ""
            let stream = routerRef.streamHTTPCompletion(
                profile: profile,
                apiKey: apiKey,
                model: model,
                systemPrompt: "Summarize the older conversation turns concisely, preserving exact numbers, dates, decisions, tool findings, and open tasks.",
                messages: [ChatMessage(role: .user, content: transcript)],
                tools: [],
                generation: GenerationParameters(temperature: 0.2, topP: 0.9, maxTokens: 512, maxToolIterations: 1),
                requestTimeoutSeconds: 20,
                clsMode: "off"
            )
            for try await ev in stream {
                if case .contentDelta(let d) = ev {
                    summary += d
                }
            }
            return summary.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: - Pattern #5: Scoped Read-Only Research Subagent

    internal func executeResearchSubagentToolCall(
        record: ToolCallRecord,
        conversation: Conversation?
    ) async throws -> String {
        let data = record.argumentsJSON.data(using: .utf8) ?? Data("{}".utf8)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let goal = (json["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let focus = (json["focus"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxSteps = (json["max_steps"] as? Int) ?? 4

        guard !goal.isEmpty else {
            return "Error: research_subagent requires a non-empty 'goal' argument."
        }

        let profile = effectiveProfile(for: conversation)
        let apiKey = resolvedAPIKey(for: profile)
        let model = effectiveModel(for: conversation, profile: profile)
        let availableTools = effectiveTools(for: conversation).filter {
            $0.serverName != ResearchSubagent.virtualServerName
        }

        let report = try await ResearchSubagent.run(
            goal: goal,
            focus: focus,
            router: router,
            profile: profile,
            apiKey: apiKey,
            model: model,
            availableTools: availableTools,
            maxIterations: min(max(1, maxSteps), 6)
        ) { [weak self] tool, argsJSON in
            guard let self else { return "Error: App closed." }
            return try await MainActor.run {
                let synthRecord = ToolCallRecord(
                    id: "sub_\(UUID().uuidString.prefix(8))",
                    qualifiedName: tool.qualifiedName,
                    serverName: tool.serverName,
                    toolName: tool.name,
                    argumentsJSON: argsJSON
                )
                return self.scopedToolArgumentsJSON(for: synthRecord, conversation: conversation)
            }.asyncFlatMap { scopedArgs in
                let result = try await self.mcpManager.callTool(
                    serverName: tool.serverName,
                    toolName: tool.name,
                    argumentsJSON: scopedArgs
                )
                return result.text
            }
        }

        return """
        [Research Subagent Report · \(report.toolCallsExecuted) read-only tool call(s) · \(report.iterationsUsed) step(s) · \(report.modelUsed)]
        \(report.summary)
        """
    }

    // MARK: - Pattern #1: Mac mini Host Relay Runner & iPhone Remote Client

    public func refreshRelayJobs() async {
        let baseURL = settings.syncConfig.normalizedWorkerBaseURL
        guard !baseURL.isEmpty,
              let token = syncSecrets.readBearerToken(), !token.isEmpty else {
            return
        }
        do {
            let response = try await syncClient.listJobs(
                baseURL: baseURL,
                bearerToken: token,
                status: nil,
                limit: 25
            )
            recentRelayJobs = response.jobs
        } catch {
            transientBannerError = "Failed to refresh relay jobs: \(error.localizedDescription)"
        }
    }

    public func cancelRelayJob(id: UUID) async {
        let baseURL = settings.syncConfig.normalizedWorkerBaseURL
        guard !baseURL.isEmpty,
              let token = syncSecrets.readBearerToken(), !token.isEmpty else {
            return
        }
        do {
            let resp = try await syncClient.cancelJob(
                baseURL: baseURL,
                bearerToken: token,
                jobId: id,
                deviceId: settings.syncConfig.deviceID.uuidString
            )
            if let idx = recentRelayJobs.firstIndex(where: { $0.id == id }) {
                recentRelayJobs[idx] = resp.job
            } else {
                recentRelayJobs.insert(resp.job, at: 0)
            }
            if activeRelayJobStatusText != nil {
                setActiveRelayJobStatusText(nil)
            }
        } catch {
            transientBannerError = "Failed to cancel relay job: \(error.localizedDescription)"
        }
    }

    public func sendPromptViaMacMiniRelay(conversationID: UUID, prompt: String) async {
        let baseURL = settings.syncConfig.normalizedWorkerBaseURL
        guard !baseURL.isEmpty else {
            transientBannerError = SyncError.invalidWorkerURL(settings.syncConfig.workerBaseURL).localizedDescription
            return
        }
        guard let token = syncSecrets.readBearerToken(), !token.isEmpty else {
            transientBannerError = SyncError.missingBearerToken.localizedDescription
            return
        }

        let passphrase = syncSecrets.readEncryptionPassphrase()
        if settings.syncConfig.encryptPayloads && (passphrase == nil || passphrase?.isEmpty == true) {
            transientBannerError = SyncError.missingPassphrase.localizedDescription
            return
        }

        let botID = conversations.first(where: { $0.id == conversationID })?.botID ?? settings.selectedBotID
        setIsGenerating(true)
        setActiveRelayJobStatusText("Syncing chat to Cloudflare before sending to Mac mini...")
        defer {
            setIsGenerating(false)
            setActiveRelayJobStatusText(nil)
        }

        // Push latest conversation turns so Mac mini has full context before executing
        await syncNow()

        do {
            let outboundPrompt: String
            let encryptedFlag: Bool
            if settings.syncConfig.encryptPayloads, let secret = passphrase {
                outboundPrompt = try SyncCrypto.encrypt(prompt, passphrase: secret)
                encryptedFlag = true
            } else {
                outboundPrompt = prompt
                encryptedFlag = false
            }

            let enqueued = try await syncClient.enqueueJob(
                baseURL: baseURL,
                bearerToken: token,
                conversationId: conversationID,
                botId: botID,
                sourceDeviceId: settings.syncConfig.deviceID.uuidString,
                prompt: outboundPrompt,
                encrypted: encryptedFlag
            )
            var currentJob = enqueued.job
            recentRelayJobs.removeAll { $0.id == currentJob.id }
            recentRelayJobs.insert(currentJob, at: 0)
            setActiveRelayJobStatusText("Queued for Mac mini...")

            let pollInterval = max(1.0, min(settings.syncConfig.relayPollIntervalSeconds, 5.0))
            let deadline = Date().addingTimeInterval(600) // 10 min max wait

            while !Task.isCancelled && !currentJob.status.isTerminal && Date() < deadline {
                try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                let fetched = try await syncClient.fetchJob(
                    baseURL: baseURL,
                    bearerToken: token,
                    jobId: currentJob.id
                )
                currentJob = fetched.job
                if let idx = recentRelayJobs.firstIndex(where: { $0.id == currentJob.id }) {
                    recentRelayJobs[idx] = currentJob
                }
                if !currentJob.progressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    setActiveRelayJobStatusText(currentJob.progressText)
                } else {
                    setActiveRelayJobStatusText("Mac mini status: \(currentJob.status.displayName)...")
                }
            }

            if Task.isCancelled {
                _ = try? await syncClient.cancelJob(
                    baseURL: baseURL,
                    bearerToken: token,
                    jobId: currentJob.id,
                    deviceId: settings.syncConfig.deviceID.uuidString
                )
                return
            }

            // Pull the updated conversation synced back by Mac mini
            await syncNow()

            // Fallback: if Mac mini returned responseText directly on the job and conversation doesn't already have it
            let latestConv = conversations.first(where: { $0.id == conversationID })
            let alreadyHasAssistantReply = latestConv?.messages.last?.role == .assistant
                && !(latestConv?.messages.last?.content.isEmpty ?? true)

            if currentJob.status == .completed, !alreadyHasAssistantReply, let rawResp = currentJob.responseText {
                let decodedResp: String
                if currentJob.encrypted, let secret = passphrase {
                    decodedResp = (try? SyncCrypto.decrypt(rawResp, passphrase: secret)) ?? rawResp
                } else {
                    decodedResp = rawResp
                }
                let assistantMsg = ChatMessage(
                    role: .assistant,
                    content: decodedResp,
                    modelUsed: currentJob.modelUsed ?? "Mac mini Relay"
                )
                appendMessageToConversation(assistantMsg, conversationID: conversationID)
                persistConversationByID(conversationID)
            } else if currentJob.status == .failed {
                let errText = currentJob.errorMessage ?? "Mac mini host failed to complete the job."
                let errMsg = ChatMessage(
                    role: .assistant,
                    content: "",
                    modelUsed: currentJob.modelUsed ?? "Mac mini Relay",
                    errorMessage: errText
                )
                appendMessageToConversation(errMsg, conversationID: conversationID)
                persistConversationByID(conversationID)
                transientBannerError = errText
            } else if currentJob.status == .cancelled {
                transientBannerError = "Mac mini relay job was cancelled."
            }

            await refreshRelayJobs()
        } catch is CancellationError {
            return
        } catch {
            transientBannerError = "Relay failed: \(error.localizedDescription)"
        }
    }

    public func startRelayHostLoopIfNeeded() {
        relayHostTask?.cancel()
        relayHostTask = Task { [weak self] in
            // Let MCP servers (Starling, Gmail) & minillm telemetry connect first
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if self.settings.syncConfig.hostRelayMode == .macMiniHost,
                   !self.settings.syncConfig.normalizedWorkerBaseURL.isEmpty,
                   self.hasSyncToken {
                    await self.pollAndExecuteHostRelayJobsOnce()
                }
                let interval = max(1.0, self.settings.syncConfig.relayPollIntervalSeconds)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    public func pollAndExecuteHostRelayJobsOnce() async {
        let baseURL = settings.syncConfig.normalizedWorkerBaseURL
        guard !baseURL.isEmpty,
              let token = syncSecrets.readBearerToken(), !token.isEmpty else {
            return
        }
        let hostDeviceId = settings.syncConfig.deviceID.uuidString
        do {
            let claimed = try await syncClient.claimJobs(
                baseURL: baseURL,
                bearerToken: token,
                hostDeviceId: hostDeviceId,
                maxJobs: 2,
                leaseSeconds: 120
            )
            for job in claimed.jobs {
                guard !activeHostRelayJobIDs.contains(job.id) else { continue }
                activeHostRelayJobIDs.insert(job.id)
                recentRelayJobs.removeAll { $0.id == job.id }
                recentRelayJobs.insert(job, at: 0)
                Task { [weak self] in
                    await self?.executeClaimedRelayJob(job, baseURL: baseURL, bearerToken: token)
                }
            }
        } catch {
            // Transient network failures shouldn't kill the Mac mini host daemon loop
        }
    }

    private func executeClaimedRelayJob(_ job: RelayJob, baseURL: String, bearerToken: String) async {
        defer { activeHostRelayJobIDs.remove(job.id) }
        let hostDeviceId = settings.syncConfig.deviceID.uuidString
        let passphrase = syncSecrets.readEncryptionPassphrase()

        // 1. Pull latest synced conversation from iPhone
        await syncNow()

        // 2. Decrypt prompt if needed
        let promptText: String
        if job.encrypted {
            guard let secret = passphrase, !secret.isEmpty,
                  let decrypted = try? SyncCrypto.decrypt(job.prompt, passphrase: secret) else {
                _ = try? await syncClient.completeJob(
                    baseURL: baseURL,
                    bearerToken: bearerToken,
                    jobId: job.id,
                    hostDeviceId: hostDeviceId,
                    status: .failed,
                    errorMessage: "Mac mini could not decrypt relay prompt — verify shared E2E passphrase."
                )
                return
            }
            promptText = decrypted
        } else {
            promptText = job.prompt
        }

        // 3. Ensure target conversation exists locally
        let targetBot = settings.bots.first(where: { $0.id == job.botId }) ?? settings.activeBot
        if !conversations.contains(where: { $0.id == job.conversationId }) {
            let newConv = Conversation(
                id: job.conversationId,
                botID: targetBot.id,
                title: String(promptText.replacingOccurrences(of: "\n", with: " ").prefix(48)),
                systemPrompt: targetBot.kind == .general ? settings.defaultSystemPrompt : targetBot.systemPrompt,
                systemPromptPresetID: targetBot.kind == .general ? settings.defaultSystemPromptPresetID : nil
            )
            conversations.insert(newConv, at: 0)
            try? store.saveConversation(newConv)
        }

        if let conv = conversations.first(where: { $0.id == job.conversationId }) {
            let lastUserContent = conv.messages.last(where: { $0.role == .user })?.effectiveUserContentForModel
            if conv.messages.last?.role != .user || lastUserContent != promptText {
                appendMessageToConversation(ChatMessage(role: .user, content: promptText), conversationID: job.conversationId)
                persistConversationByID(job.conversationId)
            }
        }

        _ = try? await syncClient.updateJobProgress(
            baseURL: baseURL,
            bearerToken: bearerToken,
            jobId: job.id,
            hostDeviceId: hostDeviceId,
            progressText: "Running on Mac mini (\(targetBot.name))...",
            toolCallCount: 0,
            leaseSeconds: 120
        )

        guard let conv = conversations.first(where: { $0.id == job.conversationId }) else { return }
        let primaryProfile = effectiveProfile(for: conv)
        let fallback = fallbackProfile(for: conv)
        let generation = effectiveGeneration(for: conv)
        let slaTimeout: Double? = fallback != nil ? max(3.0, targetBot.failoverTimeoutSeconds ?? 12.0) : nil

        let outcome = await runHeadlessRemoteRelaySession(
            job: job,
            baseURL: baseURL,
            bearerToken: bearerToken,
            conversationID: job.conversationId,
            profile: primaryProfile,
            model: effectiveModel(for: conv, profile: primaryProfile),
            generation: generation,
            requestTimeoutSeconds: slaTimeout,
            isFailoverAttempt: false,
            suppressErrorIfFailoverEligible: fallback != nil
        )

        var finalOutcome = outcome
        if case .failoverEligible(_, let failedMsgID) = outcome,
           let fbProfile = fallback {
            removeMessageByID(failedMsgID, in: job.conversationId)
            let fbModel = effectiveModel(for: conversations.first(where: { $0.id == job.conversationId }), profile: fbProfile)
            finalOutcome = await runHeadlessRemoteRelaySession(
                job: job,
                baseURL: baseURL,
                bearerToken: bearerToken,
                conversationID: job.conversationId,
                profile: fbProfile,
                model: fbModel,
                generation: generation,
                requestTimeoutSeconds: nil,
                isFailoverAttempt: true,
                suppressErrorIfFailoverEligible: false
            )
        }

        // Push updated conversation to Cloudflare D1 before marking job completed
        await syncNow()

        let shouldEncryptReply = job.encrypted || (settings.syncConfig.encryptPayloads && passphrase != nil)
        switch finalOutcome {
        case .succeeded(let text, let modelUsed, let toolCalls):
            extractAndMergeTodosIfAny(from: text, botID: targetBot.id, conversationID: job.conversationId)
            var outboundText = text
            var encryptedReply = false
            if shouldEncryptReply, let secret = passphrase, let cipher = try? SyncCrypto.encrypt(text, passphrase: secret) {
                outboundText = cipher
                encryptedReply = true
            }
            _ = try? await syncClient.completeJob(
                baseURL: baseURL,
                bearerToken: bearerToken,
                jobId: job.id,
                hostDeviceId: hostDeviceId,
                status: .completed,
                responseText: outboundText,
                errorMessage: nil,
                modelUsed: modelUsed,
                toolCallCount: toolCalls,
                encrypted: encryptedReply
            )
        case .failed(let errMsg, _, _),
             .failoverEligible(let errMsg, _):
            _ = try? await syncClient.completeJob(
                baseURL: baseURL,
                bearerToken: bearerToken,
                jobId: job.id,
                hostDeviceId: hostDeviceId,
                status: .failed,
                responseText: nil,
                errorMessage: errMsg,
                modelUsed: {
                    if case .failed(_, let m, _) = finalOutcome { return m }
                    return nil
                }(),
                toolCallCount: {
                    if case .failed(_, _, let c) = finalOutcome { return c }
                    return 0
                }(),
                encrypted: false
            )
        }

        await refreshRelayJobs()
    }

    private enum RemoteRelayOutcome {
        case succeeded(text: String, modelUsed: String, toolCalls: Int)
        case failed(error: String, modelUsed: String, toolCalls: Int)
        case failoverEligible(reason: String, messageID: UUID)
    }

    private func runHeadlessRemoteRelaySession(
        job: RelayJob,
        baseURL: String,
        bearerToken: String,
        conversationID: UUID,
        profile: EndpointProfile,
        model: String,
        generation: GenerationParameters,
        requestTimeoutSeconds: Double?,
        isFailoverAttempt: Bool,
        suppressErrorIfFailoverEligible: Bool
    ) async -> RemoteRelayOutcome {
        let hostDeviceId = settings.syncConfig.deviceID.uuidString
        let maxIterations = max(1, generation.maxToolIterations)
        let displayModel = isFailoverAttempt ? "\(model) (Mac mini Failover)" : "\(model) (Mac mini)"
        var totalToolCalls = 0
        var lastAssistantText = ""

        for iteration in 0..<maxIterations {
            guard let conv = conversations.first(where: { $0.id == conversationID }) else {
                return .failed(error: "Conversation missing on Mac mini.", modelUsed: displayModel, toolCalls: totalToolCalls)
            }

            let tools = effectiveTools(for: conv)
            let systemPrompt = effectiveSystemPrompt(for: conv)
            let apiKey = resolvedAPIKey(for: profile)
            var preparedMessages = await prepareMessagesForRequest(
                systemPrompt: systemPrompt,
                messages: conv.messages,
                profile: profile,
                apiKey: apiKey,
                model: model
            )

            let assistantMsg = ChatMessage(role: .assistant, content: "", reasoning: "", modelUsed: displayModel)
            let assistantMsgID = assistantMsg.id
            appendMessageToConversation(assistantMsg, conversationID: conversationID)

            var completedToolCalls: [StreamedToolCall] = []
            var receivedOutput = false
            var streamError: Error?

            if profile.isOnDevice {
                let stream = OnDeviceFoundationModelClient.streamChat(
                    systemPrompt: systemPrompt,
                    messages: preparedMessages,
                    tools: [],
                    generation: generation
                ) { _, _ in "" }
                do {
                    for try await event in stream {
                        switch event {
                        case .contentDelta(let d):
                            receivedOutput = true
                            mutateMessageByID(assistantMsgID, in: conversationID) { $0.content += d }
                        case .finished(let durationMs):
                            mutateMessageByID(assistantMsgID, in: conversationID) { $0.metrics = MessageMetrics(durationMs: durationMs) }
                        }
                    }
                } catch {
                    streamError = error
                }
            } else {
                var hasRetriedCLSSpill = false
                while true {
                    completedToolCalls = []
                    receivedOutput = false
                    streamError = nil

                    let stream = router.streamHTTPCompletion(
                        profile: profile,
                        apiKey: apiKey,
                        model: model,
                        systemPrompt: systemPrompt,
                        messages: preparedMessages,
                        tools: tools,
                        generation: generation,
                        requestTimeoutSeconds: iteration == 0 ? requestTimeoutSeconds : nil,
                        sessionID: conversationID.uuidString
                    )
                    do {
                        for try await event in stream {
                            switch event {
                            case .contentDelta(let d):
                                receivedOutput = true
                                mutateMessageByID(assistantMsgID, in: conversationID) { $0.content += d }
                            case .reasoningDelta(let d):
                                receivedOutput = true
                                mutateMessageByID(assistantMsgID, in: conversationID) { $0.reasoning += d }
                            case .toolCallsUpdated(let calls):
                                receivedOutput = true
                                let recs = makeToolCallRecordsPublic(from: calls)
                                mutateMessageByID(assistantMsgID, in: conversationID) { $0.toolCalls = recs }
                            case .metricsUpdated(let m):
                                mutateMessageByID(assistantMsgID, in: conversationID) { $0.metrics = m }
                            case .finished(_, let calls, let m):
                                completedToolCalls = calls
                                mutateMessageByID(assistantMsgID, in: conversationID) { msg in
                                    if let m { msg.metrics = m }
                                    if !calls.isEmpty {
                                        msg.toolCalls = self.makeToolCallRecordsPublic(from: calls)
                                    }
                                }
                            }
                        }
                    } catch {
                        streamError = error
                    }

                    if case .clsSpillCapacityExceeded = streamError as? LLMClientError,
                       !hasRetriedCLSSpill,
                       !receivedOutput,
                       let compacted = await forceCompactForCLSSpill(
                           conversationID: conversationID,
                           trailingAssistantMsgID: assistantMsgID,
                           systemPrompt: systemPrompt,
                           messages: preparedMessages,
                           profile: profile,
                           apiKey: apiKey,
                           model: model
                       ) {
                        hasRetriedCLSSpill = true
                        preparedMessages = compacted
                        continue
                    }
                    break
                }
            }

            if let error = streamError {
                if iteration == 0 && !receivedOutput && suppressErrorIfFailoverEligible && Self.isFailoverEligibleError(error) {
                    return .failoverEligible(reason: error.localizedDescription, messageID: assistantMsgID)
                }
                mutateMessageByID(assistantMsgID, in: conversationID) { $0.errorMessage = error.localizedDescription }
                persistConversationByID(conversationID)
                return .failed(error: error.localizedDescription, modelUsed: displayModel, toolCalls: totalToolCalls)
            }

            lastAssistantText = conversations.first(where: { $0.id == conversationID })?
                .messages.first(where: { $0.id == assistantMsgID })?.content ?? lastAssistantText
            persistConversationByID(conversationID)

            if completedToolCalls.isEmpty {
                return .succeeded(text: lastAssistantText, modelUsed: displayModel, toolCalls: totalToolCalls)
            }

            let records = makeToolCallRecordsPublic(from: completedToolCalls)
            let activeConv = conversations.first(where: { $0.id == conversationID })

            for (tcIdx, record) in records.enumerated() {
                totalToolCalls += 1
                let isVirtualSubagent = record.serverName == ResearchSubagent.virtualServerName
                    && record.toolName == ResearchSubagent.virtualToolName

                // Enforce declarative .remoteRelay tool permission rules
                let permitted: Bool
                let blockReason: String
                if isVirtualSubagent {
                    permitted = settings.enableResearchSubagent
                    blockReason = "Research subagent is disabled."
                } else {
                    let eval = ToolPermissionEngine.evaluate(
                        serverName: record.serverName,
                        toolName: record.toolName,
                        argumentsJSON: record.argumentsJSON,
                        context: .remoteRelay,
                        rules: settings.toolPermissionRules
                    )
                    permitted = (eval.action == .allow)
                    blockReason = eval.reason
                }

                guard permitted else {
                    let blockedText = "Tool '\(record.toolName)' blocked in Remote Relay mode: \(blockReason)"
                    updateToolCallByID(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                        tc.status = .denied
                        tc.resultText = blockedText
                        tc.isError = true
                    }
                    appendMessageToConversation(
                        ChatMessage(role: .tool, content: blockedText, toolCallID: record.id, toolName: record.qualifiedName),
                        conversationID: conversationID
                    )
                    continue
                }

                _ = try? await syncClient.updateJobProgress(
                    baseURL: baseURL,
                    bearerToken: bearerToken,
                    jobId: job.id,
                    hostDeviceId: hostDeviceId,
                    progressText: "Running \(record.toolName) on Mac mini...",
                    toolCallCount: totalToolCalls,
                    leaseSeconds: 120
                )

                updateToolCallByID(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                    tc.status = .running
                }

                let start = Date()
                do {
                    let rawText: String
                    let isErrorFlag: Bool
                    if isVirtualSubagent {
                        rawText = try await executeResearchSubagentToolCall(record: record, conversation: activeConv)
                        isErrorFlag = false
                    } else {
                        let scopedArgs = scopedToolArgumentsJSON(for: record, conversation: activeConv)
                        let res = try await mcpManager.callTool(
                            serverName: record.serverName,
                            toolName: record.toolName,
                            argumentsJSON: scopedArgs
                        )
                        rawText = res.text
                        isErrorFlag = res.isError
                    }
                    let trimmed = ContextCompactor.trimToolOutput(
                        rawText.isEmpty ? "(empty tool result)" : rawText,
                        maxChars: effectiveContextBudgetConfig(for: profile).maxToolResultChars
                    )
                    let elapsed = Date().timeIntervalSince(start) * 1000.0
                    updateToolCallByID(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                        tc.status = isErrorFlag ? .failed : .completed
                        tc.resultText = trimmed
                        tc.isError = isErrorFlag
                        tc.durationMs = elapsed
                    }
                    appendMessageToConversation(
                        ChatMessage(role: .tool, content: trimmed, toolCallID: record.id, toolName: record.qualifiedName),
                        conversationID: conversationID
                    )
                } catch {
                    let elapsed = Date().timeIntervalSince(start) * 1000.0
                    let errText = "Error executing tool: \(error.localizedDescription)"
                    updateToolCallByID(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                        tc.status = .failed
                        tc.resultText = errText
                        tc.isError = true
                        tc.durationMs = elapsed
                    }
                    appendMessageToConversation(
                        ChatMessage(role: .tool, content: errText, toolCallID: record.id, toolName: record.qualifiedName),
                        conversationID: conversationID
                    )
                }
            }
            persistConversationByID(conversationID)
        }

        return .succeeded(text: lastAssistantText, modelUsed: displayModel, toolCalls: totalToolCalls)
    }
}

private extension String {
    func asyncFlatMap(_ transform: (String) async throws -> String) async throws -> String {
        try await transform(self)
    }
}
