import Foundation
import EmeraldLLM
import EmeraldMCP

/// Distilled report returned by an isolated read-only research subagent run.
public struct ResearchSubagentReport: Equatable, Hashable, Codable, Sendable {
    public var summary: String
    public var toolCallsExecuted: Int
    public var iterationsUsed: Int
    public var modelUsed: String

    public init(
        summary: String,
        toolCallsExecuted: Int,
        iterationsUsed: Int,
        modelUsed: String
    ) {
        self.summary = summary
        self.toolCallsExecuted = toolCallsExecuted
        self.iterationsUsed = iterationsUsed
        self.modelUsed = modelUsed
    }
}

/// Scoped read-only research subagent that gathers and distills facts from read-only MCP tools
/// in an isolated loop so raw data dumps never pollute the primary conversation context.
public enum ResearchSubagent {
    public static let virtualServerName = "emerald-agent"
    public static let virtualToolName = "research_subagent"

    /// Virtual MCP tool definition exposed to the primary LLM so it can delegate read-only research.
    public static func virtualMCPTool() -> MCPTool {
        MCPTool(
            serverName: virtualServerName,
            name: virtualToolName,
            description: "Delegate a scoped, read-only multi-step research task to an isolated subagent. It can inspect read-only Starling, Gmail, and lookup tools and returns a concise distilled report without polluting the main chat context.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "goal": .object([
                        "type": .string("string"),
                        "description": .string("Clear research question or objective to investigate using read-only tools.")
                    ]),
                    "focus": .object([
                        "type": .string("string"),
                        "description": .string("Optional specific entities, accounts, date range, or constraints to focus on.")
                    ]),
                    "max_steps": .object([
                        "type": .string("integer"),
                        "description": .string("Optional maximum number of tool iterations (1-6, default 4).")
                    ])
                ]),
                "required": .array([.string("goal")])
            ])
        )
    }

    /// Strictly allows read-only Starling/Gmail/lookup tools; blocks drafts, sending, modifying,
    /// deleting, writing, managing/mutating tools, and recursive subagent calls.
    public static func isReadOnlyTool(_ tool: MCPTool) -> Bool {
        let serverLower = tool.serverName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nameLower = tool.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        guard !nameLower.isEmpty else { return false }

        // Block recursive subagent invocations.
        if serverLower == virtualServerName || nameLower == virtualToolName || nameLower.contains("subagent") {
            return false
        }

        // Tokenize on underscores, hyphens, dots, and whitespace.
        let tokens = nameLower
            .split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." || $0 == " " })
            .map(String.init)
        let tokenSet = Set(tokens)

        // Strict deny list of mutating, sending, or side-effecting verbs.
        let forbiddenTokens: Set<String> = [
            "send", "draft", "create", "modify", "update", "delete", "remove",
            "write", "edit", "put", "post", "patch", "manage", "set", "add",
            "transfer", "pay", "execute", "exec", "run", "shell", "bash",
            "trash", "archive", "purge", "revoke", "cancel", "approve",
            "submit", "publish", "upsert", "insert", "append", "mutate", "move"
        ]
        if !tokenSet.isDisjoint(with: forbiddenTokens) {
            return false
        }

        // Fail-closed allow list of read-only prefixes / exact tool names.
        let allowedFirstTokens: Set<String> = [
            "get", "list", "search", "find", "read", "fetch", "check",
            "lookup", "query", "inspect", "describe", "show", "view",
            "count", "status", "health", "ping", "forecast", "digest"
        ]
        if let first = tokens.first, allowedFirstTokens.contains(first) {
            return true
        }

        return false
    }

    /// Runs an isolated read-only sub-loop with capped iterations and trimmed tool outputs,
    /// returning a clean distilled summary for the calling conversation.
    public static func run(
        goal: String,
        focus: String?,
        router: LLMRouter,
        profile: EndpointProfile,
        apiKey: String,
        model: String,
        availableTools: [MCPTool],
        maxIterations: Int = 4,
        executeTool: @escaping @Sendable (MCPTool, String) async throws -> String
    ) async throws -> ResearchSubagentReport {
        let readOnlyTools = availableTools.filter { isReadOnlyTool($0) }
        let toolsByQualifiedName = Dictionary(uniqueKeysWithValues: readOnlyTools.map { ($0.qualifiedName, $0) })
        let toolsByBareName = Dictionary(readOnlyTools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        let cappedIterations = min(max(1, maxIterations), 8)
        let subagentSessionID = "subagent-\(UUID().uuidString)"
        let systemPrompt = buildSubagentSystemPrompt(maxIterations: cappedIterations, toolCount: readOnlyTools.count)

        var userPrompt = "Research Goal:\n\(goal.trimmingCharacters(in: .whitespacesAndNewlines))"
        if let focusText = focus?.trimmingCharacters(in: .whitespacesAndNewlines), !focusText.isEmpty {
            userPrompt += "\n\nFocus / Constraints:\n\(focusText)"
        }

        var messages: [ChatMessage] = [
            ChatMessage(role: .user, content: userPrompt)
        ]

        var totalToolCalls = 0
        var iterationsUsed = 0
        var lastAssistantText = ""
        var collectedToolNotes: [String] = []

        let generation = GenerationParameters(
            temperature: 0.2,
            topP: 0.9,
            maxTokens: 1200,
            maxToolIterations: cappedIterations
        )

        for iteration in 1...cappedIterations {
            try Task.checkCancellation()
            iterationsUsed = iteration

            let (content, toolCalls) = try await runSingleModelStep(
                router: router,
                profile: profile,
                apiKey: apiKey,
                model: model,
                systemPrompt: systemPrompt,
                messages: messages,
                tools: readOnlyTools,
                generation: generation,
                sessionID: subagentSessionID
            )

            let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedContent.isEmpty {
                lastAssistantText = trimmedContent
            }

            if toolCalls.isEmpty {
                let finalSummary = trimmedContent.isEmpty
                    ? fallbackSummary(goal: goal, toolNotes: collectedToolNotes)
                    : trimmedContent
                return ResearchSubagentReport(
                    summary: finalSummary,
                    toolCallsExecuted: totalToolCalls,
                    iterationsUsed: iterationsUsed,
                    modelUsed: model
                )
            }

            let callRecords = toolCalls.map { tc -> ToolCallRecord in
                let matched = resolveTool(named: tc.name, byQualified: toolsByQualifiedName, byBare: toolsByBareName)
                return ToolCallRecord(
                    id: tc.id,
                    qualifiedName: matched?.qualifiedName ?? tc.name,
                    serverName: matched?.serverName ?? "unknown",
                    toolName: matched?.name ?? tc.name,
                    argumentsJSON: tc.arguments.isEmpty ? "{}" : tc.arguments,
                    status: matched == nil ? .denied : .running
                )
            }

            messages.append(ChatMessage(
                role: .assistant,
                content: content,
                toolCalls: callRecords
            ))

            for tc in toolCalls {
                try Task.checkCancellation()
                guard let tool = resolveTool(named: tc.name, byQualified: toolsByQualifiedName, byBare: toolsByBareName) else {
                    let deniedMsg = "Error: Tool '\(tc.name)' is not permitted in the read-only research subagent."
                    messages.append(ChatMessage(
                        role: .tool,
                        content: deniedMsg,
                        toolCallID: tc.id,
                        toolName: tc.name
                    ))
                    continue
                }

                let args = tc.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : tc.arguments
                let rawOutput: String
                do {
                    rawOutput = try await executeTool(tool, args)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    rawOutput = "Tool execution error: \(error.localizedDescription)"
                }

                totalToolCalls += 1
                let trimmedOutput = ContextCompactor.trimToolOutput(rawOutput, maxChars: 3000)
                collectedToolNotes.append("[\(tool.name)] \(ContextCompactor.trimToolOutput(rawOutput, maxChars: 400))")

                messages.append(ChatMessage(
                    role: .tool,
                    content: trimmedOutput,
                    toolCallID: tc.id,
                    toolName: tool.qualifiedName
                ))
            }
        }

        // Iteration cap reached after executing tools — ask the model for a final tool-free synthesis.
        messages.append(ChatMessage(
            role: .user,
            content: "Tool budget reached. Synthesize all verified findings gathered above into a concise Markdown report answering the original goal."
        ))

        if let (synthesisText, _) = try? await runSingleModelStep(
            router: router,
            profile: profile,
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            messages: messages,
            tools: [],
            generation: generation,
            sessionID: subagentSessionID
        ) {
            let clean = synthesisText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                return ResearchSubagentReport(
                    summary: clean,
                    toolCallsExecuted: totalToolCalls,
                    iterationsUsed: iterationsUsed,
                    modelUsed: model
                )
            }
        }

        let fallback = lastAssistantText.isEmpty
            ? fallbackSummary(goal: goal, toolNotes: collectedToolNotes)
            : lastAssistantText

        return ResearchSubagentReport(
            summary: fallback,
            toolCallsExecuted: totalToolCalls,
            iterationsUsed: iterationsUsed,
            modelUsed: model
        )
    }

    // MARK: - Private Helpers

    private static func resolveTool(
        named rawName: String,
        byQualified: [String: MCPTool],
        byBare: [String: MCPTool]
    ) -> MCPTool? {
        if let exact = byQualified[rawName] {
            return exact
        }
        return byBare[rawName]
    }

    private static func runSingleModelStep(
        router: LLMRouter,
        profile: EndpointProfile,
        apiKey: String,
        model: String,
        systemPrompt: String,
        messages: [ChatMessage],
        tools: [MCPTool],
        generation: GenerationParameters,
        sessionID: String
    ) async throws -> (String, [StreamedToolCall]) {
        let stream = router.streamHTTPCompletion(
            profile: profile,
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            messages: messages,
            tools: tools,
            generation: generation,
            sessionID: sessionID
        )

        var content = ""
        var finalToolCalls: [StreamedToolCall] = []

        for try await event in stream {
            switch event {
            case .contentDelta(let delta):
                content += delta
            case .toolCallsUpdated(let calls):
                finalToolCalls = calls
            case .finished(_, let calls, _):
                if !calls.isEmpty {
                    finalToolCalls = calls
                }
            case .reasoningDelta, .metricsUpdated:
                break
            }
        }

        return (content, finalToolCalls)
    }

    private static func buildSubagentSystemPrompt(maxIterations: Int, toolCount: Int) -> String {
        """
        You are Emerald's isolated read-only research subagent.
        Your job is to gather facts using the \(toolCount) read-only tools available (within at most \(maxIterations) steps) and return a concise, verified Markdown summary.

        Rules:
        - Call only read-only lookup tools needed to answer the goal.
        - Never dump raw JSON payloads back to the caller; distill exact figures, dates, account/pot names, email subjects, and key takeaways.
        - Explicitly note any gaps or missing information instead of guessing.
        """
    }

    private static func fallbackSummary(goal: String, toolNotes: [String]) -> String {
        if toolNotes.isEmpty {
            return "Research subagent completed for '\(goal)' with no additional tool findings."
        }
        let bullets = toolNotes.prefix(6).map { "- \($0)" }.joined(separator: "\n")
        return "Distilled tool findings for '\(goal)':\n\(bullets)"
    }
}
