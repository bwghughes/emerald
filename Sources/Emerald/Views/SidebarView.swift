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
            // Bots selector on LHS
            VStack(alignment: .leading, spacing: 4) {
                Text("BOTS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 2)

                ForEach(appState.settings.bots) { bot in
                    SidebarBotRow(
                        bot: bot,
                        isSelected: appState.activeBot.id == bot.id,
                        onSelect: {
                            appState.selectBot(id: bot.id)
                        },
                        onOpenSettings: {
                            appState.botSettingsSheetTargetID = bot.id
                        }
                    )
                }
            }
            .padding(.bottom, 8)

            Divider()

            // Search box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search \(appState.activeBot.name) chats (⌘K)", text: $state.searchQuery)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
                if !appState.searchQuery.isEmpty {
                    Button {
                        appState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 8)

            // Conversation list
            List(selection: $state.selectedConversationID) {
                ForEach(appState.filteredConversations) { conv in
                    SidebarConversationRow(conversation: conv)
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
            .listStyle(.sidebar)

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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
                .help("Scheduled Tasks (⌘T)")

                Spacer()

                let connected = appState.mcpManager.connectedServerCount
                let total = appState.mcpManager.servers.count
                HStack(spacing: 4) {
                    Circle()
                        .fill(connected > 0 ? Color.emeraldAccent : Color.secondary.opacity(0.4))
                        .frame(width: 6, height: 6)
                    Text(total == 0 ? "MCP" : "\(connected)/\(total)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .help(total == 0 ? "No MCP servers connected" : "\(connected) of \(total) MCP servers connected")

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
    let onSelect: () -> Void
    let onOpenSettings: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.emeraldAccent : Color.emeraldAccent.opacity(0.14))
                    .frame(width: 26, height: 26)
                Image(systemName: bot.iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : Color.emeraldAccent)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(bot.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if bot.kind == .banking {
                        Circle()
                            .fill(bankingStatusColor)
                            .frame(width: 6, height: 6)
                    } else if bot.kind == .mail {
                        Circle()
                            .fill(mailStatusColor)
                            .frame(width: 6, height: 6)
                    } else if bot.gmailAccess.enabled && !appState.authorizedGmailAccounts(for: bot).isEmpty {
                        Image(systemName: "envelope.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Color.emeraldAccent.opacity(0.85))
                    }
                }
                Text(botSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isHovering || bot.kind == .banking || bot.kind == .mail {
                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("\(bot.name) Bot Settings")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.emeraldAccent.opacity(0.14) : (isHovering ? Color.primary.opacity(0.05) : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            isHovering = hovering
        }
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

private struct SidebarConversationRow: View {
    let conversation: Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(conversation.title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            HStack(spacing: 6) {
                let count = conversation.messages.filter { $0.role == .user || $0.role == .assistant }.count
                Text(count == 0 ? "Empty" : "\(count) msg\(count == 1 ? "" : "s")")
                Text("·")
                Text(conversation.updatedAt, style: .relative)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}
