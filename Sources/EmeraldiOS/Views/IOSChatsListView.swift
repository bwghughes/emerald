import SwiftUI
import EmeraldCore
import EmeraldUI

struct IOSChatsListView: View {
    @Environment(AppState.self) private var appState
    @Binding var navigationPath: NavigationPath

    @State private var conversationToRename: Conversation?
    @State private var renameDraft: String = ""

    var body: some View {
        @Bindable var state = appState

        NavigationStack(path: $navigationPath) {
            Group {
                if appState.filteredConversations.isEmpty {
                    emptyListState
                } else {
                    List {
                        if case .syncing = appState.syncStatus {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Syncing with Cloudflare...")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        ForEach(appState.filteredConversations) { conversation in
                            NavigationLink(value: conversation.id) {
                                IOSConversationRow(conversation: conversation)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    appState.deleteConversation(id: conversation.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }

                                Button {
                                    renameDraft = conversation.title
                                    conversationToRename = conversation
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(.indigo)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        if appState.settings.syncConfig.isEnabled {
                            await appState.syncNow()
                        } else {
                            await appState.pollTelemetryOnce()
                        }
                    }
                }
            }
            .navigationTitle(appState.activeBot.name)
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $state.searchQuery,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search titles & messages"
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    botSelectorMenu
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let created = appState.createNewConversation()
                        navigationPath.append(created.id)
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { conversationID in
                IOSChatDetailView(conversationID: conversationID)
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
        }
    }

    // MARK: - Bot Selector Menu

    private var botSelectorMenu: some View {
        Menu {
            Section("Switch Bot") {
                ForEach(appState.settings.bots) { bot in
                    Button {
                        appState.selectBot(id: bot.id)
                    } label: {
                        if bot.id == appState.activeBot.id {
                            Label(bot.name, systemImage: "checkmark")
                        } else {
                            Label(bot.name, systemImage: bot.iconName)
                        }
                    }
                }
            }

            Divider()

            Button {
                appState.botSettingsSheetTargetID = appState.activeBot.id
            } label: {
                Label("Configure \(appState.activeBot.name)...", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: appState.activeBot.iconName)
                    .font(.subheadline.weight(.semibold))
                Text(appState.activeBot.name)
                    .font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Select Bot, currently \(appState.activeBot.name)")
    }

    // MARK: - Empty States

    @ViewBuilder
    private var emptyListState: some View {
        if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: appState.searchQuery)
        } else {
            ContentUnavailableView {
                Label("No \(appState.activeBot.name) Chats", systemImage: appState.activeBot.iconName)
            } description: {
                Text(appState.activeBot.subtitle.isEmpty
                     ? "Start a conversation to chat with your local or cloud models."
                     : appState.activeBot.subtitle)
            } actions: {
                Button {
                    let created = appState.createNewConversation()
                    navigationPath.append(created.id)
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
            }
        }
    }
}

// MARK: - Shared Conversation Row

struct IOSConversationRow: View {
    let conversation: Conversation

    private var previewText: String {
        if let lastVisible = conversation.messages.last(where: {
            ($0.role == .user || $0.role == .assistant) && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return lastVisible.content
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "No messages yet"
    }

    private var visibleMessageCount: Int {
        conversation.messages.filter { $0.role == .user || $0.role == .assistant }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(conversation.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Self.formattedTimestamp(conversation.updatedAt))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            Text(previewText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            if visibleMessageCount > 0 || conversation.modelOverride != nil {
                HStack(spacing: 8) {
                    if visibleMessageCount > 0 {
                        Text("\(visibleMessageCount) msg\(visibleMessageCount == 1 ? "" : "s")")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if let override = conversation.modelOverride, !override.isEmpty {
                        Text(override.replacingOccurrences(of: ".gguf", with: ""))
                            .font(.caption2)
                            .foregroundStyle(Color.emeraldAccent)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }

    private static func formattedTimestamp(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        } else if cal.isDateInYesterday(date) {
            return "Yesterday"
        } else {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
    }
}
