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
                    ChatWelcomeView(bot: appState.activeBot) { prompt in
                        appState.composerText = prompt
                        appState.sendCurrentComposer()
                    }
                    .onAppear { installStarterHotkeyMonitor() }
                    .onDisappear { removeStarterHotkeyMonitor() }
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
                            .frame(maxWidth: 740)
                            .padding(.horizontal, 20)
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

            ComposerView()
                .frame(maxWidth: 740)
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 20)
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
