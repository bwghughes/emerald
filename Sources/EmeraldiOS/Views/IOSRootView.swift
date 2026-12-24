import SwiftUI
import UIKit
import EmeraldCore
import EmeraldUI

// MARK: - Navigation Models

enum IOSTab: Hashable, Sendable {
    case chats
    case bots
    case todos
    case schedules
    case settings
}

enum IPadDetailSelection: Hashable, Sendable {
    case chat(UUID)
    case bots
    case todos
    case schedules
    case settings
}

// MARK: - Adaptive Root View (iPhone TabView / iPad NavigationSplitView)

struct IOSRootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: IOSTab = .chats
    @State private var chatNavigationPath = NavigationPath()
    @State private var iPadSelection: IPadDetailSelection?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    // Sidebar rename alert state (iPad)
    @State private var conversationToRename: Conversation?
    @State private var renameDraft: String = ""

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                iPadSplitLayout
            } else {
                iPhoneTabLayout
            }
        }
        .sheet(
            isPresented: Binding(
                get: { appState.botSettingsSheetTargetID != nil },
                set: { presented in
                    if !presented {
                        appState.botSettingsSheetTargetID = nil
                    }
                }
            )
        ) {
            if let botID = appState.botSettingsSheetTargetID {
                IOSBotEditorSheet(botID: botID)
            }
        }
    }

    // MARK: - iPhone Compact Layout (Native 5-Tab Bar)

    private var openTodoCount: Int {
        appState.agentTodos.filter { !$0.isCompleted }.count
    }

    private var iPhoneTabLayout: some View {
        TabView(selection: $selectedTab) {
            Tab("Chats", systemImage: "bubble.left.and.bubble.right.fill", value: IOSTab.chats) {
                IOSChatsListView(navigationPath: $chatNavigationPath)
            }

            Tab("Bots", systemImage: "cpu.fill", value: IOSTab.bots) {
                IOSBotsView()
            }

            Tab("Todos", systemImage: "checklist", value: IOSTab.todos) {
                IOSTodosView()
            }
            .badge(openTodoCount)

            Tab("Schedules", systemImage: "clock.badge.checkmark", value: IOSTab.schedules) {
                IOSSchedulesView { conversationID in
                    openConversationFromSchedule(conversationID)
                }
            }

            Tab("Settings", systemImage: "gearshape.fill", value: IOSTab.settings) {
                IOSSettingsView()
            }
        }
    }

    // MARK: - iPad Regular Layout (Native NavigationSplitView)

    private var iPadSplitLayout: some View {
        @Bindable var state = appState

        return NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $iPadSelection) {
                // Bots Section
                Section("Bots") {
                    ForEach(appState.settings.bots) { bot in
                        Button {
                            appState.selectBot(id: bot.id)
                            if let selectedID = appState.selectedConversationID {
                                iPadSelection = .chat(selectedID)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: bot.iconName)
                                    .font(.body)
                                    .foregroundStyle(bot.id == appState.activeBot.id ? Color.emeraldAccent : .secondary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bot.name)
                                        .font(.body.weight(bot.id == appState.activeBot.id ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Text(bot.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if bot.id == appState.activeBot.id {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.emeraldAccent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Conversations for Active Bot
                Section {
                    if appState.filteredConversations.isEmpty {
                        Text(appState.searchQuery.isEmpty ? "No conversations yet" : "No matching chats")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(appState.filteredConversations) { conv in
                            IOSConversationRow(conversation: conv)
                                .tag(IPadDetailSelection.chat(conv.id))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        appState.deleteConversation(id: conv.id)
                                        if let nextID = appState.selectedConversationID {
                                            iPadSelection = .chat(nextID)
                                        }
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }

                                    Button {
                                        renameDraft = conv.title
                                        conversationToRename = conv
                                    } label: {
                                        Label("Rename", systemImage: "pencil")
                                    }
                                    .tint(.indigo)
                                }
                        }
                    }
                } header: {
                    HStack {
                        Text("\(appState.activeBot.name) Chats")
                        Spacer()
                        Text("\(appState.filteredConversations.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }

                // Workspace Sections
                Section("Workspace") {
                    Label("Bots", systemImage: "cpu.fill")
                        .tag(IPadDetailSelection.bots)

                    HStack {
                        Label("Todos", systemImage: "checklist")
                        Spacer()
                        if openTodoCount > 0 {
                            Text("\(openTodoCount)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.emeraldAccent.opacity(0.16))
                                .foregroundStyle(Color.emeraldAccent)
                                .clipShape(Capsule())
                        }
                    }
                    .tag(IPadDetailSelection.todos)

                    HStack {
                        Label("Schedules", systemImage: "clock.badge.checkmark")
                        Spacer()
                        if appState.enabledScheduledTaskCount > 0 {
                            Text("\(appState.enabledScheduledTaskCount)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.emeraldAccent.opacity(0.16))
                                .foregroundStyle(Color.emeraldAccent)
                                .clipShape(Capsule())
                        }
                    }
                    .tag(IPadDetailSelection.schedules)

                    Label("Settings", systemImage: "gearshape.fill")
                        .tag(IPadDetailSelection.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Emerald")
            .searchable(text: $state.searchQuery, placement: .sidebar, prompt: "Search chats")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let created = appState.createNewConversation()
                        iPadSelection = .chat(created.id)
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                }
            }
            .alert(
                "Rename Chat",
                isPresented: Binding(
                    get: { conversationToRename != nil },
                    set: { if !$0 { conversationToRename = nil } }
                ),
                presenting: conversationToRename
            ) { conv in
                TextField("Chat title", text: $renameDraft)
                Button("Cancel", role: .cancel) {
                    conversationToRename = nil
                }
                Button("Save") {
                    appState.renameConversation(id: conv.id, newTitle: renameDraft)
                    conversationToRename = nil
                }
            } message: { _ in
                Text("Enter a new title for this conversation.")
            }
        } detail: {
            switch iPadSelection {
            case .chat(let convID):
                NavigationStack {
                    IOSChatDetailView(conversationID: convID)
                }
                .id(convID)
            case .bots:
                IOSBotsView()
            case .todos:
                IOSTodosView()
            case .schedules:
                IOSSchedulesView { conversationID in
                    openConversationFromSchedule(conversationID)
                }
            case .settings:
                IOSSettingsView()
            case .none:
                if let fallbackID = appState.selectedConversationID {
                    NavigationStack {
                        IOSChatDetailView(conversationID: fallbackID)
                    }
                    .id(fallbackID)
                } else {
                    ContentUnavailableView(
                        "Select a Conversation",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("Choose a chat from the sidebar or start a new one.")
                    )
                }
            }
        }
        .onAppear {
            if iPadSelection == nil, let id = appState.selectedConversationID {
                iPadSelection = .chat(id)
            }
        }
        .onChange(of: iPadSelection) { _, newValue in
            if case .chat(let convID) = newValue {
                appState.selectedConversationID = convID
            }
        }
    }

    // MARK: - Helpers

    private func openConversationFromSchedule(_ conversationID: UUID) {
        if let conv = appState.conversations.first(where: { $0.id == conversationID }),
           let bid = conv.botID,
           appState.settings.bots.contains(where: { $0.id == bid }) {
            appState.settings.selectedBotID = bid
            appState.saveSettings()
        }
        appState.selectedConversationID = conversationID

        if horizontalSizeClass == .regular {
            iPadSelection = .chat(conversationID)
        } else {
            selectedTab = .chats
            chatNavigationPath = NavigationPath()
            chatNavigationPath.append(conversationID)
        }
    }
}
