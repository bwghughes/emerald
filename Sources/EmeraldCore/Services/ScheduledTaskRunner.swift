import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Built-In Scheduled Task Templates

public enum ScheduledTaskPreset: String, CaseIterable, Identifiable, Sendable {
    case morningPotWatch
    case weekdayInboxTriage
    case weeklyInvoicesAudit
    case hourlyUrgentWorkCheck
    case nightlyMemoryConsolidation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .morningPotWatch: return "Morning Pot Watch Digest"
        case .weekdayInboxTriage: return "Weekday Inbox Triage"
        case .weeklyInvoicesAudit: return "Weekly Bills & Invoices Audit"
        case .hourlyUrgentWorkCheck: return "Hourly Urgent Email Check"
        case .nightlyMemoryConsolidation: return "Nightly Memory Consolidation (Dreaming)"
        }
    }

    public var subtitle: String {
        switch self {
        case .morningPotWatch: return "Daily 08:00 · Banking Bot · Starling Pot Watch"
        case .weekdayInboxTriage: return "Weekdays 08:30 · Mail Bot · All Gmail Accounts"
        case .weeklyInvoicesAudit: return "Mondays 09:00 · Mail Bot · Invoices & Receipts"
        case .hourlyUrgentWorkCheck: return "Every 60 min · Mail Bot · Unread Urgent Check"
        case .nightlyMemoryConsolidation: return "Daily 02:00 · General Bot · Distill Memory on minillm"
        }
    }

    public var iconName: String {
        switch self {
        case .morningPotWatch: return "sterlingsign.circle.fill"
        case .weekdayInboxTriage: return "envelope.badge.fill"
        case .weeklyInvoicesAudit: return "doc.text.magnifyingglass"
        case .hourlyUrgentWorkCheck: return "bell.badge.fill"
        case .nightlyMemoryConsolidation: return "moon.stars.fill"
        }
    }

    public func makeTask() -> ScheduledTask {
        switch self {
        case .morningPotWatch:
            return ScheduledTask(
                name: "Morning Pot Watch Digest",
                botID: BotConfig.bankingBotID,
                prompt: "Give me today's 15-second Starling Pot Watch digest: headline, exact top-up advice line if short before payday, any RETRYING payments due immediately, and next 7 days outgoings.",
                schedule: TaskSchedule(kind: .daily, hour: 8, minute: 0),
                isEnabled: true,
                toolPolicy: .readOnlyAutoApprove,
                deliveryMode: .dedicatedConversation,
                notifyOnCompletion: true,
                runMissedOnLaunch: true
            )
        case .weekdayInboxTriage:
            return ScheduledTask(
                name: "Weekday Inbox Triage",
                botID: BotConfig.mailBotID,
                prompt: "Run a morning inbox triage across all connected Personal and Google Workspace accounts. Call list_gmail_accounts and search_gmail_messages with query 'is:unread in:inbox newer_than:2d', then summarize Action Needed, Needs Reply, and FYI in clean tables.",
                schedule: TaskSchedule(kind: .weekdays, hour: 8, minute: 30),
                isEnabled: true,
                toolPolicy: .readOnlyAutoApprove,
                deliveryMode: .dedicatedConversation,
                notifyOnCompletion: true,
                runMissedOnLaunch: true
            )
        case .weeklyInvoicesAudit:
            return ScheduledTask(
                name: "Weekly Invoices & Bills Audit",
                botID: BotConfig.mailBotID,
                prompt: "Search all connected Gmail accounts for invoices, bills, payment notices, or receipts from the last 7 days (`(invoice OR bill OR receipt OR \"direct debit\" OR payment) newer_than:7d`) and present a clean summary table by account, sender, subject, and amount.",
                schedule: TaskSchedule(kind: .weekly, hour: 9, minute: 0, weekdays: [.monday]),
                isEnabled: true,
                toolPolicy: .readOnlyAutoApprove,
                deliveryMode: .newConversationEachRun,
                notifyOnCompletion: true,
                runMissedOnLaunch: false
            )
        case .hourlyUrgentWorkCheck:
            return ScheduledTask(
                name: "Hourly Urgent Email Check",
                botID: BotConfig.mailBotID,
                prompt: "Check for any unread high-priority or urgent emails received in the last 2 hours (`is:unread in:inbox newer_than:2h`) across connected accounts. Ignore automated newsletters and only report real people or time-sensitive alerts.",
                schedule: TaskSchedule(kind: .interval, intervalMinutes: 60),
                isEnabled: true,
                toolPolicy: .readOnlyAutoApprove,
                deliveryMode: .dedicatedConversation,
                notifyOnCompletion: true,
                runMissedOnLaunch: false
            )
        case .nightlyMemoryConsolidation:
            return ScheduledTask(
                name: "Nightly Memory Consolidation",
                botID: BotConfig.generalBotID,
                prompt: "[EMERALD_MEMORY_CONSOLIDATION] Consolidate recent conversations into concise plain-Markdown durable memory across bots without duplicating or inventing facts.",
                schedule: TaskSchedule(kind: .daily, hour: 2, minute: 0),
                isEnabled: true,
                toolPolicy: .readOnlyAutoApprove,
                deliveryMode: .dedicatedConversation,
                notifyOnCompletion: false,
                runMissedOnLaunch: false
            )
        }
    }
}

// MARK: - Safe Local Notification Helper (macOS & iOS)

public enum EmeraldNotificationHelper {
    private static var isRunningInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public static func requestAuthorizationIfNeeded() {
        #if canImport(UserNotifications)
        guard isRunningInsideAppBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        #endif
    }

    public static func postCompletionNotification(title: String, body: String) {
        #if canImport(UserNotifications)
        guard isRunningInsideAppBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        let cleanBody = body
            .replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = String(cleanBody.prefix(180))
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "emerald-schedule-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
        #endif
    }
}

// MARK: - AppState Scheduler Engine & Unattended Runner

extension AppState {
    public var enabledScheduledTaskCount: Int {
        scheduledTasks.filter(\.isEnabled).count
    }

    public func initializeSchedulerState() {
        scheduledTasks = schedulerStore.loadTasks()
        scheduledTaskRuns = schedulerStore.loadRunHistory()

        let now = Date()
        var didMutate = false
        for idx in scheduledTasks.indices where scheduledTasks[idx].isEnabled {
            if let existingNext = scheduledTasks[idx].nextRunAt {
                if existingNext <= now && !scheduledTasks[idx].runMissedOnLaunch {
                    scheduledTasks[idx].nextRunAt = ScheduleCalculator.nextRunDate(
                        for: scheduledTasks[idx].schedule,
                        after: now,
                        lastRunAt: scheduledTasks[idx].lastRunAt
                    )
                    didMutate = true
                }
            } else {
                scheduledTasks[idx].nextRunAt = ScheduleCalculator.nextRunDate(
                    for: scheduledTasks[idx].schedule,
                    after: now,
                    lastRunAt: scheduledTasks[idx].lastRunAt
                )
                didMutate = true
            }
        }
        if didMutate {
            saveScheduledTasks()
        }
    }

    public func startSchedulerLoop() {
        schedulerTickerTask?.cancel()
        if scheduledTasks.contains(where: { $0.isEnabled && $0.notifyOnCompletion }) {
            EmeraldNotificationHelper.requestAuthorizationIfNeeded()
        }
        schedulerTickerTask = Task { [weak self] in
            // Short initial delay so managed MCP servers (Starling & Gmail) connect first
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                await self.evaluateDueScheduledTasks()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    public func saveScheduledTasks() {
        try? schedulerStore.saveTasks(scheduledTasks)
        if !isApplyingRemoteSync {
            scheduleDebouncedSync()
        }
    }

    public func saveScheduledTaskRuns() {
        try? schedulerStore.saveRunHistory(scheduledTaskRuns)
        if !isApplyingRemoteSync {
            scheduleDebouncedSync()
        }
    }

    @discardableResult
    public func upsertScheduledTask(_ task: ScheduledTask) -> ScheduledTask {
        var updated = task
        if updated.isEnabled {
            updated.nextRunAt = ScheduleCalculator.nextRunDate(
                for: updated.schedule,
                after: Date(),
                lastRunAt: updated.lastRunAt
            )
            if updated.notifyOnCompletion {
                EmeraldNotificationHelper.requestAuthorizationIfNeeded()
            }
        } else {
            updated.nextRunAt = nil
        }

        if let idx = scheduledTasks.firstIndex(where: { $0.id == updated.id }) {
            scheduledTasks[idx] = updated
        } else {
            scheduledTasks.insert(updated, at: 0)
        }
        store.touchScheduledTaskUpdatedAt(id: updated.id)
        saveScheduledTasks()
        return updated
    }

    public func deleteScheduledTask(id: UUID) {
        scheduledTasks.removeAll { $0.id == id }
        store.recordTombstone(id: id.uuidString, kind: .scheduledTask)
        saveScheduledTasks()
    }

    public func toggleScheduledTaskEnabled(id: UUID) {
        guard let idx = scheduledTasks.firstIndex(where: { $0.id == id }) else { return }
        scheduledTasks[idx].isEnabled.toggle()
        if scheduledTasks[idx].isEnabled {
            scheduledTasks[idx].nextRunAt = ScheduleCalculator.nextRunDate(
                for: scheduledTasks[idx].schedule,
                after: Date(),
                lastRunAt: scheduledTasks[idx].lastRunAt
            )
            if scheduledTasks[idx].notifyOnCompletion {
                EmeraldNotificationHelper.requestAuthorizationIfNeeded()
            }
        } else {
            scheduledTasks[idx].nextRunAt = nil
        }
        store.touchScheduledTaskUpdatedAt(id: id)
        saveScheduledTasks()
    }

    public func clearScheduledTaskRunHistory() {
        let now = Date()
        for run in scheduledTaskRuns {
            store.recordTombstone(id: run.id.uuidString, kind: .scheduledRun, deletedAt: now)
        }
        scheduledTaskRuns.removeAll()
        saveScheduledTaskRuns()
    }

    @discardableResult
    public func addPresetScheduledTask(_ preset: ScheduledTaskPreset) -> ScheduledTask {
        upsertScheduledTask(preset.makeTask())
    }

    public func runScheduledTaskNow(id: UUID) {
        guard !runningScheduledTaskIDs.contains(id) else { return }
        Task {
            await executeScheduledTask(id: id, manual: true)
        }
    }

    public func openConversationFromRun(_ run: ScheduledTaskRun) {
        guard let convID = run.conversationID,
              let conv = conversations.first(where: { $0.id == convID }) else { return }
        if let bid = conv.botID, settings.bots.contains(where: { $0.id == bid }) {
            settings.selectedBotID = bid
            saveSettings()
        }
        selectedConversationID = convID
        showSchedulesSheet = false
    }

    // MARK: - Due Check & Background Execution

    public func evaluateDueScheduledTasks() async {
        let now = Date()
        var dueIDs: [UUID] = []

        for idx in scheduledTasks.indices {
            guard scheduledTasks[idx].isEnabled,
                  !runningScheduledTaskIDs.contains(scheduledTasks[idx].id),
                  let next = scheduledTasks[idx].nextRunAt,
                  next <= now else {
                continue
            }
            dueIDs.append(scheduledTasks[idx].id)
            // Advance schedule immediately to prevent double firing
            if scheduledTasks[idx].schedule.kind == .once {
                scheduledTasks[idx].isEnabled = false
                scheduledTasks[idx].nextRunAt = nil
            } else {
                scheduledTasks[idx].nextRunAt = ScheduleCalculator.nextRunDate(
                    for: scheduledTasks[idx].schedule,
                    after: now,
                    lastRunAt: now
                )
            }
        }

        if !dueIDs.isEmpty {
            saveScheduledTasks()
            for id in dueIDs {
                Task { [weak self] in
                    await self?.executeScheduledTask(id: id, manual: false)
                }
            }
        }
    }

    public func executeScheduledTask(id: UUID, manual: Bool) async {
        guard let taskSnapshot = scheduledTasks.first(where: { $0.id == id }) else { return }
        guard !runningScheduledTaskIDs.contains(id) else { return }

        runningScheduledTaskIDs.insert(id)
        defer { runningScheduledTaskIDs.remove(id) }

        let targetBot = settings.bots.first(where: { $0.id == taskSnapshot.botID }) ?? settings.activeBot
        let convID = resolveConversationID(for: taskSnapshot, bot: targetBot)

        var runRecord = ScheduledTaskRun(
            taskID: taskSnapshot.id,
            taskName: taskSnapshot.name,
            botID: targetBot.id,
            startedAt: Date(),
            status: .running,
            conversationID: convID,
            wasManualTrigger: manual
        )
        scheduledTaskRuns.insert(runRecord, at: 0)
        saveScheduledTaskRuns()

        // Special handling for Nightly Memory Consolidation ("Dreaming") scheduled task
        if taskSnapshot.prompt.contains("[EMERALD_MEMORY_CONSOLIDATION]") {
            let consolidationResult = await runMemoryConsolidationNow(for: nil)
            let finishedAt = Date()
            switch consolidationResult {
            case .success(let summary):
                runRecord.status = .succeeded
                runRecord.finishedAt = finishedAt
                runRecord.modelUsed = settings.activeProfile.selectedModel
                runRecord.summary = summary
                appendMessageToConversation(
                    ChatMessage(role: .assistant, content: summary, modelUsed: runRecord.modelUsed),
                    conversationID: convID
                )
                persistConversationByID(convID)
                updateTaskAfterRun(
                    taskID: id,
                    finishedAt: finishedAt,
                    status: .succeeded,
                    summary: summary,
                    dedicatedConvID: taskSnapshot.deliveryMode == .dedicatedConversation ? convID : nil
                )
            case .failure(let err):
                runRecord.status = .failed
                runRecord.finishedAt = finishedAt
                runRecord.errorMessage = err.localizedDescription
                runRecord.summary = "Failed: \(err.localizedDescription)"
                updateTaskAfterRun(
                    taskID: id,
                    finishedAt: finishedAt,
                    status: .failed,
                    summary: runRecord.summary,
                    dedicatedConvID: taskSnapshot.deliveryMode == .dedicatedConversation ? convID : nil
                )
            }
            if let rIdx = scheduledTaskRuns.firstIndex(where: { $0.id == runRecord.id }) {
                scheduledTaskRuns[rIdx] = runRecord
            }
            saveScheduledTaskRuns()
            return
        }

        // Append scheduled prompt message into the target conversation
        let promptMsg = ChatMessage(
            role: .user,
            content: "[\(manual ? "Manual Run" : "Scheduled"): \(taskSnapshot.name)]\n\n\(taskSnapshot.prompt)"
        )
        appendMessageToConversation(promptMsg, conversationID: convID)
        persistConversationByID(convID)

        guard let conv = conversations.first(where: { $0.id == convID }) else { return }
        let primaryProfile = effectiveProfile(for: conv)
        let fallback = fallbackProfile(for: conv)
        let generation = effectiveGeneration(for: conv)
        let slaTimeout: Double? = fallback != nil ? max(3.0, targetBot.failoverTimeoutSeconds ?? 12.0) : nil

        let primaryResult = await runHeadlessScheduledSession(
            task: taskSnapshot,
            conversationID: convID,
            profile: primaryProfile,
            model: effectiveModel(for: conv, profile: primaryProfile),
            generation: generation,
            requestTimeoutSeconds: slaTimeout,
            isFailoverAttempt: false,
            suppressErrorIfFailoverEligible: fallback != nil
        )

        var finalOutcome = primaryResult
        if case .failoverEligible(_, let failedMsgID) = primaryResult,
           let fallbackProfile = fallback {
            removeMessageByID(failedMsgID, in: convID)
            let fbModel = effectiveModel(for: conversations.first(where: { $0.id == convID }), profile: fallbackProfile)
            finalOutcome = await runHeadlessScheduledSession(
                task: taskSnapshot,
                conversationID: convID,
                profile: fallbackProfile,
                model: fbModel,
                generation: generation,
                requestTimeoutSeconds: nil,
                isFailoverAttempt: true,
                suppressErrorIfFailoverEligible: false
            )
        }

        let finishedAt = Date()
        switch finalOutcome {
        case .succeeded(let summary, let modelUsed, let toolCount):
            runRecord.status = .succeeded
            runRecord.finishedAt = finishedAt
            runRecord.modelUsed = modelUsed
            runRecord.toolCallCount = toolCount
            runRecord.summary = summary
            updateTaskAfterRun(
                taskID: id,
                finishedAt: finishedAt,
                status: .succeeded,
                summary: summary,
                dedicatedConvID: taskSnapshot.deliveryMode == .dedicatedConversation ? convID : nil
            )
            if taskSnapshot.notifyOnCompletion {
                EmeraldNotificationHelper.postCompletionNotification(
                    title: "Emerald · \(taskSnapshot.name)",
                    body: summary.isEmpty ? "Completed successfully." : summary
                )
            }
        case .failed(let errMsg, _, _),
             .failoverEligible(let errMsg, _):
            let resolvedModel: String? = {
                if case .failed(_, let m, _) = finalOutcome { return m }
                return nil
            }()
            let resolvedTools: Int = {
                if case .failed(_, _, let c) = finalOutcome { return c }
                return 0
            }()
            runRecord.status = .failed
            runRecord.finishedAt = finishedAt
            runRecord.modelUsed = resolvedModel
            runRecord.toolCallCount = resolvedTools
            runRecord.errorMessage = errMsg
            runRecord.summary = "Failed: \(errMsg)"
            updateTaskAfterRun(
                taskID: id,
                finishedAt: finishedAt,
                status: .failed,
                summary: "Failed: \(errMsg)",
                dedicatedConvID: taskSnapshot.deliveryMode == .dedicatedConversation ? convID : nil
            )
            if taskSnapshot.notifyOnCompletion {
                EmeraldNotificationHelper.postCompletionNotification(
                    title: "Emerald · \(taskSnapshot.name) Failed",
                    body: errMsg
                )
            }
        }

        if let rIdx = scheduledTaskRuns.firstIndex(where: { $0.id == runRecord.id }) {
            scheduledTaskRuns[rIdx] = runRecord
        }
        saveScheduledTaskRuns()
    }

    private func updateTaskAfterRun(
        taskID: UUID,
        finishedAt: Date,
        status: ScheduledRunStatus,
        summary: String,
        dedicatedConvID: UUID?
    ) {
        guard let idx = scheduledTasks.firstIndex(where: { $0.id == taskID }) else { return }
        scheduledTasks[idx].lastRunAt = finishedAt
        scheduledTasks[idx].lastRunStatus = status
        scheduledTasks[idx].lastRunSummary = String(summary.prefix(240))
        if let dedicatedConvID {
            scheduledTasks[idx].dedicatedConversationID = dedicatedConvID
        }
        if scheduledTasks[idx].isEnabled {
            scheduledTasks[idx].nextRunAt = ScheduleCalculator.nextRunDate(
                for: scheduledTasks[idx].schedule,
                after: finishedAt,
                lastRunAt: finishedAt
            )
        }
        store.touchScheduledTaskUpdatedAt(id: taskID, date: finishedAt)
        saveScheduledTasks()
    }

    private func resolveConversationID(for task: ScheduledTask, bot: BotConfig) -> UUID {
        if task.deliveryMode == .dedicatedConversation,
           let existingID = task.dedicatedConversationID,
           conversations.contains(where: { $0.id == existingID }) {
            return existingID
        }

        let title: String
        if task.deliveryMode == .dedicatedConversation {
            title = "⏰ \(task.name)"
        } else {
            let fmt = DateFormatter()
            fmt.dateFormat = "d MMM HH:mm"
            title = "⏰ \(task.name) · \(fmt.string(from: Date()))"
        }

        let conv = Conversation(
            botID: bot.id,
            title: title,
            systemPrompt: bot.kind == .general ? settings.defaultSystemPrompt : bot.systemPrompt,
            systemPromptPresetID: bot.kind == .general ? settings.defaultSystemPromptPresetID : nil
        )
        conversations.insert(conv, at: 0)
        try? store.saveConversation(conv)
        return conv.id
    }

    /// Filters a bot's effective tools according to the scheduled task's unattended safety policy.
    public func scheduledTaskTools(for task: ScheduledTask, conversation: Conversation) -> [MCPTool] {
        let baseTools = effectiveTools(for: conversation)
        return baseTools.filter { isToolAllowedUnattended($0, policy: task.toolPolicy) }
    }

    public func isToolAllowedUnattended(
        _ tool: MCPTool,
        policy: ScheduledTaskToolPolicy,
        argumentsJSON: String = "{}"
    ) -> Bool {
        if tool.serverName == ResearchSubagent.virtualServerName && tool.name == ResearchSubagent.virtualToolName {
            return settings.enableResearchSubagent
        }

        let eval = ToolPermissionEngine.evaluate(
            serverName: tool.serverName,
            toolName: tool.name,
            argumentsJSON: argumentsJSON,
            context: .scheduled,
            rules: settings.toolPermissionRules
        )

        switch policy {
        case .allowAllBotTools:
            // Honor explicit argument-scoped regex deny rules even under allowAllBotTools
            if let matched = eval.matchedRule,
               let regex = matched.argumentRegex,
               !regex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               eval.action == .deny {
                return false
            }
            return true
        case .allowDraftsAndReadOnly:
            if eval.matchedRule != nil && eval.action == .deny {
                return false
            }
            if tool.serverName == BotConfig.gmailMCPServerName {
                return BotGmailAccess.readOnlyToolNames.contains(tool.name) || tool.name == "create_gmail_draft"
            }
            if tool.serverName == BotConfig.starlingMCPServerName {
                return tool.name != "manage_bill_rules"
            }
            if eval.matchedRule != nil && eval.action == .allow {
                return true
            }
            let key = AppSettings.toolPermissionKey(serverName: tool.serverName, toolName: tool.name)
            return settings.alwaysAllowedTools.contains(key)
        case .readOnlyAutoApprove:
            if eval.matchedRule != nil && eval.action == .deny {
                return false
            }
            if tool.serverName == BotConfig.gmailMCPServerName {
                return BotGmailAccess.readOnlyToolNames.contains(tool.name)
            }
            if tool.serverName == BotConfig.starlingMCPServerName {
                return tool.name != "manage_bill_rules"
            }
            if eval.matchedRule != nil && eval.action == .allow {
                return ResearchSubagent.isReadOnlyTool(tool)
            }
            let key = AppSettings.toolPermissionKey(serverName: tool.serverName, toolName: tool.name)
            return settings.alwaysAllowedTools.contains(key)
        }
    }

    private enum HeadlessRunOutcome {
        case succeeded(summary: String, modelUsed: String, toolCalls: Int)
        case failed(error: String, modelUsed: String, toolCalls: Int)
        case failoverEligible(reason: String, messageID: UUID)
    }

    private func runHeadlessScheduledSession(
        task: ScheduledTask,
        conversationID: UUID,
        profile: EndpointProfile,
        model: String,
        generation: GenerationParameters,
        requestTimeoutSeconds: Double?,
        isFailoverAttempt: Bool,
        suppressErrorIfFailoverEligible: Bool
    ) async -> HeadlessRunOutcome {
        guard let initialConv = conversations.first(where: { $0.id == conversationID }) else {
            return .failed(error: "Target conversation missing.", modelUsed: model, toolCalls: 0)
        }

        if profile.isOnDevice {
            let tools = scheduledTaskTools(for: task, conversation: initialConv)
            let systemPrompt = effectiveSystemPrompt(for: initialConv)
            let displayModel = isFailoverAttempt
                ? "\(OnDeviceFoundationModelClient.modelDisplayName) (Failover)"
                : OnDeviceFoundationModelClient.modelDisplayName
            let assistantMsg = ChatMessage(role: .assistant, content: "", reasoning: "", modelUsed: displayModel)
            let assistantMsgID = assistantMsg.id
            appendMessageToConversation(assistantMsg, conversationID: conversationID)

            var receivedOutput = false
            let stream = OnDeviceFoundationModelClient.streamChat(
                systemPrompt: systemPrompt,
                messages: initialConv.messages,
                tools: tools,
                generation: generation
            ) { [weak self] mcpTool, argsJSON in
                guard let self else { return "Error: App closed." }
                return await self.executeScheduledMCPToolCall(
                    tool: mcpTool,
                    argumentsJSON: argsJSON,
                    task: task,
                    assistantMsgID: assistantMsgID,
                    conversationID: conversationID
                )
            }

            do {
                for try await event in stream {
                    switch event {
                    case .contentDelta(let delta):
                        receivedOutput = true
                        mutateMessageByID(assistantMsgID, in: conversationID) { $0.content += delta }
                    case .finished(let durationMs):
                        mutateMessageByID(assistantMsgID, in: conversationID) { $0.metrics = MessageMetrics(durationMs: durationMs) }
                    }
                }
                persistConversationByID(conversationID)
                let finalMsg = conversations.first(where: { $0.id == conversationID })?
                    .messages.first(where: { $0.id == assistantMsgID })
                return .succeeded(
                    summary: Self.extractRunSummary(from: finalMsg?.content ?? ""),
                    modelUsed: displayModel,
                    toolCalls: finalMsg?.toolCalls.count ?? 0
                )
            } catch {
                if !receivedOutput && suppressErrorIfFailoverEligible && Self.isFailoverEligibleError(error) {
                    return .failoverEligible(reason: error.localizedDescription, messageID: assistantMsgID)
                }
                mutateMessageByID(assistantMsgID, in: conversationID) { $0.errorMessage = error.localizedDescription }
                persistConversationByID(conversationID)
                let toolCount = conversations.first(where: { $0.id == conversationID })?
                    .messages.first(where: { $0.id == assistantMsgID })?.toolCalls.count ?? 0
                return .failed(error: error.localizedDescription, modelUsed: displayModel, toolCalls: toolCount)
            }
        }

        let maxIterations = max(1, generation.maxToolIterations)
        let displayModel = isFailoverAttempt ? "\(model) (Failover)" : model
        var totalToolCalls = 0
        var lastAssistantText = ""

        for iteration in 0..<maxIterations {
            guard let conv = conversations.first(where: { $0.id == conversationID }) else {
                return .failed(error: "Conversation deleted during run.", modelUsed: displayModel, toolCalls: totalToolCalls)
            }

            let tools = scheduledTaskTools(for: task, conversation: conv)
            let systemPrompt = effectiveSystemPrompt(for: conv)
            let assistantMsg = ChatMessage(role: .assistant, content: "", reasoning: "", modelUsed: displayModel)
            let assistantMsgID = assistantMsg.id
            appendMessageToConversation(assistantMsg, conversationID: conversationID)

            let apiKey = resolvedAPIKey(for: profile)
            var preparedMessages = await prepareMessagesForRequest(
                systemPrompt: systemPrompt,
                messages: conv.messages,
                profile: profile,
                apiKey: apiKey,
                model: model
            )
            var completedToolCalls: [StreamedToolCall] = []
            var receivedOutput = false
            var streamError: Error?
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
                        case .contentDelta(let delta):
                            receivedOutput = true
                            mutateMessageByID(assistantMsgID, in: conversationID) { $0.content += delta }
                        case .reasoningDelta(let delta):
                            receivedOutput = true
                            mutateMessageByID(assistantMsgID, in: conversationID) { $0.reasoning += delta }
                        case .toolCallsUpdated(let streamedCalls):
                            receivedOutput = true
                            let records = makeToolCallRecordsPublic(from: streamedCalls)
                            mutateMessageByID(assistantMsgID, in: conversationID) { $0.toolCalls = records }
                        case .metricsUpdated(let metrics):
                            mutateMessageByID(assistantMsgID, in: conversationID) { $0.metrics = metrics }
                        case .finished(_, let toolCalls, let metrics):
                            completedToolCalls = toolCalls
                            mutateMessageByID(assistantMsgID, in: conversationID) { msg in
                                if let m = metrics { msg.metrics = m }
                                if !toolCalls.isEmpty {
                                    msg.toolCalls = self.makeToolCallRecordsPublic(from: toolCalls)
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
                extractAndMergeTodosIfAny(from: lastAssistantText, botID: task.botID, conversationID: conversationID)
                return .succeeded(
                    summary: Self.extractRunSummary(from: lastAssistantText),
                    modelUsed: displayModel,
                    toolCalls: totalToolCalls
                )
            }

            let records = makeToolCallRecordsPublic(from: completedToolCalls)
            let activeConv = conversations.first(where: { $0.id == conversationID })
            for (tcIdx, record) in records.enumerated() {
                totalToolCalls += 1
                let isVirtualSubagent = record.serverName == ResearchSubagent.virtualServerName
                    && record.toolName == ResearchSubagent.virtualToolName
                let toolObj = isVirtualSubagent
                    ? ResearchSubagent.virtualMCPTool()
                    : mcpManager.tool(forQualifiedName: record.qualifiedName)
                let permitted = toolObj.map {
                    isToolAllowedUnattended($0, policy: task.toolPolicy, argumentsJSON: record.argumentsJSON)
                } ?? (task.toolPolicy == .allowAllBotTools)

                guard permitted else {
                    let blockedText = "Tool '\(record.toolName)' blocked by scheduled task safety policy (\(task.toolPolicy.displayName))."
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
                        let result = try await mcpManager.callTool(
                            serverName: record.serverName,
                            toolName: record.toolName,
                            argumentsJSON: scopedArgs
                        )
                        rawText = result.text
                        isErrorFlag = result.isError
                    }
                    let trimmedText = ContextCompactor.trimToolOutput(
                        rawText.isEmpty ? "(empty tool result)" : rawText,
                        maxChars: effectiveContextBudgetConfig(for: profile).maxToolResultChars
                    )
                    let elapsed = Date().timeIntervalSince(start) * 1000.0
                    updateToolCallByID(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                        tc.status = isErrorFlag ? .failed : .completed
                        tc.resultText = trimmedText
                        tc.isError = isErrorFlag
                        tc.durationMs = elapsed
                    }
                    appendMessageToConversation(
                        ChatMessage(
                            role: .tool,
                            content: trimmedText,
                            toolCallID: record.id,
                            toolName: record.qualifiedName
                        ),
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

        return .succeeded(
            summary: Self.extractRunSummary(from: lastAssistantText),
            modelUsed: displayModel,
            toolCalls: totalToolCalls
        )
    }

    private func executeScheduledMCPToolCall(
        tool: MCPTool,
        argumentsJSON: String,
        task: ScheduledTask,
        assistantMsgID: UUID,
        conversationID: UUID
    ) async -> String {
        let record = ToolCallRecord(
            id: "sched_\(UUID().uuidString.prefix(8))",
            qualifiedName: tool.qualifiedName,
            serverName: tool.serverName,
            toolName: tool.name,
            argumentsJSON: argumentsJSON.isEmpty ? "{}" : argumentsJSON,
            status: .running
        )
        var insertedIndex = 0
        mutateMessageByID(assistantMsgID, in: conversationID) { msg in
            insertedIndex = msg.toolCalls.count
            msg.toolCalls.append(record)
        }

        guard isToolAllowedUnattended(tool, policy: task.toolPolicy) else {
            let blocked = "Blocked by scheduled task safety policy."
            updateToolCallByID(at: insertedIndex, in: assistantMsgID, conversationID: conversationID) { tc in
                tc.status = .denied
                tc.resultText = blocked
                tc.isError = true
            }
            return blocked
        }

        let start = Date()
        do {
            let activeConv = conversations.first(where: { $0.id == conversationID })
            let scopedArgs = scopedToolArgumentsJSON(for: record, conversation: activeConv)
            let result = try await mcpManager.callTool(
                serverName: record.serverName,
                toolName: record.toolName,
                argumentsJSON: scopedArgs
            )
            let elapsed = Date().timeIntervalSince(start) * 1000.0
            updateToolCallByID(at: insertedIndex, in: assistantMsgID, conversationID: conversationID) { tc in
                tc.status = result.isError ? .failed : .completed
                tc.resultText = result.text
                tc.isError = result.isError
                tc.durationMs = elapsed
            }
            persistConversationByID(conversationID)
            return result.text.isEmpty ? "(empty tool result)" : result.text
        } catch {
            let errText = "Error executing tool: \(error.localizedDescription)"
            updateToolCallByID(at: insertedIndex, in: assistantMsgID, conversationID: conversationID) { tc in
                tc.status = .failed
                tc.resultText = errText
                tc.isError = true
            }
            persistConversationByID(conversationID)
            return errText
        }
    }

    private static func extractRunSummary(from text: String) -> String {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("|") && !$0.hasPrefix("---") }
        let first = lines.first ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(first.prefix(200))
    }
}
