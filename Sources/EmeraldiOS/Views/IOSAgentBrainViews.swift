import SwiftUI
import UIKit
import EmeraldCore
import EmeraldUI

// MARK: - 1. Memory & Standing Orders Settings View

struct IOSMemorySettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "brain.head.profile")
                        .foregroundStyle(Color.emeraldAccent)
                        .padding(.top, 2)
                    Text("Memory and Standing Orders are stored as plain Markdown and injected automatically into every turn. Edits sync to your Mac mini via Cloudflare D1.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Global (Applies to All Bots)") {
                memoryRow(bot: nil, kind: .standingOrders)
                memoryRow(bot: nil, kind: .memory)
            }

            ForEach(appState.settings.bots) { bot in
                Section {
                    memoryRow(bot: bot, kind: .standingOrders)
                    memoryRow(bot: bot, kind: .memory)
                } header: {
                    Label(bot.name, systemImage: bot.iconName)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Memory & Standing Orders")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func memoryRow(bot: BotConfig?, kind: MemoryDocumentKind) -> some View {
        let doc = appState.memoryDocument(botID: bot?.id, kind: kind)
        let persisted = appState.memoryDocuments.first(where: { $0.id == doc.id })
        let title = kind == .standingOrders ? "Standing Orders" : "Memory"
        let icon = kind == .standingOrders ? "list.bullet.clipboard" : "doc.text"
        let snippet: String = {
            let raw = doc.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                return kind == .standingOrders
                    ? "Tap to add persistent rules & preferences..."
                    : "Tap to add durable facts & notes..."
            }
            return raw.replacingOccurrences(of: "\n", with: " ")
        }()

        return NavigationLink {
            IOSMemoryDocumentEditorView(bot: bot, kind: kind)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(Color.emeraldAccent)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(title)
                            .font(.headline)
                        Spacer()
                        if let updated = persisted?.updatedAt {
                            Text(updated.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Text(snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct IOSMemoryDocumentEditorView: View {
    @Environment(AppState.self) private var appState
    let bot: BotConfig?
    let kind: MemoryDocumentKind

    @State private var markdown: String = ""
    @State private var didLoad = false
    @State private var savedBanner = false
    @State private var saveHaptic = 0
    @State private var isConsolidating = false
    @State private var consolidationFeedback: String?
    @State private var consolidationIsError = false

    private var resolvedDocument: MemoryDocument {
        appState.memoryDocument(botID: bot?.id, kind: kind)
    }

    private var isPersisted: Bool {
        let id = resolvedDocument.id
        return appState.memoryDocuments.contains(where: { $0.id == id })
    }

    private var documentTitle: String {
        resolvedDocument.title
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $markdown)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 260)
            } header: {
                Text("Plain Markdown")
            } footer: {
                if kind == .standingOrders {
                    Text("Standing Orders are explicit rules the assistant always follows (e.g. formatting preferences, payday reminders, VIP senders, escalation rules).")
                } else {
                    Text("Durable facts and context learned over time. You can edit directly at any time or let nightly consolidation distill recent conversations.")
                }
            }

            if kind == .memory {
                Section {
                    Button {
                        runConsolidation()
                    } label: {
                        HStack {
                            if isConsolidating {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Consolidating Memory...")
                            } else {
                                Label("Distill Recent Chats Now", systemImage: "sparkles")
                            }
                        }
                    }
                    .disabled(isConsolidating)

                    if let fb = consolidationFeedback {
                        Label(fb, systemImage: consolidationIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(consolidationIsError ? .red : Color.emeraldAccent)
                    }
                } footer: {
                    Text("Distills recent conversations into durable Markdown bullet points without overwriting your Standing Orders.")
                }
            }

            if savedBanner {
                Section {
                    Label("Saved & queued for Cloudflare Sync", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.emeraldAccent)
                }
            }

            if isPersisted {
                Section {
                    Button("Clear Document", role: .destructive) {
                        markdown = ""
                        appState.deleteMemoryDocument(id: resolvedDocument.id)
                    }
                }
            }
        }
        .navigationTitle(documentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saveDocument()
                }
                .fontWeight(.semibold)
                .sensoryFeedback(.success, trigger: saveHaptic)
            }
        }
        .onAppear {
            if !didLoad {
                markdown = resolvedDocument.markdown
                didLoad = true
            }
        }
    }

    private func saveDocument() {
        var doc = resolvedDocument
        doc.markdown = markdown
        doc.updatedAt = Date()
        appState.upsertMemoryDocument(doc)
        saveHaptic += 1
        savedBanner = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            savedBanner = false
        }
    }

    private func runConsolidation() {
        isConsolidating = true
        consolidationFeedback = nil
        Task {
            let result = await appState.runMemoryConsolidationNow(for: bot?.id)
            isConsolidating = false
            switch result {
            case .success:
                markdown = resolvedDocument.markdown
                consolidationFeedback = "Distilled recent conversations into Memory."
                consolidationIsError = false
                saveHaptic += 1
            case .failure(let error):
                consolidationFeedback = error.localizedDescription
                consolidationIsError = true
            }
        }
    }
}

// MARK: - 2. Agent Controls & Safety Settings View

struct IOSAgentControlsSettingsView: View {
    @Environment(AppState.self) private var appState

    @State private var showAddRuleSheet = false
    @State private var editingRule: ToolPermissionRule?

    var body: some View {
        Form {
            Section {
                Toggle("Auto-Compact Long Contexts", isOn: Binding(
                    get: { appState.settings.contextBudget.autoCompactEnabled },
                    set: {
                        appState.settings.contextBudget.autoCompactEnabled = $0
                        appState.saveSettings()
                    }
                ))

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Compaction Trigger")
                        Spacer()
                        Text("\(Int(appState.settings.contextBudget.compactTriggerRatio * 100))% of window")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { appState.settings.contextBudget.compactTriggerRatio },
                            set: {
                                appState.settings.contextBudget.compactTriggerRatio = $0
                                appState.saveSettings()
                            }
                        ),
                        in: 0.45...0.95,
                        step: 0.05
                    )
                }
                .disabled(!appState.settings.contextBudget.autoCompactEnabled)

                Stepper(
                    "Keep Recent Messages: \(appState.settings.contextBudget.keepRecentMessages)",
                    value: Binding(
                        get: { appState.settings.contextBudget.keepRecentMessages },
                        set: {
                            appState.settings.contextBudget.keepRecentMessages = $0
                            appState.saveSettings()
                        }
                    ),
                    in: 2...30
                )

                Stepper(
                    "Max Tool Result Chars: \(appState.settings.contextBudget.maxToolResultChars)",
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
            } header: {
                Text("Context-Window Compaction")
            } footer: {
                Text("Uses your live minillm context window when online and summarizes older turns while trimming verbose MCP tool output.")
            }

            Section {
                Toggle("Enable Read-Only Research Subagent", isOn: Binding(
                    get: { appState.settings.enableResearchSubagent },
                    set: {
                        appState.settings.enableResearchSubagent = $0
                        appState.saveSettings()
                    }
                ))
            } header: {
                Text("Scoped Research Subagent")
            } footer: {
                Text("Exposes a read-only `research_subagent` tool so multi-step Starling or Gmail lookups run in an isolated loop and return only a distilled answer.")
            }

            Section {
                if appState.settings.toolPermissionRules.isEmpty {
                    Text("No declarative rules configured. Interactive tool calls will ask; scheduled and remote relay calls will deny by default.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.settings.toolPermissionRules) { rule in
                        ruleRow(rule)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    appState.settings.toolPermissionRules.removeAll { $0.id == rule.id }
                                    appState.saveSettings()
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }

                Button {
                    showAddRuleSheet = true
                } label: {
                    Label("Add Permission Rule", systemImage: "plus.circle")
                }

                Button("Reset to Recommended Defaults") {
                    appState.settings.toolPermissionRules = ToolPermissionEngine.defaultRules()
                    appState.saveSettings()
                }
            } header: {
                Text("Declarative Tool Permission Rules")
            } footer: {
                Text("Evaluated top-to-bottom; first matching enabled rule wins across Interactive, Scheduled, and Remote Relay contexts.")
            }
        }
        .navigationTitle("Agent Controls & Safety")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddRuleSheet) {
            IOSToolPermissionRuleEditorSheet(existing: nil) { newRule in
                appState.settings.toolPermissionRules.append(newRule)
                appState.saveSettings()
            }
        }
        .sheet(item: $editingRule) { rule in
            IOSToolPermissionRuleEditorSheet(existing: rule) { updated in
                if let idx = appState.settings.toolPermissionRules.firstIndex(where: { $0.id == updated.id }) {
                    appState.settings.toolPermissionRules[idx] = updated
                    appState.saveSettings()
                }
            }
        }
    }

    private func ruleRow(_ rule: ToolPermissionRule) -> some View {
        HStack(spacing: 10) {
            Button {
                editingRule = rule
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(rule.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                            .lineLimit(1)
                        actionBadge(rule.action)
                    }

                    Text("\(rule.serverPattern) / \(rule.toolPattern)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(contextSummary(rule.contexts))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        if let regex = rule.argumentRegex, !regex.isEmpty {
                            Text("· /\(regex)/")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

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
        }
        .padding(.vertical, 2)
    }

    private func actionBadge(_ action: ToolPermissionAction) -> some View {
        let color: Color = {
            switch action {
            case .allow: return Color.emeraldAccent
            case .ask: return .orange
            case .deny: return .red
            }
        }()
        let label: String = {
            switch action {
            case .allow: return "Allow"
            case .ask: return "Ask"
            case .deny: return "Deny"
            }
        }()
        return Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func contextSummary(_ contexts: [ToolExecutionContext]) -> String {
        if contexts.isEmpty { return "All contexts" }
        return contexts.map { ctx in
            switch ctx {
            case .interactive: return "Interactive"
            case .scheduled: return "Scheduled"
            case .remoteRelay: return "Remote Relay"
            }
        }.joined(separator: ", ")
    }
}

// MARK: - Tool Permission Rule Editor Sheet

private struct IOSToolPermissionRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: ToolPermissionRule?
    let onSave: (ToolPermissionRule) -> Void

    @State private var name: String
    @State private var isEnabled: Bool
    @State private var serverPattern: String
    @State private var toolPattern: String
    @State private var argumentRegex: String
    @State private var selectedContexts: Set<ToolExecutionContext>
    @State private var action: ToolPermissionAction

    init(existing: ToolPermissionRule?, onSave: @escaping (ToolPermissionRule) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _isEnabled = State(initialValue: existing?.isEnabled ?? true)
        _serverPattern = State(initialValue: existing?.serverPattern ?? "*")
        _toolPattern = State(initialValue: existing?.toolPattern ?? "*")
        _argumentRegex = State(initialValue: existing?.argumentRegex ?? "")
        _selectedContexts = State(initialValue: Set(existing?.contexts ?? []))
        _action = State(initialValue: existing?.action ?? .ask)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Rule") {
                    TextField("Rule Name (e.g. Block Send in Relay)", text: $name)
                    Toggle("Enabled", isOn: $isEnabled)
                    Picker("Action", selection: $action) {
                        Text("Allow Automatically").tag(ToolPermissionAction.allow)
                        Text("Ask Before Running").tag(ToolPermissionAction.ask)
                        Text("Deny").tag(ToolPermissionAction.deny)
                    }
                }

                Section {
                    TextField("Server Pattern (* or exact/glob)", text: $serverPattern)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Tool Pattern (* or e.g. search_*)", text: $toolPattern)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Argument Regex (optional)", text: $argumentRegex)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Matching Patterns")
                } footer: {
                    Text("Supports `*` and `?` wildcards for server/tool names, plus optional case-insensitive regex matched against tool arguments JSON.")
                }

                Section {
                    ForEach(ToolExecutionContext.allCases) { ctx in
                        Toggle(contextLabel(ctx), isOn: Binding(
                            get: { selectedContexts.contains(ctx) },
                            set: { on in
                                if on {
                                    selectedContexts.insert(ctx)
                                } else {
                                    selectedContexts.remove(ctx)
                                }
                            }
                        ))
                    }
                } header: {
                    Text("Execution Contexts")
                } footer: {
                    Text("Leave all unchecked to match every execution context.")
                }
            }
            .navigationTitle(existing == nil ? "New Permission Rule" : "Edit Permission Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanServer = serverPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanTool = toolPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanRegex = argumentRegex.trimmingCharacters(in: .whitespacesAndNewlines)
                        let orderedContexts = ToolExecutionContext.allCases.filter { selectedContexts.contains($0) }
                        let rule = ToolPermissionRule(
                            id: existing?.id ?? UUID(),
                            name: cleanName.isEmpty ? "Custom Rule" : cleanName,
                            isEnabled: isEnabled,
                            serverPattern: cleanServer.isEmpty ? "*" : cleanServer,
                            toolPattern: cleanTool.isEmpty ? "*" : cleanTool,
                            argumentRegex: cleanRegex.isEmpty ? nil : cleanRegex,
                            contexts: orderedContexts,
                            action: action
                        )
                        onSave(rule)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func contextLabel(_ ctx: ToolExecutionContext) -> String {
        switch ctx {
        case .interactive: return "Interactive Chat"
        case .scheduled: return "Scheduled Tasks"
        case .remoteRelay: return "Mac mini Remote Relay"
        }
    }
}
