import SwiftUI
import AppKit
import EmeraldCore

struct EndpointsSettingsView: View {
    @Environment(AppState.self) private var appState

    @State private var selectedProfileID: UUID?
    @State private var testStatusMessage: String?
    @State private var testSucceeded: Bool?
    @State private var isTesting = false
    @State private var showAPIKey = false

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
                                Text(profile.name)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                Text(profile.normalizedBaseURL)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(profile.id)
                    }
                }
                .listStyle(.inset)

                Divider()

                HStack(spacing: 8) {
                    Button {
                        addNewProfile()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Add Endpoint Profile")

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
            .frame(minWidth: 200, idealWidth: 220, maxWidth: 250)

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
                        TextField("Base URL (e.g. http://192.168.0.59:8080)", text: binding(index, \.baseURL))
                            .font(.body.monospaced())
                        if let chatURL = EndpointURLNormalizer.chatCompletionsURL(baseURL: profile.baseURL) {
                            Text("Chat API: \(chatURL.absoluteString)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        if showAPIKey {
                            TextField("API Key (optional)", text: binding(index, \.apiKey))
                        } else {
                            SecureField("API Key (optional)", text: binding(index, \.apiKey))
                        }
                        Button {
                            showAPIKey.toggle()
                        } label: {
                            Image(systemName: showAPIKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }

                    Toggle("Poll minillm /v1/status live telemetry", isOn: binding(index, \.pollMinillmStatus))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Runs 100% locally via Apple FoundationModels", systemImage: "sparkles")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.emeraldAccent)
                        Text("Uses macOS SystemLanguageModel.default on-device with zero network calls and native MCP tool calling (including Starling Banking tools). Requires macOS 26+ with Apple Intelligence enabled.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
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
                        Button("Set as Active Endpoint") {
                            appState.selectActiveProfile(id: profile.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                    } else {
                        Label("Active Endpoint", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    }

                    Spacer()

                    if !profile.isOnDevice,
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

    private func addNewProfile() {
        let newProfile = EndpointProfile(
            name: "New OpenAI Endpoint",
            baseURL: "http://localhost:11434",
            apiKey: "",
            selectedModel: "",
            availableModels: [],
            pollMinillmStatus: false
        )
        appState.settings.endpointProfiles.append(newProfile)
        appState.saveSettings()
        selectedProfileID = newProfile.id
    }

    private func deleteSelectedProfile() {
        guard let id = selectedProfileID, appState.settings.endpointProfiles.count > 1 else { return }
        appState.settings.endpointProfiles.removeAll { $0.id == id }
        if appState.settings.activeProfileID == id {
            appState.settings.activeProfileID = appState.settings.endpointProfiles[0].id
        }
        selectedProfileID = appState.settings.activeProfileID
        appState.saveSettings()
    }

    private func testConnectionAndFetchModels(profileID: UUID) {
        isTesting = true
        testStatusMessage = nil
        Task {
            let result = await appState.refreshModels(for: profileID, silent: true)
            if profileID == appState.settings.activeProfileID {
                await appState.pollTelemetryOnce()
            }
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
