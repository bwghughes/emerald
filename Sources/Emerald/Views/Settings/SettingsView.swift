import SwiftUI
import AppKit
import EmeraldCore

struct SettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        TabView {
            BotsSettingsView()
                .tabItem {
                    Label("Bots", systemImage: "cpu.fill")
                }

            GmailSettingsView()
                .tabItem {
                    Label("Email (Gmail)", systemImage: "envelope.badge.fill")
                }

            SchedulesSettingsView()
                .tabItem {
                    Label("Schedules", systemImage: "clock.badge.checkmark")
                }

            EndpointsSettingsView()
                .tabItem {
                    Label("Models & Endpoints", systemImage: "server.rack")
                }

            MCPSettingsView()
                .tabItem {
                    Label("MCP Servers", systemImage: "puzzlepiece.extension")
                }

            PromptsSettingsView()
                .tabItem {
                    Label("Prompts & Defaults", systemImage: "text.bubble")
                }

            AgentBrainSettingsView()
                .tabItem {
                    Label("Agent Brain", systemImage: "brain.head.profile")
                }

            SyncSettingsView()
                .tabItem {
                    Label("Sync", systemImage: "icloud.and.arrow.up.fill")
                }

            GeneralSettingsView()
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
        }
        .frame(width: 820, height: 600)
    }
}

struct GeneralSettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        Form {
            Section("Chat Display") {
                Toggle("Show collapsible Thinking blocks for reasoning tokens", isOn: Binding(
                    get: { appState.settings.showThinkingBlocks },
                    set: {
                        appState.settings.showThinkingBlocks = $0
                        appState.saveSettings()
                    }
                ))

                Toggle("Expand Thinking blocks by default", isOn: Binding(
                    get: { appState.settings.expandThinkingByDefault },
                    set: {
                        appState.settings.expandThinkingByDefault = $0
                        appState.saveSettings()
                    }
                ))
                .disabled(!appState.settings.showThinkingBlocks)

                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Enable Metal GPU shaders & visual effects", isOn: Binding(
                        get: { appState.settings.enableMetalShaders },
                        set: {
                            appState.settings.enableMetalShaders = $0
                            appState.saveSettings()
                        }
                    ))
                    Text("macOS Reduce Motion accessibility settings are always respected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Live Telemetry") {
                Toggle("Show live server status pill in toolbar", isOn: Binding(
                    get: { appState.settings.showServerStatusPill },
                    set: {
                        appState.settings.showServerStatusPill = $0
                        appState.saveSettings()
                    }
                ))

                HStack {
                    Text("Status poll interval")
                    Spacer()
                    Slider(value: Binding(
                        get: { appState.settings.statusPollIntervalSeconds },
                        set: {
                            appState.settings.statusPollIntervalSeconds = $0
                            appState.saveSettings()
                        }
                    ), in: 2...30, step: 1)
                    .frame(width: 180)
                    Text("\(Int(appState.settings.statusPollIntervalSeconds))s")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }
            }

            Section("Local Storage") {
                LabeledContent("App Data Folder") {
                    HStack(spacing: 8) {
                        Text(appState.store.baseDirectory.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([appState.store.baseDirectory])
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
