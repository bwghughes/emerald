import SwiftUI
import UIKit
import UniformTypeIdentifiers
import EmeraldCore
import EmeraldUI

struct IOSChatDetailView: View {
    @Environment(AppState.self) private var appState
    let conversationID: UUID

    @State private var showInspectorSheet = false
    @State private var showFileImporter = false
    @State private var showMCPSheet = false
    @State private var editingMessage: ChatMessage?
    @State private var editMessageDraft: String = ""
    @State private var sendHapticTrigger: Int = 0
    @State private var stopHapticTrigger: Int = 0
    @State private var bottomAnchorID = "emerald-ios-chat-bottom"

    private var conversation: Conversation? {
        appState.conversations.first(where: { $0.id == conversationID })
    }

    var body: some View {
        Group {
            if let conversation {
                chatContent(for: conversation)
            } else {
                ContentUnavailableView(
                    "Conversation Unavailable",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("This conversation may have been deleted.")
                )
            }
        }
        .navigationTitle(conversation?.title ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                endpointModelMenu

                Button {
                    showInspectorSheet = true
                } label: {
                    Label("Chat Inspector", systemImage: "slider.horizontal.3")
                }
            }
        }
        .onAppear {
            if appState.selectedConversationID != conversationID {
                appState.selectedConversationID = conversationID
            }
        }
        .sheet(isPresented: $showInspectorSheet) {
            IOSChatInspectorSheet(conversationID: conversationID)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showMCPSheet) {
            IOSMCPAttachmentSheet(conversationID: conversationID)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingMessage) { msg in
            IOSEditMessageSheet(
                initialText: editMessageDraft,
                onCancel: {
                    editingMessage = nil
                },
                onSaveAndRerun: { updated in
                    editingMessage = nil
                    appState.editAndRerunUserMessage(messageID: msg.id, newContent: updated)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [
                .plainText,
                .utf8PlainText,
                .sourceCode,
                .json,
                .xml,
                .yaml,
                .commaSeparatedText,
                .html,
                .data
            ],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    appState.attachLocalFile(url: url)
                }
            case .failure(let error):
                appState.transientBannerError = "Could not import file: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Chat Content + Docked Composer

    private func chatContent(for conversation: Conversation) -> some View {
        let visibleMessages = conversation.messages.filter { $0.role == .user || $0.role == .assistant }

        return VStack(spacing: 0) {
            if let relayStatus = appState.activeRelayJobStatusText {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Running on Mac mini...")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.emeraldAccent)
                        Text(relayStatus)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if let activeJob = appState.recentRelayJobs.first(where: {
                        $0.status == .queued || $0.status == .claimed || $0.status == .running
                    }) {
                        Button("Cancel", role: .destructive) {
                            Task {
                                await appState.cancelRelayJob(id: activeJob.id)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.emeraldAccent.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .emeraldLiquidSheen(
                    cornerRadius: 12,
                    intensity: 0.36,
                    enabled: appState.settings.enableMetalShaders
                )
                .emeraldIridescentBorder(
                    cornerRadius: 12,
                    lineWidth: 1.25,
                    isActive: true,
                    enabled: appState.settings.enableMetalShaders
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
            }

            if let banner = appState.transientBannerError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(banner)
                        .font(.footnote)
                        .lineLimit(3)
                    Spacer()
                    Button {
                        appState.transientBannerError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 32, minHeight: 32)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }

            if visibleMessages.isEmpty {
                emptyBotStateView(for: conversation)
                    .scrollDismissesKeyboard(.interactively)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(visibleMessages.enumerated()), id: \.element.id) { idx, message in
                                IOSMessageRow(
                                    message: message,
                                    isLastMessage: idx == visibleMessages.count - 1,
                                    onEditUserMessage: {
                                        editMessageDraft = message.content
                                        editingMessage = message
                                    }
                                )
                                .id(message.id)
                            }
                            Color.clear
                                .frame(height: 8)
                                .id(bottomAnchorID)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 12)
                        .frame(maxWidth: 820)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: visibleMessages.count) { _, _ in
                        scrollToBottom(proxy: proxy, animated: true)
                    }
                    .onChange(of: visibleMessages.last?.content.count ?? 0) { _, _ in
                        if appState.isGenerating {
                            scrollToBottom(proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: visibleMessages.last?.reasoning.count ?? 0) { _, _ in
                        if appState.isGenerating {
                            scrollToBottom(proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: visibleMessages.last?.toolCalls.count ?? 0) { _, _ in
                        scrollToBottom(proxy: proxy, animated: true)
                    }
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composerBar(for: conversation)
        }
    }

    // MARK: - Endpoint / Model Picker Toolbar Menu

    private var endpointModelMenu: some View {
        let profile = appState.effectiveProfile(for: conversation)
        let activeModel = appState.effectiveModel(for: conversation)
        let shortModel = activeModel.replacingOccurrences(of: ".gguf", with: "")
        let isMacMiniRelay = appState.settings.syncConfig.hostRelayMode == .remoteClient

        return Menu {
            if appState.settings.syncConfig.isEnabled {
                Section("Execution Mode") {
                    Button {
                        appState.settings.syncConfig.hostRelayMode = .remoteClient
                        appState.saveSettings()
                    } label: {
                        if isMacMiniRelay {
                            Label("Mac mini Relay", systemImage: "checkmark")
                        } else {
                            Label("Mac mini Relay", systemImage: "desktopcomputer")
                        }
                    }

                    Button {
                        appState.settings.syncConfig.hostRelayMode = .off
                        appState.saveSettings()
                    } label: {
                        if !isMacMiniRelay {
                            Label("Direct on This Device", systemImage: "checkmark")
                        } else {
                            Label("Direct on This Device", systemImage: "iphone")
                        }
                    }
                }
            }

            Section("Endpoint Profile") {
                ForEach(appState.settings.endpointProfiles) { ep in
                    Button {
                        appState.selectActiveProfile(id: ep.id)
                    } label: {
                        if ep.id == profile.id {
                            Label(ep.name, systemImage: "checkmark")
                        } else {
                            Text(ep.name)
                        }
                    }
                }
            }

            if !profile.isOnDevice && !profile.availableModels.isEmpty {
                Section("Model (\(profile.name))") {
                    ForEach(profile.availableModels, id: \.self) { modelID in
                        Button {
                            appState.selectModelForActiveProfile(modelID)
                        } label: {
                            let label = modelID.replacingOccurrences(of: ".gguf", with: "")
                            if modelID == activeModel {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
            }

            Divider()

            Button {
                Task {
                    await appState.refreshModelsForActiveProfile(silent: false)
                }
            } label: {
                Label("Refresh Models", systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            if isMacMiniRelay {
                HStack(spacing: 5) {
                    Image(systemName: "desktopcomputer")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.emeraldAccent)
                    Text("Mac mini Relay")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.emeraldAccent)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.emeraldAccent.opacity(0.14))
                .clipShape(Capsule())
            } else {
                HStack(spacing: 5) {
                    Circle()
                        .fill(telemetryDotColor)
                        .frame(width: 7, height: 7)
                    Text(shortModel)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: 130)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(uiColor: .secondarySystemFill))
                .clipShape(Capsule())
            }
        }
        .accessibilityLabel(isMacMiniRelay ? "Mac mini Relay active" : "Model selector, \(shortModel)")
    }

    private var telemetryDotColor: Color {
        switch appState.telemetryState {
        case .minillmOnline, .genericOnline, .onDeviceOnline:
            return Color.emeraldAccent
        case .offline:
            return .orange
        case .unknown:
            return .secondary
        }
    }

    // MARK: - Bot Empty State with Adaptive Starter Prompt Cards

    private func emptyBotStateView(for conversation: Conversation) -> some View {
        let bot = appState.bot(for: conversation)
        let profile = appState.effectiveProfile(for: conversation)
        let model = appState.effectiveModel(for: conversation).replacingOccurrences(of: ".gguf", with: "")
        let toolsCount = appState.effectiveTools(for: conversation).count
        let isBanking = bot.kind == .banking
        let isMail = bot.kind == .mail
        let needsStarlingToken = isBanking && !appState.hasStarlingToken(for: bot.id)
        let authorizedGmail = appState.authorizedGmailAccounts(for: bot)
        let needsGmailSetup = isMail && authorizedGmail.isEmpty
        let starters = bot.starterPrompts.isEmpty ? BotConfig.defaultGeneralBot().starterPrompts : bot.starterPrompts

        let isActiveWork = appState.isGenerating || appState.activeRelayJobStatusText != nil
        let auraMode: EmeraldShaderVisualMode = {
            if appState.activeRelayJobStatusText != nil { return .relaying }
            if appState.isGenerating { return .streaming }
            return .idle
        }()

        return ScrollView {
            VStack(spacing: 18) {
                ZStack {
                    EmeraldAmbientAuraView(
                        mode: auraMode,
                        enabled: appState.settings.enableMetalShaders
                    )
                    .frame(height: 185)
                    .mask(
                        RadialGradient(
                            colors: [.black, .black.opacity(0.55), .clear],
                            center: .center,
                            startRadius: 18,
                            endRadius: 160
                        )
                    )

                    VStack(spacing: 14) {
                        EmeraldGemEmblemView(
                            systemImage: bot.iconName,
                            size: 62,
                            isActive: isActiveWork,
                            enabled: appState.settings.enableMetalShaders
                        )

                        VStack(spacing: 5) {
                            Text(isBanking ? "Emerald Banking" : (isMail ? "Emerald Mail" : bot.name))
                                .font(.title2.weight(.bold))
                                .multilineTextAlignment(.center)

                            Text("\(profile.name) · \(model)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)

                            if isBanking {
                                let space = bot.starlingSettings?.watchedSpaceName ?? "Monthly Bills"
                                let payday = bot.starlingSettings?.paydayDay ?? 26
                                Text("Pot Watch · \(space) · Payday \(payday)th")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.emeraldAccent)
                            } else if !authorizedGmail.isEmpty {
                                let names = authorizedGmail.map(\.label).joined(separator: ", ")
                                Text("Gmail: \(names) · \(toolsCount) tool\(toolsCount == 1 ? "" : "s")")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.emeraldAccent)
                            } else if toolsCount > 0 {
                                Text("\(toolsCount) MCP tool\(toolsCount == 1 ? "" : "s") ready")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.emeraldAccent)
                            }
                        }
                    }
                    .padding(.top, 16)
                }

                if needsStarlingToken {
                    setupNoticeCard(
                        icon: "key.fill",
                        title: "Connect Starling Bank",
                        message: "Add a read-only Personal Access Token in Banking Bot settings. Stored device-only in iOS Keychain.",
                        buttonTitle: "Configure Token"
                    ) {
                        appState.botSettingsSheetTargetID = bot.id
                    }
                }

                if needsGmailSetup {
                    setupNoticeCard(
                        icon: "envelope.badge.fill",
                        title: "Gmail Accounts Not Signed In",
                        message: "Personal & Workspace Gmail accounts sync from macOS; configure per-bot access or remote HTTP MCP tools in Settings.",
                        buttonTitle: "Bot Settings"
                    ) {
                        appState.botSettingsSheetTargetID = bot.id
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 155), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(starters) { starter in
                        Button {
                            sendHapticTrigger += 1
                            appState.composerText = starter.prompt
                            appState.sendCurrentComposer()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: starter.icon)
                                        .font(.subheadline)
                                        .foregroundStyle(Color.emeraldAccent)
                                    Text(starter.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                }
                                Text(starter.prompt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(3)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
                            .background(Color.emeraldCardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
    }

    private func setupNoticeCard(
        icon: String,
        title: String,
        message: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button(buttonTitle, action: action)
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
                .frame(minHeight: 44)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Native Bottom Composer (.ultraThinMaterial)

    private func composerBar(for conversation: Conversation) -> some View {
        @Bindable var state = appState
        let canSend = !appState.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !appState.draftAttachments.isEmpty
        let disabledServers = conversation.disabledMCPServers
        let mcpCount = appState.mcpManager.activeResources(excluding: disabledServers).count
            + appState.mcpManager.activePrompts(excluding: disabledServers).count
        let shortModel = appState.effectiveModel(for: conversation).replacingOccurrences(of: ".gguf", with: "")

        return VStack(spacing: 0) {
            Divider()

            VStack(alignment: .leading, spacing: 8) {
                if !appState.draftAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(appState.draftAttachments) { att in
                                HStack(spacing: 6) {
                                    Image(systemName: att.kind == .mcpResource ? "cube.transparent" : "doc.text")
                                        .font(.caption)
                                        .foregroundStyle(Color.emeraldAccent)
                                    Text(att.name)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    Button {
                                        appState.removeDraftAttachment(id: att.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(att.name)")
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color(uiColor: .secondarySystemFill))
                                .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .padding(.top, 8)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    // Attachment & MCP menu (44pt tap target)
                    Menu {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Attach Text or Code File", systemImage: "paperclip")
                        }

                        Button {
                            showMCPSheet = true
                        } label: {
                            Label(
                                mcpCount > 0 ? "MCP Resources & Prompts (\(mcpCount))" : "MCP Resources & Prompts",
                                systemImage: "cube.transparent"
                            )
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Add attachment or MCP prompt")

                    // Expanding multi-line TextField (1–5 lines)
                    TextField("Message \(shortModel)...", text: $state.composerText, axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                        .emeraldIridescentBorder(
                            cornerRadius: 22,
                            lineWidth: 1.75,
                            isActive: appState.isGenerating || appState.activeRelayJobStatusText != nil,
                            enabled: appState.settings.enableMetalShaders
                        )

                    // Send / Stop tactile button (44pt tap target)
                    if appState.isGenerating {
                        Button {
                            stopHapticTrigger += 1
                            appState.stopGeneration()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(.red)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Stop generating")
                        .sensoryFeedback(.impact(weight: .medium), trigger: stopHapticTrigger)
                    } else {
                        Button {
                            sendHapticTrigger += 1
                            appState.sendCurrentComposer()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(canSend ? Color.emeraldAccent : Color.secondary.opacity(0.35))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                        .accessibilityLabel("Send message")
                        .sensoryFeedback(.impact(flexibility: .soft), trigger: sendHapticTrigger)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .background(.ultraThinMaterial)
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(bottomAnchorID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(bottomAnchorID, anchor: .bottom)
        }
    }
}

// MARK: - Message Row (User & Assistant)

private struct IOSMessageRow: View {
    @Environment(AppState.self) private var appState
    let message: ChatMessage
    let isLastMessage: Bool
    let onEditUserMessage: () -> Void

    var body: some View {
        switch message.role {
        case .user:
            userBubble
        case .assistant:
            assistantBlock
        case .system, .tool:
            EmptyView()
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.attachments) { att in
                                HStack(spacing: 5) {
                                    Image(systemName: att.kind == .mcpResource ? "cube.transparent" : "doc.text")
                                        .font(.caption2)
                                        .foregroundStyle(Color.emeraldAccent)
                                    Text(att.name)
                                        .font(.caption)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color(uiColor: .secondarySystemFill))
                                .clipShape(Capsule())
                            }
                        }
                    }
                }

                if !message.content.isEmpty {
                    Text(message.content)
                        .font(.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.emeraldAccent.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.emeraldAccent.opacity(0.28), lineWidth: 1)
                        )
                        .contextMenu {
                            Button {
                                EmeraldClipboard.copy(message.content)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }

                            if !appState.isGenerating {
                                Button {
                                    onEditUserMessage()
                                } label: {
                                    Label("Edit & Rerun", systemImage: "pencil")
                                }
                            }
                        }
                }
            }
        }
    }

    private var assistantBlock: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.emeraldAccent.opacity(0.15))
                    .frame(width: 28, height: 28)
                Image(systemName: "diamond.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.emeraldAccent)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 10) {
                if appState.settings.showThinkingBlocks && !message.reasoning.isEmpty {
                    ThinkingDisclosureView(
                        reasoning: message.reasoning,
                        isStreaming: isLastMessage && appState.isGenerating && message.content.isEmpty && message.toolCalls.isEmpty,
                        expandedByDefault: appState.settings.expandThinkingByDefault
                    )
                }

                if isLastMessage && appState.isGenerating && message.content.isEmpty && message.reasoning.isEmpty && message.toolCalls.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting for model...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                if !message.content.isEmpty {
                    MarkdownRendererView(text: message.content)
                }

                if !message.toolCalls.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(message.toolCalls) { call in
                            IOSToolCallCardView(record: call)
                        }
                    }
                }

                if let errorText = message.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorText)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
                    )
                }

                if let metrics = message.metrics {
                    let formatted = formatMetrics(metrics)
                    if !formatted.isEmpty {
                        Text(formatted)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu {
                if !message.content.isEmpty {
                    Button {
                        EmeraldClipboard.copy(message.content)
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }

                if !appState.isGenerating {
                    Button {
                        appState.regenerateFromAssistantMessage(messageID: message.id)
                    } label: {
                        Label("Regenerate", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }

    private func formatMetrics(_ m: MessageMetrics) -> String {
        var parts: [String] = []
        if let tps = m.decodeTokensPerSecond, tps > 0 {
            parts.append(String(format: "%.1f tok/s", tps))
        }
        if let comp = m.completionTokens {
            parts.append("\(comp) tok")
        }
        if let think = m.reasoningTokens, think > 0 {
            parts.append("\(think) think")
        }
        if let prompt = m.promptTokens, prompt > 0, let cached = m.cachedTokens, cached > 0 {
            let pct = Int((Double(cached) / Double(prompt)) * 100.0)
            parts.append("\(pct)% cached")
        }
        if let clsBadge = m.cls?.compactBadgeText {
            parts.append(clsBadge)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Inline MCP Tool Call & Approval Card (44pt+ Tap Targets)

private struct IOSToolCallCardView: View {
    @Environment(AppState.self) private var appState
    let record: ToolCallRecord

    @State private var isExpanded = false
    @State private var showRawJSON = false
    @State private var decisionFeedback = 0

    private struct StructuredBankingPreview: Decodable {
        var headline: String
        var adviceLine: String
        var summaryMarkdown: String?
    }

    private var bankingPreview: StructuredBankingPreview? {
        guard record.status == .completed,
              !record.isError,
              let text = record.resultText,
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(StructuredBankingPreview.self, from: data),
              !decoded.headline.isEmpty else {
            return nil
        }
        return decoded
    }

    private var isAwaitingUserDecision: Bool {
        appState.pendingApprovalToolCallIDs.contains(record.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    statusIcon

                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.toolName)
                            .font(.subheadline.monospaced().weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(record.serverName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.emeraldAccent)
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(statusLabel)
                                .font(.caption2)
                                .foregroundStyle(statusColor)
                            if let ms = record.durationMs {
                                Text("·")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Text(ms >= 1000 ? String(format: "%.1fs", ms / 1000.0) : String(format: "%.0fms", ms))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let preview = bankingPreview, !isAwaitingUserDecision {
                Divider().opacity(0.5)
                EmeraldBankingSummaryBanner(
                    headline: preview.headline,
                    adviceLine: preview.adviceLine
                )
            }

            if isAwaitingUserDecision {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Approval Required")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)

                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(prettyJSON(record.argumentsJSON))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color.emeraldCodeBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(spacing: 8) {
                        Button {
                            decisionFeedback += 1
                            appState.resolveToolApproval(toolCallID: record.id, decision: .allowOnce)
                        } label: {
                            Label("Allow Once", systemImage: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)

                        HStack(spacing: 8) {
                            Button {
                                decisionFeedback += 1
                                appState.resolveToolApproval(toolCallID: record.id, decision: .alwaysAllow)
                            } label: {
                                Label("Always Allow", systemImage: "checkmark.shield")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)

                            Button(role: .destructive) {
                                decisionFeedback += 1
                                appState.resolveToolApproval(toolCallID: record.id, decision: .deny)
                            } label: {
                                Label("Deny", systemImage: "xmark")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .sensoryFeedback(.impact(flexibility: .solid), trigger: decisionFeedback)
                }
                .padding(12)
                .background(Color.orange.opacity(0.06))
            } else if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if let preview = bankingPreview, let md = preview.summaryMarkdown, !md.isEmpty, !showRawJSON {
                        HStack {
                            Text("Formatted Report")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Show Raw JSON") { showRawJSON = true }
                                .font(.caption)
                        }
                        MarkdownRendererView(text: md)
                    } else {
                        HStack {
                            Text("Arguments")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if bankingPreview?.summaryMarkdown != nil {
                                Button("Formatted Report") { showRawJSON = false }
                                    .font(.caption)
                            }
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(prettyJSON(record.argumentsJSON))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color.emeraldCodeBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        if let res = record.resultText {
                            Text("Result")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ScrollView {
                                Text(res)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(record.isError ? .red : .primary)
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 220)
                            .background(Color.emeraldCodeBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Color.emeraldCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isAwaitingUserDecision ? Color.orange.opacity(0.55) : Color.primary.opacity(0.1),
                    lineWidth: isAwaitingUserDecision ? 1.5 : 1
                )
        )
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch record.status {
        case .awaitingApproval:
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(.orange)
        case .running:
            ProgressView()
                .controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.emeraldAccent)
        case .denied:
            Image(systemName: "nosign")
                .foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private var statusLabel: String {
        switch record.status {
        case .awaitingApproval: return isAwaitingUserDecision ? "Approval needed" : "Pending"
        case .running: return "Running..."
        case .completed: return "Done"
        case .denied: return "Denied"
        case .failed: return "Error"
        }
    }

    private var statusColor: Color {
        switch record.status {
        case .awaitingApproval: return .orange
        case .running: return .secondary
        case .completed: return Color.emeraldAccent
        case .denied: return .orange
        case .failed: return .red
        }
    }

    private func prettyJSON(_ raw: String) -> String {
        if let val = JSONValue.parse(raw) {
            return val.prettyPrinted()
        }
        return raw
    }
}

// MARK: - Edit & Rerun User Message Sheet

private struct IOSEditMessageSheet: View {
    @State private var draft: String
    let onCancel: () -> Void
    let onSaveAndRerun: (String) -> Void

    init(initialText: String, onCancel: @escaping () -> Void, onSaveAndRerun: @escaping (String) -> Void) {
        _draft = State(initialValue: initialText)
        self.onCancel = onCancel
        self.onSaveAndRerun = onSaveAndRerun
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Message") {
                    TextEditor(text: $draft)
                        .font(.body)
                        .frame(minHeight: 140)
                }

                Section {
                    Text("Saving replaces this message and re-runs the assistant from this point forward.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Edit & Rerun")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save & Rerun") {
                        onSaveAndRerun(draft)
                    }
                    .fontWeight(.semibold)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - Chat Inspector Sheet

private struct IOSChatInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    let conversationID: UUID

    @State private var isCompacting = false
    @State private var compactConfirmation = false
    @State private var compactHaptic = 0

    private var conversation: Conversation? {
        appState.conversations.first(where: { $0.id == conversationID })
    }

    var body: some View {
        NavigationStack {
            if let conv = conversation {
                let gen = appState.effectiveGeneration(for: conv)
                let bot = appState.bot(for: conv)
                let gmailAccounts = appState.authorizedGmailAccounts(for: bot)

                Form {
                    Section("System Prompt") {
                        Picker("Preset", selection: Binding(
                            get: { conv.systemPromptPresetID },
                            set: { newID in
                                appState.updateSelectedConversation { c in
                                    c.systemPromptPresetID = newID
                                    if let id = newID,
                                       let preset = appState.settings.systemPromptPresets.first(where: { $0.id == id }) {
                                        c.systemPrompt = preset.prompt
                                    }
                                }
                            }
                        )) {
                            Text("Custom").tag(UUID?.none)
                            ForEach(appState.settings.systemPromptPresets) { preset in
                                Text(preset.name).tag(UUID?.some(preset.id))
                            }
                        }

                        TextEditor(text: Binding(
                            get: { conv.systemPrompt },
                            set: { newText in
                                appState.updateSelectedConversation { c in
                                    c.systemPrompt = newText
                                    c.systemPromptPresetID = nil
                                }
                            }
                        ))
                        .font(.callout)
                        .frame(minHeight: 100)
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Temperature")
                                Spacer()
                                Text(String(format: "%.2f", gen.temperature))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: Binding(
                                get: { gen.temperature },
                                set: { val in
                                    appState.updateSelectedConversation { c in
                                        var g = c.generationOverride ?? appState.settings.defaultGeneration
                                        g.temperature = val
                                        c.generationOverride = g
                                    }
                                }
                            ), in: 0...2, step: 0.05)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Top P")
                                Spacer()
                                Text(String(format: "%.2f", gen.topP))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: Binding(
                                get: { gen.topP },
                                set: { val in
                                    appState.updateSelectedConversation { c in
                                        var g = c.generationOverride ?? appState.settings.defaultGeneration
                                        g.topP = val
                                        c.generationOverride = g
                                    }
                                }
                            ), in: 0.05...1, step: 0.05)
                        }

                        HStack {
                            Text("Max Tokens")
                            Spacer()
                            TextField("Default", text: Binding(
                                get: { gen.maxTokens.map(String.init) ?? "" },
                                set: { str in
                                    appState.updateSelectedConversation { c in
                                        var g = c.generationOverride ?? appState.settings.defaultGeneration
                                        g.maxTokens = Int(str.trimmingCharacters(in: .whitespaces))
                                        c.generationOverride = g
                                    }
                                }
                            ))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 96)
                        }

                        if conv.generationOverride != nil {
                            Button("Reset to Defaults", role: .destructive) {
                                appState.updateSelectedConversation { $0.generationOverride = nil }
                            }
                        }
                    } header: {
                        Text("Generation Parameters")
                    }

                    Section("MCP Servers for This Chat") {
                        if appState.mcpManager.servers.isEmpty {
                            Text("No MCP servers configured. Add HTTP/SSE MCP servers in Settings.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(appState.mcpManager.servers) { srv in
                                let enabledForChat = !conv.disabledMCPServers.contains(srv.config.name)
                                Toggle(isOn: Binding(
                                    get: { enabledForChat },
                                    set: { isOn in
                                        appState.updateSelectedConversation { c in
                                            if isOn {
                                                c.disabledMCPServers.remove(srv.config.name)
                                            } else {
                                                c.disabledMCPServers.insert(srv.config.name)
                                            }
                                        }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(srv.config.name)
                                        Text("\(srv.tools.count) tools · \(srv.connectionState.label)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .disabled(!srv.connectionState.isConnected)
                            }
                        }
                    }

                    Section("Bot Gmail Access (\(bot.name))") {
                        if !bot.gmailAccess.enabled {
                            Text("Gmail access is disabled for this bot.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if gmailAccounts.isEmpty {
                            Text("No Gmail accounts authorized on this device.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(gmailAccounts) { acct in
                                HStack {
                                    Label(acct.label, systemImage: acct.accountType.iconName)
                                    Spacer()
                                    Text(acct.accountType.badgeText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    Section {
                        Button {
                            isCompacting = true
                            compactConfirmation = false
                            Task {
                                await appState.compactSelectedConversationNow()
                                isCompacting = false
                                compactHaptic += 1
                                compactConfirmation = true
                                try? await Task.sleep(for: .seconds(2.5))
                                compactConfirmation = false
                            }
                        } label: {
                            HStack {
                                if isCompacting {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Compacting Context...")
                                } else {
                                    Label("Compact Context Now", systemImage: "arrow.down.right.and.arrow.up.left")
                                }
                            }
                        }
                        .disabled(isCompacting || appState.isGenerating || conv.messages.isEmpty)
                        .sensoryFeedback(.success, trigger: compactHaptic)

                        if compactConfirmation {
                            Label("Conversation context compacted", systemImage: "checkmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(Color.emeraldAccent)
                        }
                    } header: {
                        Text("Context Window")
                    } footer: {
                        Text("Summarizes older messages and trims verbose MCP tool output to free up context tokens while keeping recent turns intact.")
                    }

                    Section("Export") {
                        ShareLink(
                            item: conv.exportMarkdown(),
                            subject: Text(conv.title),
                            message: Text("Exported from Emerald")
                        ) {
                            Label("Share as Markdown", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .navigationTitle("Chat Inspector")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            } else {
                ContentUnavailableView("No Chat Selected", systemImage: "slider.horizontal.3")
            }
        }
    }
}

// MARK: - MCP Resources & Prompts Picker Sheet

private struct IOSMCPAttachmentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    let conversationID: UUID

    enum PickerSegment: String, CaseIterable {
        case resources = "Resources"
        case prompts = "Prompts"
    }

    @State private var segment: PickerSegment = .resources
    @State private var selectedPromptForArgs: MCPPrompt?
    @State private var promptArgValues: [String: String] = [:]

    private var disabledServers: Set<String> {
        appState.conversations.first(where: { $0.id == conversationID })?.disabledMCPServers ?? []
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("MCP Section", selection: $segment) {
                    ForEach(PickerSegment.allCases, id: \.self) { seg in
                        Text(seg.rawValue).tag(seg)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if segment == .resources {
                    resourcesList
                } else {
                    promptsList
                }
            }
            .navigationTitle("MCP Attachments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(item: $selectedPromptForArgs) { prompt in
                promptArgumentsSheet(for: prompt)
            }
        }
    }

    @ViewBuilder
    private var resourcesList: some View {
        let resources = appState.mcpManager.activeResources(excluding: disabledServers)
        if resources.isEmpty {
            ContentUnavailableView(
                "No MCP Resources",
                systemImage: "cube.transparent",
                description: Text("Connect a Streamable HTTP/SSE MCP server in Settings to attach live resources.")
            )
        } else {
            List(resources) { resource in
                Button {
                    Task {
                        await appState.attachMCPResource(resource)
                        dismiss()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(resource.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(resource.serverName)
                                .font(.caption)
                                .foregroundStyle(Color.emeraldAccent)
                        }
                        Text(resource.uri)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let desc = resource.description, !desc.isEmpty {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ViewBuilder
    private var promptsList: some View {
        let prompts = appState.mcpManager.activePrompts(excluding: disabledServers)
        if prompts.isEmpty {
            ContentUnavailableView(
                "No MCP Prompts",
                systemImage: "text.badge.star",
                description: Text("Connect a Streamable HTTP/SSE MCP server that exposes prompt templates.")
            )
        } else {
            List(prompts) { prompt in
                Button {
                    if prompt.arguments.isEmpty {
                        Task {
                            await appState.applyMCPPrompt(prompt, arguments: [:])
                            dismiss()
                        }
                    } else {
                        promptArgValues = [:]
                        selectedPromptForArgs = prompt
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(prompt.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(prompt.serverName)
                                .font(.caption)
                                .foregroundStyle(Color.emeraldAccent)
                        }
                        if let desc = prompt.description, !desc.isEmpty {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func promptArgumentsSheet(for prompt: MCPPrompt) -> some View {
        NavigationStack {
            Form {
                if let desc = prompt.description, !desc.isEmpty {
                    Section {
                        Text(desc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Arguments") {
                    ForEach(prompt.arguments) { arg in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(arg.name)
                                    .font(.subheadline.weight(.medium))
                                if arg.required {
                                    Text("Required")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            TextField(arg.description ?? arg.name, text: Binding(
                                get: { promptArgValues[arg.name] ?? "" },
                                set: { promptArgValues[arg.name] = $0 }
                            ))
                        }
                    }
                }
            }
            .navigationTitle(prompt.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { selectedPromptForArgs = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert") {
                        let args = promptArgValues
                        selectedPromptForArgs = nil
                        Task {
                            await appState.applyMCPPrompt(prompt, arguments: args, sendImmediately: false)
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}
