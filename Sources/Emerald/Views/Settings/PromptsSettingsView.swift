import SwiftUI
import EmeraldCore

struct PromptsSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedPresetID: UUID?

    var body: some View {
        HSplitView {
            // Left: Presets list
            VStack(spacing: 0) {
                List(selection: $selectedPresetID) {
                    ForEach(appState.settings.systemPromptPresets) { preset in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name)
                                    .font(.callout.weight(.medium))
                                if preset.id == appState.settings.defaultSystemPromptPresetID {
                                    Text("Default for new chats")
                                        .font(.caption2)
                                        .foregroundStyle(Color.emeraldAccent)
                                }
                            }
                            Spacer()
                        }
                        .tag(preset.id)
                    }
                }
                .listStyle(.inset)

                Divider()

                HStack(spacing: 8) {
                    Button {
                        let newPreset = SystemPromptPreset(name: "New Preset", prompt: "You are a helpful assistant.")
                        appState.settings.systemPromptPresets.append(newPreset)
                        appState.saveSettings()
                        selectedPresetID = newPreset.id
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)

                    Button {
                        if let id = selectedPresetID, appState.settings.systemPromptPresets.count > 1 {
                            appState.settings.systemPromptPresets.removeAll { $0.id == id }
                            if appState.settings.defaultSystemPromptPresetID == id {
                                appState.settings.defaultSystemPromptPresetID = appState.settings.systemPromptPresets.first?.id
                            }
                            selectedPresetID = appState.settings.systemPromptPresets.first?.id
                            appState.saveSettings()
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(appState.settings.systemPromptPresets.count <= 1 || selectedPresetID == nil)

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .frame(minWidth: 190, idealWidth: 210, maxWidth: 240)

            // Right: Preset editor + Default generation params
            Form {
                if let idx = selectedPresetIndex {
                    let preset = appState.settings.systemPromptPresets[idx]
                    Section("System Prompt Preset") {
                        TextField("Preset Name", text: Binding(
                            get: { appState.settings.systemPromptPresets[idx].name },
                            set: {
                                appState.settings.systemPromptPresets[idx].name = $0
                                appState.saveSettings()
                            }
                        ))

                        TextEditor(text: Binding(
                            get: { appState.settings.systemPromptPresets[idx].prompt },
                            set: {
                                appState.settings.systemPromptPresets[idx].prompt = $0
                                appState.saveSettings()
                            }
                        ))
                        .font(.body)
                        .frame(height: 110)

                        HStack {
                            if preset.id == appState.settings.defaultSystemPromptPresetID {
                                Label("Default Preset", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.emeraldAccent)
                            } else {
                                Button("Set as Default for New Chats") {
                                    appState.settings.defaultSystemPromptPresetID = preset.id
                                    appState.saveSettings()
                                }
                            }
                            Spacer()
                        }
                    }
                }

                Section("Default Generation Parameters") {
                    HStack {
                        Text("Temperature")
                        Spacer()
                        Slider(value: Binding(
                            get: { appState.settings.defaultGeneration.temperature },
                            set: {
                                appState.settings.defaultGeneration.temperature = $0
                                appState.saveSettings()
                            }
                        ), in: 0...2, step: 0.05)
                        .frame(width: 180)
                        Text(String(format: "%.2f", appState.settings.defaultGeneration.temperature))
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }

                    HStack {
                        Text("Top P")
                        Spacer()
                        Slider(value: Binding(
                            get: { appState.settings.defaultGeneration.topP },
                            set: {
                                appState.settings.defaultGeneration.topP = $0
                                appState.saveSettings()
                            }
                        ), in: 0.05...1, step: 0.05)
                        .frame(width: 180)
                        Text(String(format: "%.2f", appState.settings.defaultGeneration.topP))
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }

                    TextField("Max Tokens (blank = server default)", text: Binding(
                        get: { appState.settings.defaultGeneration.maxTokens.map(String.init) ?? "" },
                        set: {
                            appState.settings.defaultGeneration.maxTokens = Int($0.trimmingCharacters(in: .whitespaces))
                            appState.saveSettings()
                        }
                    ))

                    Stepper(
                        "Max MCP tool turns per message: \(appState.settings.defaultGeneration.maxToolIterations)",
                        value: Binding(
                            get: { appState.settings.defaultGeneration.maxToolIterations },
                            set: {
                                appState.settings.defaultGeneration.maxToolIterations = $0
                                appState.saveSettings()
                            }
                        ),
                        in: 1...30
                    )
                }
            }
            .formStyle(.grouped)
        }
        .onAppear {
            if selectedPresetID == nil {
                selectedPresetID = appState.settings.defaultSystemPromptPresetID
                    ?? appState.settings.systemPromptPresets.first?.id
            }
        }
    }

    private var selectedPresetIndex: Int? {
        guard let id = selectedPresetID else { return nil }
        return appState.settings.systemPromptPresets.firstIndex(where: { $0.id == id })
    }
}
