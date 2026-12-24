import SwiftUI
import AppKit
import EmeraldCore

struct ChatView: View {
    @Environment(AppState.self) private var appState

    @State private var bottomAnchorID = "emerald-chat-bottom-anchor"
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            // Transient banner error
            if let banner = appState.transientBannerError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(banner)
                        .font(.callout)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        appState.transientBannerError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }

            if let conversation = appState.selectedConversation {
                let visibleMessages = conversation.messages.filter { $0.role == .user || $0.role == .assistant }

                if visibleMessages.isEmpty {
                    emptyStateView(conversation: conversation)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 20) {
                                ForEach(Array(visibleMessages.enumerated()), id: \.element.id) { idx, message in
                                    MessageBubbleView(
                                        message: message,
                                        isLastMessage: idx == visibleMessages.count - 1
                                    )
                                    .id(message.id)
                                }
                                Color.clear
                                    .frame(height: 8)
                                    .id(bottomAnchorID)
                            }
                            .frame(maxWidth: 840)
                            .padding(.horizontal, 24)
                            .padding(.top, 20)
                            .padding(.bottom, 12)
                            .frame(maxWidth: .infinity)
                        }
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
            } else {
                ContentUnavailableView("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
            }

            // Composer docked cleanly at bottom
            VStack(spacing: 0) {
                ComposerView()
                    .frame(maxWidth: 840)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func emptyStateView(conversation: Conversation) -> some View {
        let bot = appState.activeBot
        let profile = appState.effectiveProfile(for: conversation)
        let model = appState.effectiveModel(for: conversation)
        let toolsCount = appState.effectiveTools(for: conversation).count
        let isBanking = bot.kind == .banking
        let isMail = bot.kind == .mail
        let needsStarlingToken = isBanking && !appState.hasStarlingToken(for: bot.id)
        let authorizedGmail = appState.authorizedGmailAccounts(for: bot)
        let needsGmailSetup = isMail && authorizedGmail.isEmpty

        return ScrollView {
            ZStack(alignment: .top) {
                if appState.settings.enableMetalShaders {
                    let auraMode: EmeraldShaderVisualMode = appState.activeRelayJobStatusText != nil
                        ? .relaying
                        : (appState.isGenerating ? .streaming : .idle)
                    EmeraldAmbientAuraView(mode: auraMode, enabled: appState.settings.enableMetalShaders)
                        .frame(maxWidth: 680)
                        .frame(height: 260)
                        .mask(
                            RadialGradient(
                                colors: [.white, .white.opacity(0.65), .clear],
                                center: .center,
                                startRadius: 20,
                                endRadius: 300
                            )
                        )
                        .allowsHitTesting(false)
                }

                VStack(spacing: 20) {
                    Spacer(minLength: 40)

                    EmeraldGemEmblemView(
                        systemImage: bot.iconName,
                        size: 62,
                        isActive: appState.isGenerating || appState.activeRelayJobStatusText != nil,
                        enabled: appState.settings.enableMetalShaders
                    )

                VStack(spacing: 6) {
                    Text(isBanking ? "Emerald Banking" : (isMail ? "Emerald Mail" : bot.name))
                        .font(.largeTitle.weight(.semibold))
                    Text("\(profile.name) · \(model.replacingOccurrences(of: ".gguf", with: ""))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if isBanking {
                        let space = bot.starlingSettings?.watchedSpaceName ?? "Monthly Bills"
                        let payday = bot.starlingSettings?.paydayDay ?? 26
                        Text("Starling Pot Watch · \(space) · Payday \(payday)th · \(toolsCount) MCP tool\(toolsCount == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    } else if !authorizedGmail.isEmpty {
                        let names = authorizedGmail.map(\.label).joined(separator: ", ")
                        Text("Google Mail: \(names) · \(toolsCount) MCP tool\(toolsCount == 1 ? "" : "s") ready")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    } else if toolsCount > 0 {
                        Text("\(toolsCount) MCP tool\(toolsCount == 1 ? "" : "s") ready")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    }
                }

                if needsGmailSetup {
                    HStack(spacing: 12) {
                        Image(systemName: "envelope.badge.fill")
                            .font(.title3)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Connect Personal & Google Workspace Gmail")
                                .font(.callout.weight(.semibold))
                            Text("Add your Google accounts once in Settings → Email (Gmail), then share them across any Bot with per-bot permissions.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Configure Gmail...") {
                            appState.botSettingsSheetTargetID = bot.id
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                    }
                    .padding(14)
                    .frame(maxWidth: 560)
                    .background(Color.orange.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
                    )
                }

                if needsStarlingToken {
                    HStack(spacing: 12) {
                        Image(systemName: "key.fill")
                            .font(.title3)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Connect your Starling Bank account")
                                .font(.callout.weight(.semibold))
                            Text("Add your read-only Personal Access Token in Banking Bot Settings (stored device-only in macOS Keychain).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Configure Token...") {
                            appState.botSettingsSheetTargetID = bot.id
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                    }
                    .padding(14)
                    .frame(maxWidth: 560)
                    .background(Color.orange.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
                    )
                }

                let starters = bot.starterPrompts.isEmpty ? BotConfig.defaultGeneralBot().starterPrompts : bot.starterPrompts
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(Array(starters.enumerated()), id: \.element.id) { idx, starter in
                        StarterCard(
                            hotkeyNumber: idx < 9 ? idx + 1 : nil,
                            icon: starter.icon,
                            title: starter.title,
                            prompt: starter.prompt
                        )
                    }
                }
                .frame(maxWidth: 560)
                .padding(.top, 4)

                if !starters.isEmpty {
                    Text("Press 1–\(min(starters.count, 9)) (or ⌘1–⌘\(min(starters.count, 9))) to run a starter prompt")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 24)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            }
        }
        .onAppear {
            installStarterHotkeyMonitor()
        }
        .onDisappear {
            removeStarterHotkeyMonitor()
        }
    }

    private func installStarterHotkeyMonitor() {
        removeStarterHotkeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleStarterKeyEvent(event)
        }
    }

    private func removeStarterHotkeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleStarterKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard !appState.isGenerating,
              appState.botSettingsSheetTargetID == nil,
              event.window == NSApp.mainWindow,
              let conv = appState.selectedConversation,
              conv.messages.filter({ $0.role == .user || $0.role == .assistant }).isEmpty else {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isBareDigit = modifiers.isEmpty
        let isCmdDigit = modifiers == .command
        guard isBareDigit || isCmdDigit else { return event }

        guard let chars = event.charactersIgnoringModifiers,
              chars.count == 1,
              let digit = Int(chars),
              (1...9).contains(digit) else {
            return event
        }

        let bot = appState.activeBot
        let starters = bot.starterPrompts.isEmpty ? BotConfig.defaultGeneralBot().starterPrompts : bot.starterPrompts
        let index = digit - 1
        guard starters.indices.contains(index) else { return event }

        // For bare 1-6 presses, don't hijack typing if user is in Search or has already typed into the composer.
        if isBareDigit {
            if let responder = event.window?.firstResponder as? NSTextView {
                // Only allow bare 1-6 if this is our empty composer; don't intercept SearchField or non-empty text views
                if !(responder is SubmittingNSTextView) || !responder.string.isEmpty {
                    return event
                }
            }
        }

        appState.composerText = starters[index].prompt
        appState.sendCurrentComposer()
        return nil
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

private struct StarterCard: View {
    @Environment(AppState.self) private var appState
    let hotkeyNumber: Int?
    let icon: String
    let title: String
    let prompt: String

    @State private var isHovering = false

    var body: some View {
        Button {
            appState.composerText = prompt
            appState.sendCurrentComposer()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundStyle(Color.emeraldAccent)
                    Text(title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let num = hotkeyNumber {
                        Text("\(num)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(isHovering ? Color.emeraldAccent : .secondary)
                            .frame(width: 20, height: 20)
                            .background(
                                isHovering
                                    ? Color.emeraldAccent.opacity(0.16)
                                    : Color.primary.opacity(0.06)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(
                                        isHovering ? Color.emeraldAccent.opacity(0.4) : Color.primary.opacity(0.14),
                                        lineWidth: 1
                                    )
                            )
                    }
                }
                Text(prompt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovering ? Color.emeraldAccent.opacity(0.06) : Color.primary.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isHovering ? Color.emeraldAccent.opacity(0.32) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
