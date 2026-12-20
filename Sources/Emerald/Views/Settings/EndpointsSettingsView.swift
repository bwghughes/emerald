import SwiftUI
import AppKit
import EmeraldCore

struct EndpointsSettingsView: View {
    @Environment(AppState.self) private var appState

    @State private var selectedProfileID: UUID?
    @State private var apiKeyDraft: String = ""
    @State private var keyFeedback: String?
    @State private var keyFeedbackIsError: Bool = false
    @State private var testStatusMessage: String?
    @State private var testSucceeded: Bool?
    @State private var isTesting = false

    var body: some View {
        HSplitView {
            // Left column: Profile list
            VStack(spacing: 0) {
                List(selection: $selectedProfileID) {
                    ForEach(appState.settings.endpointProfiles) { profile in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(profile.id == appState.settings.activeProfileID ? Color.emeraldAccent : Color.secondary.opacity(0.3))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(profile.name)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                }
                                HStack(spacing: 4) {
                                    Text(profile.providerKind.shortBadge)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Color.emeraldAccent)
                                    if !profile.isOnDevice {
                                        Text("·")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                        Text(profile.normalizedBaseURL)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(profile.id)
                    }
                }
                .listStyle(.inset)

                Divider()

                HStack(spacing: 8) {
                    Menu {
                        Section("Cloud Frontier Providers") {
                            Button("Anthropic Claude") { addPreset(EndpointProfile.presetAnthropic()) }
                            Button("OpenAI") { addPreset(EndpointProfile.presetOpenAI()) }
                            Button("Google Gemini") { addPreset(EndpointProfile.presetGoogleGemini()) }
                            Button("OpenRouter") { addPreset(EndpointProfile.presetOpenRouter()) }
                        }
                        Divider()
                        Section("Local / On-Device") {
                            Button("Custom OpenAI-Compatible (minillm / Ollama / vLLM)") {
                                addPreset(EndpointProfile(
                                    name: "Custom Local Server",
                                    providerKind: .openAICompatible,
                                    baseURL: "http://localhost:11434",
                                    pollMinillmStatus: false
                                ))
                            }
                            Button("Apple Foundation Model (On-Device)") {
                                addPreset(EndpointProfile(
                                    name: "Apple Foundation Model (On-Device)",
                                    providerKind: .appleFoundationModel,
                                    selectedModel: OnDeviceFoundationModelClient.modelDisplayName,
                                    availableModels: [OnDeviceFoundationModelClient.modelDisplayName],
                                    pollMinillmStatus: false
                                ))
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Add Endpoint Profile Preset")

                    Button {
                        deleteSelectedProfile()
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(appState.settings.endpointProfiles.count <= 1 || selectedProfileID == nil)
                    .help("Delete Endpoint Profile")

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .frame(minWidth: 215, idealWidth: 235, maxWidth: 270)

            // Right column: Profile editor
            if let idx = selectedProfileIndex {
                profileEditor(index: idx)
            } else {
                ContentUnavailableView("Select an Endpoint Profile", systemImage: "server.rack")
            }
        }
        .onAppear {
            if selectedProfileID == nil {
                selectedProfileID = appState.settings.activeProfileID
            }
        }
    }

    private var selectedProfileIndex: Int? {
        guard let id = selectedProfileID else { return nil }
        return appState.settings.endpointProfiles.firstIndex(where: { $0.id == id })
    }

    @ViewBuilder
    private func profileEditor(index: Int) -> some View {
        let profile = appState.settings.endpointProfiles[index]
        let isActive = profile.id == appState.settings.activeProfileID
        let hasKey = appState.hasEndpointAPIKey(for: profile.id)
        let maskedKey = appState.endpointAPIKeyMaskedPreview(for: profile.id)

        Form {
            Section("Endpoint Configuration") {
                TextField("Profile Name", text: binding(index, \.name))

                Picker("Provider", selection: binding(index, \.providerKind)) {
                    ForEach(EndpointProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                if !profile.isOnDevice {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("Base URL (e.g. http://192.168.0.59:8080 or https://api.anthropic.com)", text: binding(index, \.baseURL))
                            .font(.body.monospaced())
                        if profile.providerKind == .anthropic,
                           let msgURL = EndpointURLNormalizer.anthropicMessagesURL(baseURL: profile.baseURL) {
                            Text("Messages API: \(msgURL.absoluteString)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        } else if let chatURL = EndpointURLNormalizer.chatCompletionsURL(baseURL: profile.baseURL) {
                            Text("Chat API: \(chatURL.absoluteString)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if profile.providerKind == .openAICompatible {
                        Toggle("Poll minillm /v1/status live telemetry", isOn: binding(index, \.pollMinillmStatus))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Runs 100% locally via Apple FoundationModels", systemImage: "sparkles")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.emeraldAccent)
                        Text("Uses macOS SystemLanguageModel.default on-device with zero network calls and native MCP tool calling. Requires macOS 26+ with Apple Intelligence enabled.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            if !profile.isOnDevice {
                Section("API Key (Stored in macOS Keychain)") {
                    HStack(spacing: 8) {
                        Image(systemName: hasKey ? "lock.shield.fill" : "key")
                            .foregroundStyle(hasKey ? Color.emeraldAccent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hasKey ? "API Key stored in device-only Keychain" : "No API Key stored (optional for local servers)")
                                .font(.callout.weight(.medium))
                            if let maskedKey {
                                Text("Keychain · \(maskedKey)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if hasKey {
                            Button("Remove", role: .destructive) {
                                appState.clearEndpointAPIKey(for: profile.id)
                                apiKeyDraft = ""
                                keyFeedback = "API key removed from Keychain."
                                keyFeedbackIsError = false
                            }
                            .controlSize(.small)
                        }
                    }

                    HStack(spacing: 8) {
                        SecureField(hasKey ? "Paste new API key to replace..." : "Paste API key...", text: $apiKeyDraft)
                            .textFieldStyle(.roundedBorder)
                        Button("Save Key") {
                            saveAPIKey(for: profile.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                        .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let fb = keyFeedback {
                        Label(fb, systemImage: keyFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(keyFeedbackIsError ? .red : Color.emeraldAccent)
                    }
                }
            }

            Section("Model Selection") {
                if !profile.isOnDevice {
                    if !profile.availableModels.isEmpty {
                        Picker("Discovered Models", selection: binding(index, \.selectedModel)) {
                            ForEach(profile.availableModels, id: \.self) { m in
                                Text(m).tag(m)
                            }
                        }
                    }

                    TextField("Model ID (manual override)", text: binding(index, \.selectedModel))
                        .font(.body.monospaced())
                }

                HStack(spacing: 10) {
                    Button {
                        testConnectionAndFetchModels(profileID: profile.id)
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(
                                profile.isOnDevice ? "Check Availability" : "Test & Fetch Models",
                                systemImage: profile.isOnDevice ? "checkmark.shield" : "arrow.triangle.2.circlepath"
                            )
                        }
                    }
                    .disabled(isTesting)

                    if !isActive {
                        Button("Set as Global Default") {
                            appState.settings.activeProfileID = profile.id
                            appState.saveSettings()
                            Task { await appState.pollTelemetryOnce() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                    } else {
                        Label("Global Default", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    }

                    Spacer()

                    if !profile.isOnDevice,
                       profile.providerKind == .openAICompatible,
                       let statusURL = EndpointURLNormalizer.statusWebURL(baseURL: profile.baseURL),
                       profile.pollMinillmStatus {
                        Button("Open /status") {
                            NSWorkspace.shared.open(statusURL)
                        }
                        .buttonStyle(.link)
                    }
                }

                if let msg = testStatusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: testSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(testSucceeded == true ? Color.emeraldAccent : .red)
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(testSucceeded == true ? Color.primary : Color.red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: selectedProfileID) { _, _ in
            testStatusMessage = nil
            testSucceeded = nil
            apiKeyDraft = ""
            keyFeedback = nil
        }
    }

    private func binding<T>(_ index: Int, _ keyPath: WritableKeyPath<EndpointProfile, T>) -> Binding<T> {
        Binding(
            get: { appState.settings.endpointProfiles[index][keyPath: keyPath] },
            set: { newValue in
                appState.settings.endpointProfiles[index][keyPath: keyPath] = newValue
                appState.saveSettings()
            }
        )
    }

    private func addPreset(_ profile: EndpointProfile) {
        appState.settings.endpointProfiles.append(profile)
        appState.saveSettings()
        appState.refreshKeychainTokenFlags()
        selectedProfileID = profile.id
    }

    private func deleteSelectedProfile() {
        guard let id = selectedProfileID, appState.settings.endpointProfiles.count > 1 else { return }
        appState.clearEndpointAPIKey(for: id)
        appState.settings.endpointProfiles.removeAll { $0.id == id }
        if appState.settings.activeProfileID == id {
            appState.settings.activeProfileID = appState.settings.endpointProfiles[0].id
        }
        // Clean up any bot pins referencing deleted profile
        for idx in appState.settings.bots.indices {
            if appState.settings.bots[idx].preferredProfileID == id {
                appState.settings.bots[idx].preferredProfileID = nil
            }
            if appState.settings.bots[idx].fallbackProfileID == id {
                appState.settings.bots[idx].fallbackProfileID = nil
            }
        }
        selectedProfileID = appState.settings.activeProfileID
        appState.saveSettings()
    }

    private func saveAPIKey(for profileID: UUID) {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try appState.saveEndpointAPIKey(trimmed, for: profileID)
            apiKeyDraft = ""
            keyFeedback = "API key saved securely in macOS Keychain."
            keyFeedbackIsError = false
        } catch {
            keyFeedback = error.localizedDescription
            keyFeedbackIsError = true
        }
    }

    private func testConnectionAndFetchModels(profileID: UUID) {
        isTesting = true
        testStatusMessage = nil
        Task {
            let result = await appState.refreshModels(for: profileID, silent: true)
            await appState.pollTelemetryOnce()
            isTesting = false
            switch result {
            case .success(let models):
                testSucceeded = true
                testStatusMessage = "Connected! Discovered \(models.count) model\(models.count == 1 ? "" : "s")."
            case .failure(let error):
                testSucceeded = false
                testStatusMessage = error.localizedDescription
            }
        }
    }
}
