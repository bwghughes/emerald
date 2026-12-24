import SwiftUI
import AppKit
import EmeraldCore

private enum AgentBrainSection: String, CaseIterable, Identifiable {
    case memory = "Memory & Orders"
    case todos = "Action Todos"
    case compaction = "Context & Subagent"
    case permissions = "Tool Rules"

    var id: String { rawValue }
}

struct AgentBrainSettingsView: View {
    @Environment(AppState.self) private var appState

    @State private var activeSection: AgentBrainSection = .memory

    // Memory editor state
    @State private var selectedBotID: UUID? = nil
    @State private var selectedMemoryKind: MemoryDocumentKind = .standingOrders
    @State private var memoryDraft: String = ""
    @State private var isConsolidating: Bool = false
    @State private var consolidationMessage: String?
    @State private var consolidationIsError: Bool = false

    // Todo state
    @State private var newTodoTitle: String = ""
    @State private var newTodoPriority: AgentTodoPriority = .medium
    @State private var newTodoBotID: UUID? = nil
    @State private var showCompletedTodos: Bool = false

    // Permission rule sheet state
    @State private var editingRule: ToolPermissionRule? = nil
    @State private var isAddingRule: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $activeSection) {
                ForEach(AgentBrainSection.allCases) { sec in
                    Text(sec.rawValue).tag(sec)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            switch activeSection {
            case .memory:
                memoryEditorView
            case .todos:
                todosManagerView
            case .compaction:
                compactionAndSubagentView
            case .permissions:
                permissionRulesView
            }
        }
        .onAppear { loadMemoryDraft() }
        .onChange(of: selectedBotID) { _, _ in loadMemoryDraft() }
        .onChange(of: selectedMemoryKind) { _, _ in loadMemoryDraft() }
        .sheet(isPresented: $isAddingRule) {
            ToolPermissionRuleEditorSheet(
                rule: ToolPermissionRule(
                    name: "Custom Rule",
                    isEnabled: true,
                    serverPattern: "*",
                    toolPattern: "*",
                    argumentRegex: nil,
                    contexts: [.interactive, .scheduled, .remoteRelay],
                    action: .ask
                ),
                isNew: true
            ) { saved in
                appState.settings.toolPermissionRules.insert(saved, at: 0)
                appState.saveSettings()
            }
        }
        .sheet(item: $editingRule) { rule in
            ToolPermissionRuleEditorSheet(rule: rule, isNew: false) { saved in
                if let idx = appState.settings.toolPermissionRules.firstIndex(where: { $0.id == saved.id }) {
                    appState.settings.toolPermissionRules[idx] = saved
                    appState.saveSettings()
                }
            }
        }
    }

    // MARK: - 1. Plain-Markdown Memory & Standing Orders

    private var memoryEditorView: some View {
        Form {
            Section("Scope & Document") {
                Picker("Scope", selection: $selectedBotID) {
                    Text("Global (All Bots)").tag(UUID?.none)
                    ForEach(appState.settings.bots) { bot in
                        Text(bot.name).tag(UUID?.some(bot.id))
                    }
                }

                Picker("Document", selection: $selectedMemoryKind) {
                    Text("Standing Orders (Always Followed)").tag(MemoryDocumentKind.standingOrders)
                    Text("Distilled Memory (Durable Facts)").tag(MemoryDocumentKind.memory)
                }
                .pickerStyle(.segmented)
            }

            Section("Plain-Markdown Content (Synced via Cloudflare)") {
                TextEditor(text: $memoryDraft)
                    .font(.callout.monospaced())
                    .frame(minHeight: 190)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 10) {
                    Button("Save Markdown") {
                        var doc = appState.memoryDocument(botID: selectedBotID, kind: selectedMemoryKind)
                        doc.markdown = memoryDraft
                        appState.upsertMemoryDocument(doc)
                        consolidationIsError = false
                        consolidationMessage = "Saved '\(doc.title)'."
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)

                    Button("Clear", role: .destructive) {
                        let docID = AppState.memoryDocumentID(botID: selectedBotID, kind: selectedMemoryKind)
                        appState.deleteMemoryDocument(id: docID)
                        memoryDraft = ""
                    }

                    Spacer()

                    Button {
                        runConsolidation()
                    } label: {
                        if isConsolidating {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Run Dreaming Now", systemImage: "moon.stars.fill")
                        }
                    }
                    .disabled(isConsolidating)
                }

                if let msg = consolidationMessage {
                    Label(msg, systemImage: consolidationIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(consolidationIsError ? .red : Color.emeraldAccent)
                }
            }

            Section("Nightly Consolidation Schedule") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automate Nightly Memory Consolidation (02:00 AM)")
                            .font(.callout.weight(.medium))
                        Text("Runs locally on minillm to distill recent chats into durable Markdown memory.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add 02:00 Schedule") {
                        _ = appState.addPresetScheduledTask(.nightlyMemoryConsolidation)
                        consolidationIsError = false
                        consolidationMessage = "Added Nightly Memory Consolidation schedule (02:00 AM daily)."
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 2. Action Todos

    private var todosManagerView: some View {
        let filteredTodos = appState.agentTodos.filter { showCompletedTodos ? true : !$0.isCompleted }

        return Form {
            Section("Add Action Item") {
                HStack(spacing: 8) {
                    TextField("New action item (synced across Mac & iPhone)...", text: $newTodoTitle)
                        .textFieldStyle(.roundedBorder)

                    Picker("", selection: $newTodoPriority) {
                        Text("High").tag(AgentTodoPriority.high)
                        Text("Medium").tag(AgentTodoPriority.medium)
                        Text("Low").tag(AgentTodoPriority.low)
                    }
                    .labelsHidden()
                    .frame(width: 90)

                    Picker("", selection: $newTodoBotID) {
                        Text("Global").tag(UUID?.none)
                        ForEach(appState.settings.bots) { bot in
                            Text(bot.name).tag(UUID?.some(bot.id))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)

                    Button("Add") {
                        addTodo()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section {
                Toggle("Show completed items", isOn: $showCompletedTodos)

                if filteredTodos.isEmpty {
                    Text(showCompletedTodos ? "No action items yet." : "All caught up — no open action items.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredTodos) { todo in
                        HStack(spacing: 10) {
                            Button {
                                appState.toggleTodoCompleted(id: todo.id)
                            } label: {
                                Image(systemName: todo.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(todo.isCompleted ? Color.emeraldAccent : .secondary)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(todo.title)
                                    .font(.callout)
                                    .strikethrough(todo.isCompleted)
                                    .foregroundStyle(todo.isCompleted ? .secondary : .primary)
                                HStack(spacing: 6) {
                                    Text(todo.priority.rawValue.capitalized)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(priorityColor(todo.priority))
                                    if let bid = todo.botID,
                                       let bot = appState.settings.bots.first(where: { $0.id == bid }) {
                                        Text("· \(bot.name)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            Spacer()

                            Button(role: .destructive) {
                                appState.deleteTodo(id: todo.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("Synced Todos (\(appState.agentTodos.filter { !$0.isCompleted }.count) open)")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 3. Context Compaction & Read-Only Research Subagent

    private var compactionAndSubagentView: some View {
        Form {
            Section("Context-Window Compaction") {
                Toggle("Automatically compact long conversations before hitting context limit", isOn: Binding(
                    get: { appState.settings.contextBudget.autoCompactEnabled },
                    set: {
                        appState.settings.contextBudget.autoCompactEnabled = $0
                        appState.saveSettings()
                    }
                ))

                HStack {
                    Text("Trigger compaction at")
                    Spacer()
                    Slider(value: Binding(
                        get: { appState.settings.contextBudget.compactTriggerRatio },
                        set: {
                            appState.settings.contextBudget.compactTriggerRatio = $0
                            appState.saveSettings()
                        }
                    ), in: 0.45...0.92, step: 0.05)
                    .frame(width: 180)
                    Text("\(Int(appState.settings.contextBudget.compactTriggerRatio * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }

                Stepper(
                    "Keep recent messages verbatim: \(appState.settings.contextBudget.keepRecentMessages)",
                    value: Binding(
                        get: { appState.settings.contextBudget.keepRecentMessages },
                        set: {
                            appState.settings.contextBudget.keepRecentMessages = $0
                            appState.saveSettings()
                        }
                    ),
                    in: 4...24,
                    step: 2
                )

                Stepper(
                    "Max MCP tool output chars: \(appState.settings.contextBudget.maxToolResultChars)",
                    value: Binding(
                        get: { appState.settings.contextBudget.maxToolResultChars },
                        set: {
                            appState.settings.contextBudget.maxToolResultChars = $0
                            appState.saveSettings()
                        }
                    ),
                    in: 1000...16000,
                    step: 500
                )

                Stepper(
                    "Fallback context window: \(appState.settings.contextBudget.defaultContextWindowTokens) tokens",
                    value: Binding(
                        get: { appState.settings.contextBudget.defaultContextWindowTokens },
                        set: {
                            appState.settings.contextBudget.defaultContextWindowTokens = $0
                            appState.saveSettings()
                        }
                    ),
                    in: 8192...131072,
                    step: 8192
                )
            }

            Section("Scoped Read-Only Research Subagent") {
                Toggle("Expose `research_subagent` tool to bots with MCP tools", isOn: Binding(
                    get: { appState.settings.enableResearchSubagent },
                    set: {
                        appState.settings.enableResearchSubagent = $0
                        appState.saveSettings()
                    }
                ))

                Text("Allows the assistant to delegate multi-step read-only lookups (Starling pots, Gmail search) to an isolated sub-loop that returns a distilled summary without filling the main chat with raw JSON dumps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 4. Declarative Tool Permission Rules

    private var permissionRulesView: some View {
        Form {
            Section {
                HStack {
                    Button {
                        isAddingRule = true
                    } label: {
                        Label("Add Rule", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)

                    Spacer()

                    Button("Reset to Defaults") {
                        appState.settings.toolPermissionRules = ToolPermissionEngine.defaultRules()
                        appState.saveSettings()
                    }
                }

                ForEach(appState.settings.toolPermissionRules) { rule in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { rule.isEnabled },
                            set: { enabled in
                                if let idx = appState.settings.toolPermissionRules.firstIndex(where: { $0.id == rule.id }) {
                                    appState.settings.toolPermissionRules[idx].isEnabled = enabled
                                    appState.saveSettings()
                                }
                            }
                        ))
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(rule.name)
                                    .font(.callout.weight(.medium))
                                Text(rule.action.rawValue.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(actionColor(rule.action).opacity(0.16))
                                    .foregroundStyle(actionColor(rule.action))
                                    .clipShape(Capsule())
                            }
                            HStack(spacing: 6) {
                                Text("\(rule.serverPattern) / \(rule.toolPattern)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                if let regex = rule.argumentRegex, !regex.isEmpty {
                                    Text("regex: \(regex)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.orange)
                                }
                            }
                            let ctxLabels = rule.contexts.isEmpty
                                ? "All contexts"
                                : rule.contexts.map(\.rawValue).joined(separator: ", ")
                            Text("Contexts: \(ctxLabels)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        Spacer()

                        Button("Edit") {
                            editingRule = rule
                        }
                        .controlSize(.small)

                        Button(role: .destructive) {
                            appState.settings.toolPermissionRules.removeAll { $0.id == rule.id }
                            appState.saveSettings()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 3)
                }
            } header: {
                Text("Rule Evaluation Order (First Matching Enabled Rule Wins)")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private func loadMemoryDraft() {
        memoryDraft = appState.memoryDocument(botID: selectedBotID, kind: selectedMemoryKind).markdown
    }

    private func runConsolidation() {
        isConsolidating = true
        consolidationMessage = nil
        Task {
            let result = await appState.runMemoryConsolidationNow(for: selectedBotID)
            isConsolidating = false
            switch result {
            case .success(let msg):
                consolidationIsError = false
                consolidationMessage = msg
                if selectedMemoryKind == .memory {
                    loadMemoryDraft()
                }
            case .failure(let err):
                consolidationIsError = true
                consolidationMessage = err.localizedDescription
            }
        }
    }

    private func addTodo() {
        let trimmed = newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appState.upsertTodo(AgentTodoItem(
            botID: newTodoBotID,
            title: trimmed,
            notes: "",
            priority: newTodoPriority,
            isCompleted: false
        ))
        newTodoTitle = ""
    }

    private func priorityColor(_ priority: AgentTodoPriority) -> Color {
        switch priority {
        case .high: return .red
        case .medium: return .orange
        case .low: return .secondary
        }
    }

    private func actionColor(_ action: ToolPermissionAction) -> Color {
        switch action {
        case .allow: return Color.emeraldAccent
        case .ask: return .orange
        case .deny: return .red
        }
    }
}

private struct ToolPermissionRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State var rule: ToolPermissionRule
    let isNew: Bool
    let onSave: (ToolPermissionRule) -> Void

    @State private var regexDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(isNew ? "New Tool Permission Rule" : "Edit Tool Permission Rule") {
                    TextField("Rule Name", text: $rule.name)
                    TextField("Server Pattern (* or glob)", text: $rule.serverPattern)
                        .font(.body.monospaced())
                    TextField("Tool Pattern (* or glob, e.g. search_*)", text: $rule.toolPattern)
                        .font(.body.monospaced())
                    TextField("Argument Regex (optional, e.g. @mycompany\\.com)", text: $regexDraft)
                        .font(.body.monospaced())

                    Picker("Action", selection: $rule.action) {
                        Text("Allow").tag(ToolPermissionAction.allow)
                        Text("Ask").tag(ToolPermissionAction.ask)
                        Text("Deny").tag(ToolPermissionAction.deny)
                    }
                    .pickerStyle(.segmented)
                }

                Section("Applies to Execution Contexts (empty = all)") {
                    ForEach(ToolExecutionContext.allCases) { ctx in
                        Toggle(ctx.rawValue, isOn: Binding(
                            get: { rule.contexts.contains(ctx) },
                            set: { on in
                                if on {
                                    if !rule.contexts.contains(ctx) { rule.contexts.append(ctx) }
                                } else {
                                    rule.contexts.removeAll { $0 == ctx }
                                }
                            }
                        ))
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save Rule") {
                    var copy = rule
                    let trimmedRegex = regexDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    copy.argumentRegex = trimmedRegex.isEmpty ? nil : trimmedRegex
                    onSave(copy)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
                .disabled(rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12)
        }
        .frame(width: 460, height: 420)
        .onAppear {
            regexDraft = rule.argumentRegex ?? ""
        }
    }
}
