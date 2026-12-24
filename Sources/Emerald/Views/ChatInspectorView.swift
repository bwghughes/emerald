import SwiftUI
import EmeraldCore

struct ChatInspectorView: View {
    @Environment(AppState.self) private var appState
    @State private var isCompacting: Bool = false

    var body: some View {
        if let conv = appState.selectedConversation {
            let gen = appState.effectiveGeneration(for: conv)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // System Prompt & Presets
                    VStack(alignment: .leading, spacing: 8) {
                        Text("System Prompt")
                            .font(.headline)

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
                        .frame(height: 110)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    }

                    Divider()

                    // Generation Parameters (Per-Chat Override)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Generation Parameters")
                                .font(.headline)
                            Spacer()
                            if conv.generationOverride != nil {
                                Button("Reset") {
                                    appState.updateSelectedConversation { $0.generationOverride = nil }
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Temperature")
                                    .font(.caption)
                                Spacer()
                                Text(String(format: "%.2f", gen.temperature))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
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
                                    .font(.caption)
                                Spacer()
                                Text(String(format: "%.2f", gen.topP))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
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
                                .font(.caption)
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
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                        }
                    }

                    Divider()

                    // Context Window & Compaction
                    VStack(alignment: .leading, spacing: 8) {
                        let sysPrompt = appState.effectiveSystemPrompt(for: conv)
                        let estTokens = ContextCompactor.estimateTokens(systemPrompt: sysPrompt, messages: conv.messages)
                        let ctxWindow = ContextCompactor.effectiveContextWindow(
                            telemetry: appState.telemetryState,
                            fallback: appState.settings.contextBudget.defaultContextWindowTokens
                        )

                        HStack {
                            Text("Context Window")
                                .font(.headline)
                            Spacer()
                            Text("~\(estTokens) / \(ctxWindow)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        ProgressView(value: min(1.0, Double(estTokens) / Double(max(1, ctxWindow))))
                            .tint(Double(estTokens) / Double(max(1, ctxWindow)) >= appState.settings.contextBudget.compactTriggerRatio ? .orange : Color.emeraldAccent)

                        Button {
                            isCompacting = true
                            Task {
                                await appState.compactSelectedConversationNow()
                                isCompacting = false
                            }
                        } label: {
                            if isCompacting {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Compacting Context...")
                                }
                            } else {
                                Label("Compact Context Now", systemImage: "arrow.down.right.and.arrow.up.left")
                            }
                        }
                        .controlSize(.small)
                        .disabled(isCompacting || appState.isGenerating || conv.messages.count <= 2)

                        if let summary = appState.lastCompactionSummary {
                            Text(summary)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    // Active Gmail Accounts for This Bot
                    VStack(alignment: .leading, spacing: 8) {
                        let activeBot = appState.bot(for: conv)
                        let accounts = appState.authorizedGmailAccounts(for: activeBot)
                        HStack {
                            Text("Gmail Accounts (This Bot)")
                                .font(.headline)
                            Spacer()
                            Button("Configure") {
                                appState.botSettingsSheetTargetID = activeBot.id
                            }
                            .font(.caption)
                            .buttonStyle(.borderless)
                        }

                        if !activeBot.gmailAccess.enabled {
                            Text("Gmail access is disabled for '\(activeBot.name)'. Enable it in Bot Settings.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if accounts.isEmpty {
                            Text("No Gmail accounts signed in yet. Add Personal or Workspace accounts in Settings → Email (Gmail).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(accounts) { acct in
                                HStack(spacing: 6) {
                                    Image(systemName: acct.accountType.iconName)
                                        .font(.caption)
                                        .foregroundStyle(Color.emeraldAccent)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(acct.label)
                                            .font(.callout.weight(.medium))
                                        Text(acct.emailAddress)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(acct.accountType.badgeText)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(activeBot.gmailAccess.allowWriteTools ? "Bot permission: Read & Draft/Write" : "Bot permission: Read-Only")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    // Per-Chat MCP Server Toggles
                    VStack(alignment: .leading, spacing: 8) {
                        Text("MCP Servers for This Chat")
                            .font(.headline)

                        if appState.mcpManager.servers.isEmpty {
                            Text("No MCP servers configured. Add them in Settings (⌘,).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(appState.mcpManager.servers) { srv in
                                let enabledForChat = !conv.disabledMCPServers.contains(srv.config.name)
                                HStack {
                                    Circle()
                                        .fill(srv.connectionState.isConnected ? Color.emeraldAccent : Color.secondary.opacity(0.4))
                                        .frame(width: 7, height: 7)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(srv.config.name)
                                            .font(.callout)
                                        Text("\(srv.tools.count) tools · \(srv.resources.count) res · \(srv.prompts.count) prompts")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Toggle("", isOn: Binding(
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
                                    ))
                                    .labelsHidden()
                                    .disabled(!srv.connectionState.isConnected)
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        } else {
            ContentUnavailableView("No Chat Selected", systemImage: "slider.horizontal.3")
        }
    }
}
