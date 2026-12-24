import SwiftUI
import UIKit
import EmeraldCore
import EmeraldUI

// MARK: - Action Items / Synced Todos View

struct IOSTodosView: View {
    @Environment(AppState.self) private var appState

    enum StatusFilter: String, CaseIterable, Identifiable {
        case open = "Open"
        case completed = "Completed"
        case all = "All"

        var id: String { rawValue }
    }

    @State private var statusFilter: StatusFilter = .open
    @State private var selectedBotFilterID: UUID? = nil
    @State private var showAddTodoSheet = false
    @State private var editingTodo: AgentTodoItem?
    @State private var toggleHapticTrigger: Int = 0

    private var filteredTodos: [AgentTodoItem] {
        appState.agentTodos
            .filter { item in
                switch statusFilter {
                case .open:
                    if item.isCompleted { return false }
                case .completed:
                    if !item.isCompleted { return false }
                case .all:
                    break
                }
                if let botFilter = selectedBotFilterID {
                    return item.botID == botFilter
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.isCompleted != rhs.isCompleted {
                    return !lhs.isCompleted
                }
                let lhsRank = priorityRank(lhs.priority)
                let rhsRank = priorityRank(rhs.priority)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    private var openCount: Int {
        appState.agentTodos.filter { !$0.isCompleted }.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Filter Todos", selection: $statusFilter) {
                    ForEach(StatusFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(uiColor: .systemGroupedBackground))

                if filteredTodos.isEmpty {
                    emptyTodosState
                } else {
                    List {
                        Section {
                            ForEach(filteredTodos) { todo in
                                todoRow(todo)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            appState.deleteTodo(id: todo.id)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                        Button {
                                            toggleHapticTrigger += 1
                                            appState.toggleTodoCompleted(id: todo.id)
                                        } label: {
                                            Label(
                                                todo.isCompleted ? "Reopen" : "Complete",
                                                systemImage: todo.isCompleted ? "arrow.uturn.backward" : "checkmark"
                                            )
                                        }
                                        .tint(Color.emeraldAccent)
                                    }
                            }
                        } header: {
                            HStack {
                                Text(selectedBotFilterName ?? "All Bots")
                                Spacer()
                                Text("\(openCount) open")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } footer: {
                            Text("Action items sync automatically between your iPhone, iPad, and Mac mini via Cloudflare Sync.")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        if appState.settings.syncConfig.isEnabled {
                            await appState.syncNow()
                        }
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Todos")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    botFilterMenu
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddTodoSheet = true
                    } label: {
                        Label("Add Todo", systemImage: "plus")
                    }
                }
            }
            .sensoryFeedback(.success, trigger: toggleHapticTrigger)
            .sheet(isPresented: $showAddTodoSheet) {
                IOSTodoEditorSheet(existing: nil, defaultBotID: selectedBotFilterID) { item in
                    appState.upsertTodo(item)
                }
            }
            .sheet(item: $editingTodo) { item in
                IOSTodoEditorSheet(existing: item, defaultBotID: item.botID) { updated in
                    appState.upsertTodo(updated)
                }
            }
        }
    }

    // MARK: - Todo Row

    private func todoRow(_ todo: AgentTodoItem) -> some View {
        let botName = todo.botID.flatMap { bid in
            appState.settings.bots.first(where: { $0.id == bid })?.name
        }

        return HStack(alignment: .top, spacing: 10) {
            Button {
                toggleHapticTrigger += 1
                appState.toggleTodoCompleted(id: todo.id)
            } label: {
                Image(systemName: todo.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(todo.isCompleted ? Color.emeraldAccent : priorityColor(todo.priority))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(todo.isCompleted ? "Mark \(todo.title) incomplete" : "Mark \(todo.title) complete")

            Button {
                editingTodo = todo
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(todo.title)
                            .font(.body.weight(.medium))
                            .strikethrough(todo.isCompleted, color: .secondary)
                            .foregroundStyle(todo.isCompleted ? .secondary : .primary)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)

                        priorityBadge(todo.priority)
                    }

                    if !todo.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(todo.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    HStack(spacing: 8) {
                        if let botName {
                            Label(botName, systemImage: "cpu")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if let due = todo.dueDate {
                            let isOverdue = !todo.isCompleted && due < Date()
                            Label(due.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar")
                                .font(.caption2)
                                .foregroundStyle(isOverdue ? .red : .secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 16))
    }

    // MARK: - Bot Filter Menu

    private var selectedBotFilterName: String? {
        guard let id = selectedBotFilterID else { return nil }
        return appState.settings.bots.first(where: { $0.id == id })?.name
    }

    private var botFilterMenu: some View {
        Menu {
            Button {
                selectedBotFilterID = nil
            } label: {
                if selectedBotFilterID == nil {
                    Label("All Bots", systemImage: "checkmark")
                } else {
                    Text("All Bots")
                }
            }

            Divider()

            ForEach(appState.settings.bots) { bot in
                Button {
                    selectedBotFilterID = bot.id
                } label: {
                    if selectedBotFilterID == bot.id {
                        Label(bot.name, systemImage: "checkmark")
                    } else {
                        Label(bot.name, systemImage: bot.iconName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                Text(selectedBotFilterName ?? "All Bots")
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    // MARK: - Empty State

    private var emptyTodosState: some View {
        ContentUnavailableView {
            Label(
                statusFilter == .completed ? "No Completed Todos" : "No Action Items",
                systemImage: "checklist"
            )
        } description: {
            Text(
                statusFilter == .completed
                    ? "Completed action items will appear here."
                    : "Add personal action items or let Emerald extract `- [ ]` checklists from chats and scheduled briefings."
            )
        } actions: {
            if statusFilter != .completed {
                Button {
                    showAddTodoSheet = true
                } label: {
                    Label("Add Todo", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Priority Styling

    private func priorityBadge(_ priority: AgentTodoPriority) -> some View {
        Text(priorityLabel(priority))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(priorityColor(priority).opacity(0.14))
            .foregroundStyle(priorityColor(priority))
            .clipShape(Capsule())
    }

    private func priorityLabel(_ priority: AgentTodoPriority) -> String {
        switch priority {
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        }
    }

    private func priorityColor(_ priority: AgentTodoPriority) -> Color {
        switch priority {
        case .high: return .red
        case .medium: return .orange
        case .low: return Color.emeraldAccent
        }
    }

    private func priorityRank(_ priority: AgentTodoPriority) -> Int {
        switch priority {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
        }
    }
}

// MARK: - Add / Edit Todo Sheet

private struct IOSTodoEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    let existing: AgentTodoItem?
    let onSave: (AgentTodoItem) -> Void

    @State private var title: String
    @State private var notes: String
    @State private var botID: UUID?
    @State private var priority: AgentTodoPriority
    @State private var isCompleted: Bool
    @State private var hasDueDate: Bool
    @State private var dueDate: Date

    init(existing: AgentTodoItem?, defaultBotID: UUID?, onSave: @escaping (AgentTodoItem) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _notes = State(initialValue: existing?.notes ?? "")
        _botID = State(initialValue: existing?.botID ?? defaultBotID)
        _priority = State(initialValue: existing?.priority ?? .medium)
        _isCompleted = State(initialValue: existing?.isCompleted ?? false)
        _hasDueDate = State(initialValue: existing?.dueDate != nil)
        _dueDate = State(initialValue: existing?.dueDate ?? Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Action Item") {
                    TextField("Title (e.g. Top up Monthly Bills pot)", text: $title)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Notes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $notes)
                            .font(.body)
                            .frame(minHeight: 80)
                    }
                }

                Section("Details") {
                    Picker("Priority", selection: $priority) {
                        Text("High").tag(AgentTodoPriority.high)
                        Text("Medium").tag(AgentTodoPriority.medium)
                        Text("Low").tag(AgentTodoPriority.low)
                    }

                    Picker("Bot Scope", selection: $botID) {
                        Text("Global (All Bots)").tag(UUID?.none)
                        ForEach(appState.settings.bots) { bot in
                            Text(bot.name).tag(UUID?.some(bot.id))
                        }
                    }

                    Toggle("Due Date", isOn: $hasDueDate)

                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate, displayedComponents: [.date])
                    }

                    if existing != nil {
                        Toggle("Completed", isOn: $isCompleted)
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Todo" : "Edit Todo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanTitle.isEmpty else { return }
                        let now = Date()
                        let item = AgentTodoItem(
                            id: existing?.id ?? UUID(),
                            botID: botID,
                            title: cleanTitle,
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                            priority: priority,
                            isCompleted: isCompleted,
                            dueDate: hasDueDate ? dueDate : nil,
                            sourceConversationID: existing?.sourceConversationID,
                            createdAt: existing?.createdAt ?? now,
                            updatedAt: now
                        )
                        onSave(item)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
