import Foundation
import Testing
@testable import EmeraldAgent
@testable import EmeraldLLM
@testable import EmeraldMCP

@Suite("EmeraldAgent Tests")
struct EmeraldAgentTests {

    // MARK: - 1. ContextCompactor

    @Test("Token estimation handles empty text, prose, attachments, and tool calls")
    func tokenEstimation() {
        #expect(ContextCompactor.estimateTokens(text: "") == 0)
        #expect(ContextCompactor.estimateTokens(text: "hi") == 1)
        let prose = String(repeating: "abcd", count: 100)
        #expect(ContextCompactor.estimateTokens(text: prose) == 100)

        let attachment = ChatAttachment(
            kind: .localFile,
            name: "budget.csv",
            source: "/tmp/budget.csv",
            content: String(repeating: "row,123.45\n", count: 40)
        )
        let messages: [ChatMessage] = [
            ChatMessage(role: .user, content: "Summarize this file.", attachments: [attachment]),
            ChatMessage(
                role: .assistant,
                content: "",
                toolCalls: [
                    ToolCallRecord(
                        id: "call_1",
                        qualifiedName: "starling-banking__get_pot_forecast",
                        serverName: "starling-banking",
                        toolName: "get_pot_forecast",
                        argumentsJSON: #"{"forceRefresh":true}"#
                    )
                ]
            ),
            ChatMessage(role: .tool, content: #"{"shortfallPence":0}"#, toolCallID: "call_1", toolName: "starling-banking__get_pot_forecast")
        ]

        let total = ContextCompactor.estimateTokens(systemPrompt: "You are a helpful banking assistant.", messages: messages)
        #expect(total > 120)
    }

    @Test("effectiveContextWindow reads minillm ctx_size when online and falls back otherwise")
    func effectiveContextWindowReadsMinillmTelemetry() throws {
        let onlineJSON = Data(#"{"status":"ok","model":"Qwen4-35B.gguf","engine":{"model":"Qwen4-35B.gguf","ctx_size":65536}}"#.utf8)
        let minillmStatus = try JSONDecoder().decode(MinillmStatus.self, from: onlineJSON)
        #expect(
            ContextCompactor.effectiveContextWindow(telemetry: .minillmOnline(minillmStatus), fallback: 32768)
            == 65536
        )

        let missingCtxJSON = Data(#"{"status":"ok","model":"Qwen4-35B.gguf","engine":{"model":"Qwen4-35B.gguf"}}"#.utf8)
        let missingCtxStatus = try JSONDecoder().decode(MinillmStatus.self, from: missingCtxJSON)
        #expect(
            ContextCompactor.effectiveContextWindow(telemetry: .minillmOnline(missingCtxStatus), fallback: 16384)
            == 16384
        )
        #expect(
            ContextCompactor.effectiveContextWindow(telemetry: .genericOnline(modelCount: 3), fallback: 24576)
            == 24576
        )
        #expect(
            ContextCompactor.effectiveContextWindow(telemetry: .offline("Unreachable"), fallback: 8192)
            == 8192
        )
    }

    @Test("trimToolOutput preserves head, tail, and line count marker within maxChars")
    func trimToolOutputPreservesHeadTailAndMarker() {
        let short = "short output"
        #expect(ContextCompactor.trimToolOutput(short, maxChars: 200) == short)

        let lines = (1...200).map { "line-\($0): {\"amount\": \($0 * 100), \"merchant\": \"ACME Corp\"}" }
        let verbose = lines.joined(separator: "\n")
        let trimmed = ContextCompactor.trimToolOutput(verbose, maxChars: 600)

        #expect(trimmed.count <= 600)
        #expect(trimmed.hasPrefix("line-1:"))
        #expect(trimmed.hasSuffix("ACME Corp\"}"))
        #expect(trimmed.contains("200 total lines"))
        #expect(trimmed.contains("trimmed"))
    }

    @Test("compactMessages respects threshold, invokes summarizer, keeps recent turns, and falls back deterministically")
    func compactMessagesWithSummarizerAndFallback() async {
        let config = ContextBudgetConfig(
            autoCompactEnabled: true,
            defaultContextWindowTokens: 1200,
            compactTriggerRatio: 0.5,
            keepRecentMessages: 4,
            maxToolResultChars: 300
        )

        // Small conversation under threshold -> no-op
        let smallMessages = [
            ChatMessage(role: .user, content: "Hello"),
            ChatMessage(role: .assistant, content: "Hi there!")
        ]
        #expect(!ContextCompactor.needsCompaction(systemPrompt: "Sys", messages: smallMessages, contextWindowTokens: 1200, config: config))
        let noOp = await ContextCompactor.compactMessages(
            systemPrompt: "Sys",
            messages: smallMessages,
            contextWindowTokens: 1200,
            config: config
        )
        #expect(!noOp.didCompact)
        #expect(noOp.compactedMessages == smallMessages)
        #expect(noOp.compactedTurnCount == 0)

        // Build oversized conversation with verbose tool output
        var longMessages: [ChatMessage] = []
        for idx in 1...6 {
            longMessages.append(ChatMessage(
                role: .user,
                content: "Question \(idx): " + String(repeating: "detailed banking context ", count: 25)
            ))
            longMessages.append(ChatMessage(
                role: .assistant,
                content: "Answer \(idx): " + String(repeating: "forecast analysis notes ", count: 25)
            ))
        }
        // Add an oversized tool result inside the kept recent window
        longMessages.append(ChatMessage(
            role: .assistant,
            content: "Checking transactions.",
            toolCalls: [
                ToolCallRecord(
                    id: "tc_recent",
                    qualifiedName: "starling-banking__list_transactions",
                    serverName: "starling-banking",
                    toolName: "list_transactions",
                    argumentsJSON: "{}"
                )
            ]
        ))
        longMessages.append(ChatMessage(
            role: .tool,
            content: String(repeating: "tx_line_item_payload_data\n", count: 80),
            toolCallID: "tc_recent",
            toolName: "starling-banking__list_transactions"
        ))
        longMessages.append(ChatMessage(role: .user, content: "What is my total bills shortfall?"))
        longMessages.append(ChatMessage(role: .assistant, content: "Your bills pot is fully funded."))

        #expect(ContextCompactor.needsCompaction(systemPrompt: "Sys", messages: longMessages, contextWindowTokens: 1200, config: config))

        // 1) Custom LLM summarizer path
        let llmResult = await ContextCompactor.compactMessages(
            systemPrompt: "Sys",
            messages: longMessages,
            contextWindowTokens: 1200,
            config: config,
            summarizer: { _ in "- Discussed 6 rounds of banking forecasts.\n- Bills pot is fully funded." }
        )
        #expect(llmResult.didCompact)
        #expect(llmResult.compactedTurnCount == 12)
        #expect(llmResult.estimatedTokensAfter < llmResult.estimatedTokensBefore)
        #expect(llmResult.summaryText.contains("Bills pot is fully funded"))
        #expect(llmResult.compactedMessages.first?.role == .system)
        #expect(llmResult.compactedMessages.first?.content.hasPrefix("[Compacted Conversation Summary]") == true)
        #expect(llmResult.compactedMessages.count == 5) // 1 summary + 4 recent
        #expect(llmResult.compactedMessages.last?.content == "Your bills pot is fully funded.")
        // Verify oversized tool output in recent window was trimmed
        let recentToolMsg = llmResult.compactedMessages.first(where: { $0.role == .tool })
        #expect((recentToolMsg?.content.count ?? 9999) <= 300)

        // 2) Deterministic fallback when summarizer throws
        struct DummyError: Error {}
        let fallbackResult = await ContextCompactor.compactMessages(
            systemPrompt: "Sys",
            messages: longMessages,
            contextWindowTokens: 1200,
            config: config,
            summarizer: { _ in throw DummyError() }
        )
        #expect(fallbackResult.didCompact)
        #expect(!fallbackResult.summaryText.isEmpty)
        #expect(fallbackResult.summaryText.contains("User asked: Question 1"))
        #expect(fallbackResult.estimatedTokensAfter < fallbackResult.estimatedTokensBefore)
    }

    @Test("compactMessages does not orphan a .tool message at the start of kept recent turns")
    func compactMessagesAvoidsOrphanedToolMessage() async {
        let config = ContextBudgetConfig(
            autoCompactEnabled: true,
            defaultContextWindowTokens: 600,
            compactTriggerRatio: 0.2,
            keepRecentMessages: 2,
            maxToolResultChars: 500
        )

        let messages: [ChatMessage] = [
            ChatMessage(role: .user, content: String(repeating: "context ", count: 80)),
            ChatMessage(
                role: .assistant,
                content: "Running tool",
                toolCalls: [
                    ToolCallRecord(
                        id: "tc_1",
                        qualifiedName: "gmail__search_gmail_messages",
                        serverName: "gmail",
                        toolName: "search_gmail_messages",
                        argumentsJSON: #"{"query":"invoice"}"#
                    )
                ]
            ),
            ChatMessage(role: .tool, content: String(repeating: "email ", count: 60), toolCallID: "tc_1", toolName: "gmail__search_gmail_messages"),
            ChatMessage(role: .assistant, content: "Found 2 invoices.")
        ]

        let result = await ContextCompactor.compactMessages(
            systemPrompt: "Sys",
            messages: messages,
            contextWindowTokens: 600,
            config: config
        )
        #expect(result.didCompact)
        // Drop leading [Compacted Conversation Summary] and verify the first kept message is NOT `.tool`
        let keptTail = Array(result.compactedMessages.dropFirst())
        #expect(keptTail.first?.role != .tool)
        #expect(keptTail.first?.role == .assistant)
    }

    // MARK: - 2. AgentMemory & MemoryConsolidator

    @Test("AgentMemoryStore persists plain Markdown files on disk and reflects direct edits")
    func memoryStorePlainMarkdownPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-agent-mem-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AgentMemoryStore(directory: tempDir)
        let botID = UUID()

        let globalMem = MemoryDocument(
            botID: nil,
            kind: .memory,
            markdown: "## Preferences\n- Concise bullet summaries\n- UK currency (GBP)"
        )
        let botOrders = MemoryDocument(
            botID: botID,
            kind: .standingOrders,
            title: "Bills Bot Standing Orders",
            markdown: "- Always report shortfall in GBP before anything else."
        )

        #expect(globalMem.id == "global:memory")
        #expect(botOrders.id == "bot:\(botID.uuidString.lowercased()):standingOrders")

        try store.saveDocument(globalMem)
        try store.saveDocument(botOrders)

        // Verify real .md files exist under <tempDir>/memory/
        let globalFileURL = store.markdownFileURL(for: globalMem.id)
        let botFileURL = store.markdownFileURL(for: botOrders.id)
        #expect(globalFileURL.path.hasSuffix("/memory/global-memory.md"))
        #expect(FileManager.default.fileExists(atPath: globalFileURL.path))
        #expect(FileManager.default.fileExists(atPath: botFileURL.path))
        #expect(try String(contentsOf: globalFileURL, encoding: .utf8).contains("UK currency (GBP)"))

        // Simulate user editing the plain .md file directly on disk
        try "## Preferences\n- Concise bullet summaries\n- Prefers morning digests".write(
            to: globalFileURL,
            atomically: true,
            encoding: .utf8
        )

        let loaded = store.loadAllDocuments()
        #expect(loaded.count == 2)
        let loadedGlobal = loaded.first(where: { $0.id == globalMem.id })
        #expect(loadedGlobal?.markdown.contains("Prefers morning digests") == true)

        // Delete removes file and index entry
        store.deleteDocument(id: botOrders.id)
        #expect(!FileManager.default.fileExists(atPath: botFileURL.path))
        #expect(store.loadAllDocuments().count == 1)
    }

    @Test("MemoryConsolidator builds dreaming prompt and merges Markdown without duplicates")
    func memoryConsolidatorDreamingAndMerge() {
        let prompt = MemoryConsolidator.buildDreamingPrompt(
            botName: "Finance Bot",
            existingMemory: "## Bills\n- Council tax is due on the 1st",
            existingStandingOrders: "- Never send emails without approval",
            recentTranscripts: "User: Octopus Energy direct debit moved to the 15th."
        )
        #expect(prompt.contains("Finance Bot"))
        #expect(prompt.contains("Council tax is due on the 1st"))
        #expect(prompt.contains("Never send emails without approval"))
        #expect(prompt.contains("Octopus Energy direct debit"))
        #expect(prompt.contains("Do NOT invent"))

        let existing = """
        ## Preferences
        - Prefers GBP formatting
        - Timezone is Europe/London
        """
        let proposed = """
        ```markdown
        ## Preferences
        - prefers gbp formatting
        - Likes 08:00 AM daily digests

        ## VIP Contacts
        - Alice (Accountant)
        ```
        """
        let merged = MemoryConsolidator.mergeConsolidatedMarkdown(existing: existing, proposed: proposed)
        #expect(!merged.contains("```"))
        #expect(merged.contains("- Prefers GBP formatting"))
        #expect(merged.contains("- Timezone is Europe/London"))
        #expect(merged.contains("- Likes 08:00 AM daily digests"))
        #expect(merged.contains("## VIP Contacts"))
        #expect(merged.contains("- Alice (Accountant)"))
        // Ensure no case-insensitive duplicate of GBP formatting
        let gbpOccurrences = merged.lowercased().components(separatedBy: "prefers gbp formatting").count - 1
        #expect(gbpOccurrences == 1)
    }

    // MARK: - 3. TurnContextBuilder & AgentTodoStore

    @Test("AgentTodoStore persists todos and TurnContextBuilder formats bounded context block")
    func todoStoreAndTurnContextAddendum() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-agent-todos-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AgentTodoStore(directory: tempDir)
        let botID = UUID()
        let todos = [
            AgentTodoItem(botID: botID, title: "Low priority cleanup", priority: .low, isCompleted: false),
            AgentTodoItem(botID: botID, title: "Top up Bills pot", notes: "Shortfall £120", priority: .high, isCompleted: false),
            AgentTodoItem(botID: botID, title: "Already done", priority: .high, isCompleted: true)
        ]

        try store.saveTodos(todos)
        let loaded = store.loadTodos()
        #expect(loaded.count == 3)

        let fixedDate = Date(timeIntervalSince1970: 1_776_000_000)
        let nyTZ = TimeZone(identifier: "America/New_York")!
        let addendum = TurnContextBuilder.buildTurnAddendum(
            now: fixedDate,
            timeZone: nyTZ,
            globalStandingOrders: "Be concise and accurate.",
            globalMemory: String(repeating: "- Durable fact line.\n", count: 30),
            botStandingOrders: "Check Bills pot first.",
            botMemory: "- Rent leaves on the 1st.",
            openTodos: loaded,
            maxMemoryChars: 300
        )

        #expect(addendum.contains("America/New_York"))
        #expect(addendum.contains("Europe/London"))
        #expect(addendum.contains("Be concise and accurate."))
        #expect(addendum.contains("Check Bills pot first."))
        #expect(addendum.contains("[memory truncated]"))
        #expect(addendum.contains("[HIGH] Top up Bills pot"))
        #expect(addendum.contains("[LOW] Low priority cleanup"))
        #expect(!addendum.contains("Already done"))

        // High priority item appears before low priority item
        let highIdx = try #require(addendum.range(of: "Top up Bills pot")?.lowerBound)
        let lowIdx = try #require(addendum.range(of: "Low priority cleanup")?.lowerBound)
        #expect(highIdx < lowIdx)
    }

    @Test("TurnContextBuilder.extractActionItems parses open checklist items and skips code blocks & completed items")
    func extractActionItemsFromMarkdown() {
        let botID = UUID()
        let convID = UUID()
        let reply = """
        Here is your action plan:

        - [ ] [high] Transfer £250 to Bills pot (due: 2026-05-01)
        - [ ] Reply to Alice about VAT invoice
        - [x] Check Starling connection
        * [ ] [low] Archive old receipts
        - [ ] reply to alice about vat invoice

        ```markdown
        - [ ] Ignored item inside code fence
        ```
        """

        let items = TurnContextBuilder.extractActionItems(
            from: reply,
            botID: botID,
            sourceConversationID: convID
        )

        #expect(items.count == 3)
        #expect(items[0].title == "Transfer £250 to Bills pot")
        #expect(items[0].priority == .high)
        #expect(items[0].dueDate != nil)
        #expect(items[0].botID == botID)
        #expect(items[0].sourceConversationID == convID)
        #expect(items[1].title == "Reply to Alice about VAT invoice")
        #expect(items[1].priority == .medium)
        #expect(items[2].title == "Archive old receipts")
        #expect(items[2].priority == .low)
    }

    // MARK: - 4. ResearchSubagent

    @Test("ResearchSubagent virtual tool schema and strict read-only tool filter")
    func researchSubagentSchemaAndFiltering() {
        let virtual = ResearchSubagent.virtualMCPTool()
        #expect(virtual.serverName == ResearchSubagent.virtualServerName)
        #expect(virtual.name == ResearchSubagent.virtualToolName)
        let props = virtual.inputSchema.objectValue?["properties"]?.objectValue
        #expect(props?["goal"] != nil)
        #expect(props?["focus"] != nil)
        #expect(props?["max_steps"] != nil)

        // Recursive subagent call MUST be blocked
        #expect(!ResearchSubagent.isReadOnlyTool(virtual))

        let schema = JSONValue.object(["type": .string("object"), "properties": .object([:])])

        // Allowed read-only tools
        let allowedTools = [
            MCPTool(serverName: "starling-banking", name: "get_pot_forecast", description: "", inputSchema: schema),
            MCPTool(serverName: "starling-banking", name: "get_daily_digest", description: "", inputSchema: schema),
            MCPTool(serverName: "starling-banking", name: "list_transactions", description: "", inputSchema: schema),
            MCPTool(serverName: "starling-banking", name: "check_starling_connection", description: "", inputSchema: schema),
            MCPTool(serverName: "gmail", name: "search_gmail_messages", description: "", inputSchema: schema),
            MCPTool(serverName: "gmail", name: "get_gmail_message", description: "", inputSchema: schema),
            MCPTool(serverName: "gmail", name: "get_gmail_thread", description: "", inputSchema: schema),
            MCPTool(serverName: "gmail", name: "list_gmail_labels", description: "", inputSchema: schema),
            MCPTool(serverName: "gmail", name: "check_gmail_connection", description: "", inputSchema: schema)
        ]
        for tool in allowedTools {
            #expect(ResearchSubagent.isReadOnlyTool(tool), "Expected read-only tool \(tool.name) to be allowed")
        }

        // Blocked mutating / writing / sending / recursive tools
        let blockedTools = [
            MCPTool(serverName: "gmail", name: "create_gmail_draft", description: "", inputSchema: schema),
            MCPTool(serverName: "gmail", name: "send_gmail_message", description: "", inputSchema: schema),
            MCPTool(serverName: "gmail", name: "modify_gmail_labels", description: "", inputSchema: schema),
            MCPTool(serverName: "starling-banking", name: "manage_bill_rules", description: "", inputSchema: schema),
            MCPTool(serverName: "fs", name: "write_file", description: "", inputSchema: schema),
            MCPTool(serverName: "fs", name: "delete_file", description: "", inputSchema: schema),
            MCPTool(serverName: "bank", name: "transfer_funds", description: "", inputSchema: schema),
            MCPTool(serverName: "custom", name: "run_shell_command", description: "", inputSchema: schema)
        ]
        for tool in blockedTools {
            #expect(!ResearchSubagent.isReadOnlyTool(tool), "Expected mutating tool \(tool.name) to be blocked")
        }
    }

    // MARK: - 5. ToolPermissionEngine

    @Test("ToolPermissionEngine default rules enforce safety across interactive, scheduled, and remoteRelay contexts")
    func permissionEngineDefaultRulesAcrossContexts() {
        let rules = ToolPermissionEngine.defaultRules()

        // send_gmail_message & modify_gmail_labels denied in scheduled & remoteRelay, ask in interactive
        #expect(
            ToolPermissionEngine.evaluate(
                serverName: "gmail",
                toolName: "send_gmail_message",
                argumentsJSON: #"{"to":"alice@example.com"}"#,
                context: .scheduled,
                rules: rules
            ).action == .deny
        )
        #expect(
            ToolPermissionEngine.evaluate(
                serverName: "gmail",
                toolName: "send_gmail_message",
                argumentsJSON: #"{"to":"alice@example.com"}"#,
                context: .remoteRelay,
                rules: rules
            ).action == .deny
        )
        #expect(
            ToolPermissionEngine.evaluate(
                serverName: "gmail",
                toolName: "send_gmail_message",
                argumentsJSON: #"{"to":"alice@example.com"}"#,
                context: .interactive,
                rules: rules
            ).action == .ask
        )
        #expect(
            ToolPermissionEngine.evaluate(
                serverName: "gmail",
                toolName: "modify_gmail_labels",
                argumentsJSON: "{}",
                context: .scheduled,
                rules: rules
            ).action == .deny
        )

        // create_gmail_draft asks interactively, denies in unattended relay/scheduled
        #expect(
            ToolPermissionEngine.evaluate(
                serverName: "gmail",
                toolName: "create_gmail_draft",
                argumentsJSON: "{}",
                context: .interactive,
                rules: rules
            ).action == .ask
        )
        #expect(
            ToolPermissionEngine.evaluate(
                serverName: "gmail",
                toolName: "create_gmail_draft",
                argumentsJSON: "{}",
                context: .remoteRelay,
                rules: rules
            ).action == .deny
        )

        // Read-only Starling & Gmail tools allowed across all contexts
        for ctx in ToolExecutionContext.allCases {
            #expect(
                ToolPermissionEngine.evaluate(
                    serverName: "starling-banking",
                    toolName: "get_pot_forecast",
                    argumentsJSON: "{}",
                    context: ctx,
                    rules: rules
                ).action == .allow
            )
            #expect(
                ToolPermissionEngine.evaluate(
                    serverName: "gmail",
                    toolName: "search_gmail_messages",
                    argumentsJSON: #"{"query":"bills"}"#,
                    context: ctx,
                    rules: rules
                ).action == .allow
            )
        }
    }

    @Test("ToolPermissionEngine evaluates globs, argumentRegex, disabled rules, precedence, and fallbacks")
    func permissionEngineCustomRulesGlobAndRegex() {
        let disabledAllow = ToolPermissionRule(
            name: "Disabled wildcard allow",
            isEnabled: false,
            serverPattern: "*",
            toolPattern: "*",
            action: .allow
        )
        let allowInternalEmail = ToolPermissionRule(
            name: "Allow internal company email sends",
            isEnabled: true,
            serverPattern: "gmail*",
            toolPattern: "send_*",
            argumentRegex: #"@mycompany\.com"#,
            contexts: [.interactive, .remoteRelay],
            action: .allow
        )
        let denyExternalEmail = ToolPermissionRule(
            name: "Deny external sends",
            isEnabled: true,
            serverPattern: "gmail?",
            toolPattern: "send_*",
            argumentRegex: nil,
            contexts: [],
            action: .deny
        )
        let invalidRegexRule = ToolPermissionRule(
            name: "Broken regex should never crash",
            isEnabled: true,
            serverPattern: "*",
            toolPattern: "custom_*",
            argumentRegex: "[unclosed(",
            contexts: [],
            action: .allow
        )

        let rules = [disabledAllow, allowInternalEmail, denyExternalEmail, invalidRegexRule]

        // Matches internal regex (case-insensitive)
        let internalEval = ToolPermissionEngine.evaluate(
            serverName: "gmail-primary",
            toolName: "send_gmail_message",
            argumentsJSON: #"{"to":"finance@MYCOMPANY.COM"}"#,
            context: .remoteRelay,
            rules: rules
        )
        #expect(internalEval.action == .allow)
        #expect(internalEval.matchedRule?.id == allowInternalEmail.id)

        // External recipient falls through to denyExternalEmail ("gmail?" matches "gmail1")
        let externalEval = ToolPermissionEngine.evaluate(
            serverName: "gmail1",
            toolName: "send_gmail_message",
            argumentsJSON: #"{"to":"stranger@outside.org"}"#,
            context: .interactive,
            rules: rules
        )
        #expect(externalEval.action == .deny)
        #expect(externalEval.matchedRule?.id == denyExternalEmail.id)

        // Invalid regex rule fails safely without matching -> context fallback applies
        let fallbackInteractive = ToolPermissionEngine.evaluate(
            serverName: "other",
            toolName: "custom_action",
            argumentsJSON: "{}",
            context: .interactive,
            rules: rules
        )
        #expect(fallbackInteractive.action == .ask)
        #expect(fallbackInteractive.matchedRule == nil)

        let fallbackScheduled = ToolPermissionEngine.evaluate(
            serverName: "other",
            toolName: "custom_action",
            argumentsJSON: "{}",
            context: .scheduled,
            rules: rules
        )
        #expect(fallbackScheduled.action == .deny)
        #expect(fallbackScheduled.matchedRule == nil)
    }
}
