import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EmeraldCore

struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @FocusState.Binding var isSearchFocused: Bool

    @State private var renamingConversation: Conversation?
    @State private var renameDraft: String = ""

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            List(selection: $state.selectedConversationID) {
                Section("Bots") {
                    ForEach(appState.settings.bots) { bot in
                        SidebarBotRow(bot: bot, isSelected: appState.activeBot.id == bot.id)
                            .selectionDisabled()
                    }
                }

                Section("Chats") {
                    if appState.filteredConversations.isEmpty {
                        Text(appState.searchQuery.isEmpty ? "No chats yet" : "No matching chats")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(appState.filteredConversations) { conv in
                        ConversationRow(conversation: conv)
                            .tag(conv.id)
                            .contextMenu {
                                Button {
                                    renamingConversation = conv
                                    renameDraft = conv.title
                                } label: {
                                    Label("Rename...", systemImage: "pencil")
                                }

                                Menu("Export") {
                                    Button {
                                        exportConversation(conv, format: .markdown)
                                    } label: {
                                        Label("Export as Markdown (.md)", systemImage: "doc.richtext")
                                    }
                                    Button {
                                        exportConversation(conv, format: .json)
                                    } label: {
                                        Label("Export as JSON (.json)", systemImage: "curlybraces")
                                    }
                                }

                                Divider()

                                Button(role: .destructive) {
                                    appState.deleteConversation(id: conv.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $state.searchQuery, placement: .sidebar, prompt: "Search chats")
            .searchFocused($isSearchFocused)

            Divider()

            // Bottom bar: Schedules shortcut + MCP summary + Settings shortcut
            HStack(spacing: 8) {
                Button {
                    appState.showSchedulesSheet = true
                } label: {
                    HStack(spacing: 5) {
                        if !appState.runningScheduledTaskIDs.isEmpty {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.caption)
                                .foregroundStyle(appState.enabledScheduledTaskCount > 0 ? Color.emeraldAccent : .secondary)
                        }
                        Text(appState.enabledScheduledTaskCount == 0
                             ? "Schedules"
                             : "Schedules (\(appState.enabledScheduledTaskCount))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
                .help("Scheduled Tasks (⌘T)")

                Spacer()

                let connected = appState.mcpManager.connectedServerCount
                let total = appState.mcpManager.servers.count
                if total > 0 {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(connected > 0 ? Color.emeraldAccent : Color.secondary)
                            .frame(width: 6, height: 6)
                        Text("\(connected)/\(total)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .help("\(connected) of \(total) MCP servers connected")
                }

                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.callout)
                }
                .buttonStyle(.borderless)
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .alert("Rename Conversation", isPresented: Binding(
            get: { renamingConversation != nil },
            set: { if !$0 { renamingConversation = nil } }
        )) {
            TextField("Title", text: $renameDraft)
            Button("Cancel", role: .cancel) { renamingConversation = nil }
            Button("Save") {
                if let conv = renamingConversation {
                    appState.renameConversation(id: conv.id, newTitle: renameDraft)
                }
                renamingConversation = nil
            }
        }
    }

    enum ExportFormat { case markdown, json }

    private func exportConversation(_ conv: Conversation, format: ExportFormat) {
        let panel = NSSavePanel()
        let safeTitle = conv.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        switch format {
        case .markdown:
            panel.nameFieldStringValue = "\(safeTitle).md"
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        case .json:
            panel.nameFieldStringValue = "\(safeTitle).json"
            panel.allowedContentTypes = [.json]
        }

        if panel.runModal() == .OK, let url = panel.url {
            let content = (format == .markdown)
                ? conv.exportMarkdown()
                : appState.exportConversationJSON(conv)
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

private struct SidebarBotRow: View {
    @Environment(AppState.self) private var appState
    let bot: BotConfig
    let isSelected: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                appState.selectBot(id: bot.id)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: bot.iconName)
                        .foregroundStyle(isSelected ? Color.emeraldAccent : .secondary)
                        .frame(width: 20)
                    Text(bot.name)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .lineLimit(1)
                    if bot.kind == .banking || bot.kind == .mail {
                        Circle()
                            .fill(bot.kind == .banking ? bankingStatusColor : mailStatusColor)
                            .frame(width: 6, height: 6)
                    }
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.emeraldAccent)
                    }
                }
                .frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(botSubtitle)

            Button {
                appState.botSettingsSheetTargetID = bot.id
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isSelected || isHovering ? 1 : 0)
            .help("\(bot.name) Settings")
        }
        .onHover { isHovering = $0 }
    }

    private var bankingStatusColor: Color {
        let srvName = bot.managedMCPServerName ?? BotConfig.starlingMCPServerName
        if appState.mcpManager.serverState(named: srvName)?.connectionState.isConnected == true {
            return Color.emeraldAccent
        }
        return appState.hasStarlingToken(for: bot.id) ? .orange : .secondary.opacity(0.45)
    }

    private var mailStatusColor: Color {
        if !appState.authorizedGmailAccounts(for: bot).isEmpty,
           appState.mcpManager.serverState(named: BotConfig.gmailMCPServerName)?.connectionState.isConnected == true {
            return Color.emeraldAccent
        }
        return !appState.settings.gmailAccounts.isEmpty ? .orange : .secondary.opacity(0.45)
    }

    private var botSubtitle: String {
        if let pinnedID = bot.preferredProfileID,
           let pinned = appState.settings.endpointProfiles.first(where: { $0.id == pinnedID }) {
            if let fbID = bot.fallbackProfileID,
               let fb = appState.settings.endpointProfiles.first(where: { $0.id == fbID }) {
                return "\(pinned.name) → \(fb.name)"
            }
            return pinned.name
        }
        if bot.kind == .mail {
            let accts = appState.authorizedGmailAccounts(for: bot)
            if !accts.isEmpty {
                return "Gmail MCP · \(accts.count) account\(accts.count == 1 ? "" : "s")"
            }
            return "Connect Gmail in Settings"
        }
        guard bot.kind == .banking else { return bot.subtitle }
        let srvName = bot.managedMCPServerName ?? BotConfig.starlingMCPServerName
        if let srv = appState.mcpManager.serverState(named: srvName), srv.connectionState.isConnected {
            return "Starling MCP · \(srv.tools.count) tools"
        }
        if !appState.hasStarlingToken(for: bot.id) {
            return "Add Starling token in settings"
        }
        return bot.subtitle
    }
}
