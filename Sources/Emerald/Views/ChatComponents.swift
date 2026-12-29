import SwiftUI
import EmeraldCore

/// Shared by the Mac and iOS app targets.
struct ChatWelcomeView: View {
    @Environment(AppState.self) private var appState
    let bot: BotConfig
    let send: (String) -> Void

    var body: some View {
        let starters = bot.starterPrompts.isEmpty ? BotConfig.defaultGeneralBot().starterPrompts : bot.starterPrompts
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 16) {
                    EmeraldGemEmblemView(
                        systemImage: bot.iconName,
                        size: 56,
                        isActive: appState.isGenerating || appState.activeRelayJobStatusText != nil
                    )
                    .accessibilityHidden(true)

                    VStack(spacing: 8) {
                        Text(title)
                            .font(.largeTitle.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        accountInfo
                    }
                    .multilineTextAlignment(.center)
                }

                VStack(spacing: 0) {
                    ForEach(Array(starters.enumerated()), id: \.element.id) { index, starter in
                        if index > 0 {
                            Divider().padding(.leading, 50)
                        }
                        StarterButton(starter: starter, number: index + 1) {
                            send(starter.prompt)
                        }
                    }
                }
                .background(Color.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 18))
            }
            .frame(maxWidth: 410)
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var title: String {
        bot.id == BotConfig.generalBotID && bot.name == "General" ? "How can I help?" : bot.name
    }

    @ViewBuilder
    private var accountInfo: some View {
        if bot.kind == .banking {
            if appState.hasStarlingToken(for: bot.id) {
                let space = bot.starlingSettings?.watchedSpaceName ?? "Monthly Bills"
                let payday = bot.starlingSettings?.paydayDay ?? 26
                let day = NumberFormatter.localizedString(from: NSNumber(value: payday), number: .ordinal)
                Text("\(space) · Payday on the \(day)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                setupButton("Connect Starling Bank", icon: "key")
            }
        } else if bot.kind == .mail {
            let accounts = appState.authorizedGmailAccounts(for: bot)
            if accounts.isEmpty {
                setupButton("Set Up Gmail", icon: "envelope")
            } else {
                Text(accounts.map(\.label).joined(separator: ", "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func setupButton(_ title: String, icon: String) -> some View {
        Button {
            appState.botSettingsSheetTargetID = bot.id
        } label: {
            Label(title, systemImage: icon)
                .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(Color.emeraldAccent)
    }
}

private struct StarterButton: View {
    let starter: BotStarterPrompt
    let number: Int
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: starter.icon)
                    .foregroundStyle(Color.emeraldAccent)
                    .frame(width: 22)
                Text(starter.title)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                #if os(macOS)
                if number <= 9 {
                    Text("⌘\(number)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                #else
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.tertiary)
                #endif
            }
            .font(.body.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
            .background(hovering ? Color.primary.opacity(0.055) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Send: \(starter.prompt)")
        .help(starter.prompt)
        .onHover { hovering = $0 }
        #if os(iOS)
        .contextMenu {
            Button("Send", systemImage: "arrow.up.circle", action: action)
        } preview: {
            Text(starter.prompt).padding()
        }
        #endif
    }
}

// MARK: - Shared Conversation Row

struct ConversationRow: View {
    let conversation: Conversation

    private var previewText: String {
        if let lastVisible = conversation.messages.last(where: {
            ($0.role == .user || $0.role == .assistant) && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            let preview = String(lastVisible.content.prefix(200))
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if lastVisible.role == .assistant,
               let markdown = try? AttributedString(markdown: preview) {
                return String(markdown.characters)
            }
            return preview
        }
        return "No messages yet"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(conversation.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Self.formattedTimestamp(conversation.updatedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
            }

            Text(previewText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                #if os(macOS)
                .lineLimit(1)
                #else
                .lineLimit(2)
                #endif
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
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

// MARK: - Conversation

struct UserMessageBubble: View {
    let content: String

    var body: some View {
        Text(content)
            .font(.body)
            .lineSpacing(3)
            .textSelection(.enabled)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.emeraldAccent.opacity(0.13), in: RoundedRectangle(cornerRadius: 18))
    }
}
