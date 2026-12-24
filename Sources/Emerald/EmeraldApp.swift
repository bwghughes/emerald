import SwiftUI
import AppKit
import EmeraldCore

extension Notification.Name {
    static let emeraldFocusSearch = Notification.Name("emerald.focusSearch")
    static let emeraldToggleInspector = Notification.Name("emerald.toggleInspector")
    static let emeraldExportMarkdown = Notification.Name("emerald.exportMarkdown")
}

@main
struct EmeraldApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            MainView()
                .environment(appState)
                .environment(\.emeraldMetalShadersEnabled, appState.settings.enableMetalShaders)
                .tint(Color.emeraldAccent)
                .frame(minWidth: 820, minHeight: 560)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    appState.startBackgroundServices()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    Task {
                        await appState.shutdown()
                    }
                }
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") {
                    _ = appState.createNewConversation()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Export Conversation as Markdown...") {
                    NotificationCenter.default.post(name: .emeraldExportMarkdown, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }

            CommandMenu("Chat") {
                Button("Search Conversations") {
                    NotificationCenter.default.post(name: .emeraldFocusSearch, object: nil)
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Toggle Chat Inspector") {
                    NotificationCenter.default.post(name: .emeraldToggleInspector, object: nil)
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button("Scheduled Tasks...") {
                    appState.showSchedulesSheet = true
                }
                .keyboardShortcut("t", modifiers: .command)

                Divider()

                Button("Refresh Server Models & Status") {
                    Task {
                        await appState.pollTelemetryOnce()
                        await appState.refreshModelsForActiveProfile(silent: false)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Reconnect All MCP Servers") {
                    Task {
                        await appState.mcpManager.connectAllEnabled()
                    }
                }
            }
        }

        Settings {
            SettingsView()
                .environment(appState)
                .environment(\.emeraldMetalShadersEnabled, appState.settings.enableMetalShaders)
                .tint(Color.emeraldAccent)
        }
    }
}
