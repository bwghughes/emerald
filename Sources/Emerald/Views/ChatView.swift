import SwiftUI
import EmeraldCore

struct ChatView: View {
    @Environment(AppState.self) private var appState

    @State private var bottomAnchorID = "emerald-chat-bottom-anchor"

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
        let toolsCount = appState.mcpManager.activeTools(excluding: conversation.disabledMCPServers).count
        let isBanking = bot.kind == .banking
        let needsStarlingToken = isBanking && !appState.hasStarlingToken(for: bot.id)

        return ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 40)

                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.emeraldAccent, Color.emeraldAccent.opacity(0.65)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 56, height: 56)
                        .shadow(color: Color.emeraldAccent.opacity(0.3), radius: 12, y: 4)
                    Image(systemName: bot.iconName)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 6) {
                    Text(isBanking ? "Emerald Banking" : bot.name)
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
                    } else if toolsCount > 0 {
                        Text("\(toolsCount) MCP tool\(toolsCount == 1 ? "" : "s") ready")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    }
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
                    ForEach(starters) { starter in
                        StarterCard(
                            icon: starter.icon,
                            title: starter.title,
                            prompt: starter.prompt
                        )
                    }
                }
                .frame(maxWidth: 560)
                .padding(.top, 4)

                Spacer(minLength: 24)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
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
    let icon: String
    let title: String
    let prompt: String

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
                }
                Text(prompt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
