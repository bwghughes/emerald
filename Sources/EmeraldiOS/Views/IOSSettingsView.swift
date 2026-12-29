import SwiftUI
import UIKit
import EmeraldCore
import EmeraldUI

// MARK: - Settings Root (Native Inset-Grouped Form)

struct IOSSettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            Form {
                Section("Sync & Cloud") {
                    NavigationLink {
                        IOSCloudflareSyncSettingsView()
                    } label: {
                        settingsRowLabel(
                            icon: "arrow.triangle.2.circlepath.cloud.fill",
                            color: Color.emeraldAccent,
                            title: "Cloudflare Sync",
                            detail: syncStatusSummary
                        )
                    }
                }

                Section("Models & Tools") {
                    NavigationLink {
                        IOSEndpointsSettingsView()
                    } label: {
                        settingsRowLabel(
                            icon: "server.rack",
                            color: .blue,
                            title: "Models & Endpoints",
                            detail: appState.settings.activeProfile.name
                        )
                    }

                    NavigationLink {
                        IOSMCPSettingsView()
                    } label: {
                        let connected = appState.mcpManager.connectedServerCount
                        settingsRowLabel(
                            icon: "puzzlepiece.extension.fill",
                            color: .purple,
                            title: "MCP Servers",
                            detail: connected > 0 ? "\(connected) connected" : "\(appState.mcpManager.servers.count) configured"
                        )
                    }

                    NavigationLink {
                        IOSGmailSettingsView()
                    } label: {
                        let total = appState.settings.gmailAccounts.count
                        settingsRowLabel(
                            icon: "envelope.badge.fill",
                            color: .red,
                            title: "Email (Gmail)",
                            detail: total == 0 ? "Not set up" : "\(total) account\(total == 1 ? "" : "s")"
                        )
                    }
                }

                Section("Agent Brain") {
                    NavigationLink {
                        IOSMemorySettingsView()
                    } label: {
                        let docCount = appState.memoryDocuments.count
                        settingsRowLabel(
                            icon: "brain.head.profile",
                            color: .teal,
                            title: "Memory & Standing Orders",
                            detail: docCount == 0 ? "Plain Markdown" : "\(docCount) synced document\(docCount == 1 ? "" : "s")"
                        )
                    }

                    NavigationLink {
                        IOSAgentControlsSettingsView()
                    } label: {
                        let ruleCount = appState.settings.toolPermissionRules.filter(\.isEnabled).count
                        let compactLabel = appState.settings.contextBudget.autoCompactEnabled ? "Auto-compact on" : "Manual compact"
                        settingsRowLabel(
                            icon: "shield.lefthalf.filled",
                            color: .indigo,
                            title: "Agent Controls & Safety",
                            detail: "\(compactLabel) · \(ruleCount) rule\(ruleCount == 1 ? "" : "s")"
                        )
                    }
                }

                Section("Preferences") {
                    NavigationLink {
                        IOSDisplayDefaultsSettingsView()
                    } label: {
                        settingsRowLabel(
                            icon: "text.bubble.fill",
                            color: .orange,
                            title: "Display & Defaults",
                            detail: "Thinking, temperature & prompts"
                        )
                    }
                }

                Section {
                    LabeledContent("Version", value: "1.0.0")
                    LabeledContent("Storage", value: "Device-Only Keychain")
                } footer: {
                    Text("API keys, Starling Bank PATs, Gmail OAuth tokens, and sync secrets are stored exclusively in this device's Keychain and never leave your device unencrypted.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    private var syncStatusSummary: String {
        guard appState.settings.syncConfig.isEnabled else { return "Off" }
        switch appState.syncStatus {
        case .syncing:
            return "Syncing..."
        case .failed:
            return "Error"
        case .succeeded:
            return "Synced"
        case .idle:
            return appState.settings.syncConfig.lastSuccessfulSyncAt != nil ? "Enabled" : "Ready"
        }
    }

    private func settingsRowLabel(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color)
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 1. Cloudflare Sync Settings

private struct IOSCloudflareSyncSettingsView: View {
    @Environment(AppState.self) private var appState

    @State private var tokenDraft: String = ""
    @State private var tokenFeedback: String?
    @State private var tokenFeedbackIsError: Bool = false

    @State private var passphraseDraft: String = ""
    @State private var passphraseFeedback: String?
    @State private var passphraseFeedbackIsError: Bool = false

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testSucceeded: Bool?
    @State private var syncHaptic: Int = 0
    @State private var isRefreshingJobs: Bool = false

    private let intervalOptions: [(label: String, seconds: Double)] = [
        ("30 seconds", 30),
        ("1 minute", 60),
        ("2 minutes", 120),
        ("5 minutes", 300),
        ("15 minutes", 900)
    ]

    private let relayPollOptions: [(label: String, seconds: Double)] = [
        ("2 seconds", 2),
        ("3 seconds", 3),
        ("5 seconds", 5),
        ("10 seconds", 10),
        ("30 seconds", 30)
    ]

    var body: some View {
        Form {
            Section {
                Toggle("Enable Cloudflare Sync", isOn: Binding(
                    get: { appState.settings.syncConfig.isEnabled },
                    set: { newValue in
                        appState.settings.syncConfig.isEnabled = newValue
                        appState.saveSettings()
                    }
                ))

                syncStatusRow

                if let lastSync = appState.settings.syncConfig.lastSuccessfulSyncAt {
                    LabeledContent("Last Synced") {
                        Text(lastSync.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Sync Status")
            }

            Section {
                TextField("Worker Base URL (https://...)", text: Binding(
                    get: { appState.settings.syncConfig.workerBaseURL },
                    set: { newValue in
                        appState.settings.syncConfig.workerBaseURL = newValue
                        appState.saveSettings()
                    }
                ))
                .font(.body.monospaced())
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField("Device Name", text: Binding(
                    get: { appState.settings.syncConfig.deviceName },
                    set: { newValue in
                        appState.settings.syncConfig.deviceName = newValue
                        appState.saveSettings()
                    }
                ))

                Picker("Auto-Sync Interval", selection: Binding(
                    get: { appState.settings.syncConfig.autoSyncIntervalSeconds },
                    set: { newValue in
                        appState.settings.syncConfig.autoSyncIntervalSeconds = newValue
                        appState.saveSettings()
                    }
                )) {
                    ForEach(intervalOptions, id: \.seconds) { option in
                        Text(option.label).tag(option.seconds)
                    }
                }
            } header: {
                Text("Worker Endpoint")
            }

            Section {
                HStack(spacing: 10) {
                    Image(systemName: appState.hasSyncToken ? "lock.shield.fill" : "key.fill")
                        .foregroundStyle(appState.hasSyncToken ? Color.emeraldAccent : .orange)
                    Text(appState.hasSyncToken ? "Bearer Token Stored in Keychain" : "Bearer Token Required")
                        .font(.subheadline.weight(.medium))
                }

                SecureField(
                    appState.hasSyncToken ? "Paste new Bearer token to replace..." : "Paste EMERALD_SYNC_SECRET...",
                    text: $tokenDraft
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                HStack(spacing: 12) {
                    Button("Save Token") {
                        saveSyncToken()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if appState.hasSyncToken {
                        Button("Remove", role: .destructive) {
                            appState.clearSyncToken()
                            tokenDraft = ""
                            tokenFeedback = "Sync token removed from Keychain."
                            tokenFeedbackIsError = false
                        }
                    }
                }

                if let fb = tokenFeedback {
                    Label(fb, systemImage: tokenFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(tokenFeedbackIsError ? .red : Color.emeraldAccent)
                }
            } header: {
                Text("Bearer Auth Token (Keychain)")
            }

            Section {
                Toggle("Encrypt Sync Payloads (AES-256-GCM)", isOn: Binding(
                    get: { appState.settings.syncConfig.encryptPayloads },
                    set: { newValue in
                        appState.settings.syncConfig.encryptPayloads = newValue
                        appState.saveSettings()
                    }
                ))

                if appState.settings.syncConfig.encryptPayloads {
                    HStack(spacing: 10) {
                        Image(systemName: appState.hasSyncPassphrase ? "checkmark.shield.fill" : "exclamationmark.shield")
                            .foregroundStyle(appState.hasSyncPassphrase ? Color.emeraldAccent : .orange)
                        Text(appState.hasSyncPassphrase ? "Encryption Passphrase Stored" : "Passphrase Required for Encryption")
                            .font(.subheadline.weight(.medium))
                    }

                    SecureField(
                        appState.hasSyncPassphrase ? "Paste new passphrase to replace..." : "Enter shared sync passphrase...",
                        text: $passphraseDraft
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    HStack(spacing: 12) {
                        Button("Save Passphrase") {
                            saveSyncPassphrase()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                        .disabled(passphraseDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if appState.hasSyncPassphrase {
                            Button("Remove", role: .destructive) {
                                appState.clearSyncPassphrase()
                                passphraseDraft = ""
                                passphraseFeedback = "Encryption passphrase removed."
                                passphraseFeedbackIsError = false
                            }
                        }
                    }

                    if let fb = passphraseFeedback {
                        Label(fb, systemImage: passphraseFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(passphraseFeedbackIsError ? .red : Color.emeraldAccent)
                    }
                }
            } header: {
                Text("End-to-End Encryption")
            } footer: {
                Text("Use the identical passphrase on your Mac and iPhone/iPad to encrypt conversations, settings, and schedules before uploading to Cloudflare D1.")
            }

            Section {
                Button {
                    runConnectionTest()
                } label: {
                    HStack {
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                            Text("Testing Connection...")
                        } else {
                            Label("Test Connection", systemImage: "checkmark.shield")
                        }
                    }
                }
                .disabled(isTesting || appState.settings.syncConfig.workerBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    syncHaptic += 1
                    Task {
                        await appState.syncNow()
                    }
                } label: {
                    HStack {
                        if case .syncing = appState.syncStatus {
                            ProgressView()
                                .controlSize(.small)
                            Text("Syncing Now...")
                        } else {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                                .fontWeight(.semibold)
                        }
                    }
                }
                .disabled(!appState.hasSyncToken || appState.settings.syncConfig.workerBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .sensoryFeedback(.impact(flexibility: .soft), trigger: syncHaptic)

                if let msg = testFeedback {
                    Label(msg, systemImage: testSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(testSucceeded == true ? Color.emeraldAccent : .red)
                }
            } footer: {
                Text("Keychain secrets (LLM API keys, Starling PAT, Gmail OAuth credentials, and sync tokens) stay strictly device-only and are never uploaded to Cloudflare.")
            }

            Section {
                Picker("Relay Mode", selection: Binding(
                    get: { appState.settings.syncConfig.hostRelayMode },
                    set: { newValue in
                        appState.settings.syncConfig.hostRelayMode = newValue
                        appState.saveSettings()
                    }
                )) {
                    Text("Off (Direct Only)").tag(HostRelayMode.off)
                    Text("Remote Client — Run on Mac mini (Recommended on iPhone)").tag(HostRelayMode.remoteClient)
                    Text("Mac mini Host").tag(HostRelayMode.macMiniHost)
                }

                if appState.settings.syncConfig.hostRelayMode != .off {
                    Picker("Relay Poll Interval", selection: Binding(
                        get: { appState.settings.syncConfig.relayPollIntervalSeconds },
                        set: { newValue in
                            appState.settings.syncConfig.relayPollIntervalSeconds = newValue
                            appState.saveSettings()
                        }
                    )) {
                        ForEach(relayPollOptions, id: \.seconds) { option in
                            Text(option.label).tag(option.seconds)
                        }
                    }
                }
            } header: {
                Text("Mac mini Host Relay")
            } footer: {
                Text("In Remote Client mode, prompts sent from this iPhone/iPad are queued on Cloudflare D1 so your always-on Mac mini executes them with minillm, Starling, and Gmail MCP tools and syncs the reply back.")
            }

            Section {
                if appState.recentRelayJobs.isEmpty {
                    Text("No recent relay jobs yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.recentRelayJobs.prefix(10)) { job in
                        relayJobRow(job)
                    }
                }
            } header: {
                HStack {
                    Text("Recent Relay Jobs")
                    Spacer()
                    Button {
                        isRefreshingJobs = true
                        Task {
                            await appState.refreshRelayJobs()
                            isRefreshingJobs = false
                        }
                    } label: {
                        if isRefreshingJobs {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Text("Refresh")
                                .font(.caption)
                        }
                    }
                    .disabled(isRefreshingJobs || !appState.hasSyncToken)
                }
            }
        }
        .navigationTitle("Cloudflare Sync")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if appState.settings.syncConfig.isEnabled && appState.hasSyncToken {
                await appState.refreshRelayJobs()
            }
        }
    }

    private func relayJobRow(_ job: RelayJob) -> some View {
        let isActive = job.status == .queued || job.status == .claimed || job.status == .running

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                relayStatusBadge(job.status)
                if let model = job.modelUsed, !model.isEmpty {
                    Text(model.replacingOccurrences(of: ".gguf", with: ""))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(job.updatedAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            if !job.progressText.isEmpty && isActive {
                Text(job.progressText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if let err = job.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if !job.prompt.isEmpty {
                Text(job.encrypted ? "Encrypted prompt" : job.prompt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if isActive {
                HStack {
                    if job.toolCallCount > 0 {
                        Text("\(job.toolCallCount) tool\(job.toolCallCount == 1 ? "" : "s")")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button("Cancel Job", role: .destructive) {
                        Task {
                            await appState.cancelRelayJob(id: job.id)
                        }
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func relayStatusBadge(_ status: RelayJobStatus) -> some View {
        let (label, color): (String, Color) = {
            switch status {
            case .queued: return ("Queued", .orange)
            case .claimed: return ("Claimed", .blue)
            case .running: return ("Running", Color.emeraldAccent)
            case .completed: return ("Completed", Color.emeraldAccent)
            case .failed: return ("Failed", .red)
            case .cancelled: return ("Cancelled", .secondary)
            }
        }()

        return Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private var syncStatusRow: some View {
        switch appState.syncStatus {
        case .idle:
            LabeledContent("Status") {
                Text(appState.settings.syncConfig.isEnabled ? "Ready" : "Disabled")
                    .foregroundStyle(.secondary)
            }
        case .syncing:
            HStack {
                Text("Status")
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Text("Syncing...")
                    .foregroundStyle(.secondary)
            }
        case .succeeded(_, let pushed, let pulled):
            LabeledContent("Status") {
                Text("Synced (↑\(pushed) ↓\(pulled))")
                    .foregroundStyle(Color.emeraldAccent)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Label("Sync Failed", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func saveSyncToken() {
        let trimmed = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try appState.saveSyncToken(trimmed)
            tokenDraft = ""
            tokenFeedback = "Sync token saved to iOS Keychain."
            tokenFeedbackIsError = false
        } catch {
            tokenFeedback = error.localizedDescription
            tokenFeedbackIsError = true
        }
    }

    private func saveSyncPassphrase() {
        let trimmed = passphraseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try appState.saveSyncPassphrase(trimmed)
            passphraseDraft = ""
            passphraseFeedback = "Passphrase saved to iOS Keychain."
            passphraseFeedbackIsError = false
        } catch {
            passphraseFeedback = error.localizedDescription
            passphraseFeedbackIsError = true
        }
    }

    private func runConnectionTest() {
        isTesting = true
        testFeedback = nil
        Task {
            let result = await appState.testSyncConnection()
            isTesting = false
            switch result {
            case .success(let status):
                testSucceeded = true
                testFeedback = "Connected to Worker · \(status.deviceCount) registered device\(status.deviceCount == 1 ? "" : "s")."
            case .failure(let error):
                testSucceeded = false
                testFeedback = error.localizedDescription
            }
        }
    }
}

// MARK: - 2. Models & Endpoints Settings

private struct IOSEndpointsSettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        List {
            Section {
                ForEach(appState.settings.endpointProfiles) { profile in
                    NavigationLink {
                        IOSEndpointEditorView(profileID: profile.id)
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(profile.id == appState.settings.activeProfileID ? Color.emeraldAccent : Color.secondary.opacity(0.3))
                                .frame(width: 9, height: 9)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(profile.name)
                                        .font(.headline)
                                    if profile.id == appState.settings.activeProfileID {
                                        Text("Default")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.emeraldAccent.opacity(0.16))
                                            .foregroundStyle(Color.emeraldAccent)
                                            .clipShape(Capsule())
                                    }
                                }

                                Text("\(profile.providerKind.shortBadge) · \(profile.selectedModel.replacingOccurrences(of: ".gguf", with: ""))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                if !profile.isOnDevice {
                                    Text(profile.normalizedBaseURL)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 4)

                            if !profile.isOnDevice && appState.hasEndpointAPIKey(for: profile.id) {
                                Image(systemName: "key.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.emeraldAccent)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if appState.settings.endpointProfiles.count > 1 {
                            Button(role: .destructive) {
                                deleteProfile(id: profile.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            } footer: {
                Text("Connect to minillm over Wi-Fi LAN, Apple On-Device Foundation Model, Anthropic Claude, OpenAI, Google Gemini, or OpenRouter.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Models & Endpoints")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("Cloud Frontier Providers") {
                        Button("Anthropic Claude") { addPreset(EndpointProfile.presetAnthropic()) }
                        Button("OpenAI") { addPreset(EndpointProfile.presetOpenAI()) }
                        Button("Google Gemini") { addPreset(EndpointProfile.presetGoogleGemini()) }
                        Button("OpenRouter") { addPreset(EndpointProfile.presetOpenRouter()) }
                    }
                    Divider()
                    Section("Local / On-Device") {
                        Button("minillm / Local LAN Server") {
                            addPreset(EndpointProfile(
                                name: "minillm (Local LAN)",
                                providerKind: .openAICompatible,
                                baseURL: "http://192.168.0.59:8080",
                                pollMinillmStatus: true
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
                    Label("Add Endpoint", systemImage: "plus")
                }
            }
        }
    }

    private func addPreset(_ profile: EndpointProfile) {
        appState.settings.endpointProfiles.append(profile)
        appState.saveSettings()
        appState.refreshKeychainTokenFlags()
    }

    private func deleteProfile(id: UUID) {
        guard appState.settings.endpointProfiles.count > 1 else { return }
        appState.clearEndpointAPIKey(for: id)
        appState.settings.endpointProfiles.removeAll { $0.id == id }
        if appState.settings.activeProfileID == id {
            appState.settings.activeProfileID = appState.settings.endpointProfiles[0].id
        }
        for idx in appState.settings.bots.indices {
            if appState.settings.bots[idx].preferredProfileID == id {
                appState.settings.bots[idx].preferredProfileID = nil
            }
            if appState.settings.bots[idx].fallbackProfileID == id {
                appState.settings.bots[idx].fallbackProfileID = nil
            }
        }
        appState.saveSettings()
    }
}

private struct IOSEndpointEditorView: View {
    @Environment(AppState.self) private var appState
    let profileID: UUID

    @State private var apiKeyDraft: String = ""
    @State private var keyFeedback: String?
    @State private var keyFeedbackIsError: Bool = false
    @State private var isTesting: Bool = false
    @State private var testMessage: String?
    @State private var testSucceeded: Bool?

    private var profileIndex: Int? {
        appState.settings.endpointProfiles.firstIndex(where: { $0.id == profileID })
    }

    var body: some View {
        if let idx = profileIndex {
            let profile = appState.settings.endpointProfiles[idx]
            let isActive = profile.id == appState.settings.activeProfileID
            let hasKey = appState.hasEndpointAPIKey(for: profile.id)
            let masked = appState.endpointAPIKeyMaskedPreview(for: profile.id)

            Form {
                Section("Endpoint") {
                    TextField("Profile Name", text: binding(idx, \.name))

                    Picker("Provider", selection: binding(idx, \.providerKind)) {
                        ForEach(EndpointProviderKind.allCases) { kind in
                            Text(kind.shortBadge).tag(kind)
                        }
                    }

                    if !profile.isOnDevice {
                        TextField("Base URL", text: binding(idx, \.baseURL))
                            .font(.body.monospaced())
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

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

                        if profile.providerKind == .openAICompatible {
                            Toggle("Poll minillm /v1/status Telemetry", isOn: binding(idx, \.pollMinillmStatus))
                        }
                    } else {
                        Label("Runs 100% on-device via Apple FoundationModels", systemImage: "sparkles")
                            .font(.subheadline)
                            .foregroundStyle(Color.emeraldAccent)
                    }
                }

                if !profile.isOnDevice {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: hasKey ? "lock.shield.fill" : "key")
                                .foregroundStyle(hasKey ? Color.emeraldAccent : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hasKey ? "API Key Stored in iOS Keychain" : "No API Key Stored")
                                    .font(.subheadline.weight(.medium))
                                if let masked {
                                    Text("Device-only Keychain · \(masked)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        SecureField(hasKey ? "Paste new API key to replace..." : "Paste API key...", text: $apiKeyDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        HStack(spacing: 12) {
                            Button("Save Key") {
                                saveAPIKey()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.emeraldAccent)
                            .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if hasKey {
                                Button("Remove", role: .destructive) {
                                    appState.clearEndpointAPIKey(for: profile.id)
                                    apiKeyDraft = ""
                                    keyFeedback = "API key removed from Keychain."
                                    keyFeedbackIsError = false
                                }
                            }
                        }

                        if let fb = keyFeedback {
                            Label(fb, systemImage: keyFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(keyFeedbackIsError ? .red : Color.emeraldAccent)
                        }
                    } header: {
                        Text("API Key (iOS Keychain)")
                    } footer: {
                        Text("Optional for local LAN servers like minillm. API keys stay strictly on this device and never sync.")
                    }
                }

                Section("Model Selection") {
                    if !profile.isOnDevice {
                        if !profile.availableModels.isEmpty {
                            Picker("Discovered Models", selection: binding(idx, \.selectedModel)) {
                                ForEach(profile.availableModels, id: \.self) { m in
                                    Text(m).tag(m)
                                }
                            }
                        }

                        TextField("Model ID", text: binding(idx, \.selectedModel))
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Button {
                        testAndRefreshModels()
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Testing...")
                            } else {
                                Label(
                                    profile.isOnDevice ? "Check Availability" : "Test & Refresh Models",
                                    systemImage: profile.isOnDevice ? "checkmark.shield" : "arrow.triangle.2.circlepath"
                                )
                            }
                        }
                    }
                    .disabled(isTesting)

                    if isActive {
                        Label("Global Default Endpoint", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.emeraldAccent)
                    } else {
                        Button("Set as Global Default") {
                            appState.settings.activeProfileID = profile.id
                            appState.saveSettings()
                            Task { await appState.pollTelemetryOnce() }
                        }
                    }

                    if let msg = testMessage {
                        Label(msg, systemImage: testSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(testSucceeded == true ? Color.emeraldAccent : .red)
                    }
                }
            }
            .navigationTitle(profile.name)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Endpoint Not Found", systemImage: "server.rack")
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

    private func saveAPIKey() {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try appState.saveEndpointAPIKey(trimmed, for: profileID)
            apiKeyDraft = ""
            keyFeedback = "API key saved securely in iOS Keychain."
            keyFeedbackIsError = false
        } catch {
            keyFeedback = error.localizedDescription
            keyFeedbackIsError = true
        }
    }

    private func testAndRefreshModels() {
        isTesting = true
        testMessage = nil
        Task {
            let result = await appState.refreshModels(for: profileID, silent: true)
            await appState.pollTelemetryOnce()
            isTesting = false
            switch result {
            case .success(let models):
                testSucceeded = true
                testMessage = "Connected! Discovered \(models.count) model\(models.count == 1 ? "" : "s")."
            case .failure(let error):
                testSucceeded = false
                testMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 3. MCP Servers Settings (100% Streamable HTTP / SSE on iOS)

private struct IOSMCPSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var showAddSheet = false

    @State private var gatewayTokenDraft: String = ""
    @State private var gatewayTokenFeedback: String?
    @State private var gatewayTokenFeedbackIsError: Bool = false
    @State private var isConnectingGateway: Bool = false
    @State private var gatewayResultMessage: String?
    @State private var gatewayResultSucceeded: Bool?
    @State private var gatewayHaptic: Int = 0

    private var hasConnectedGatewayServer: Bool {
        appState.mcpManager.servers.contains { srv in
            srv.config.transport == .http
                && srv.connectionState.isConnected
                && appState.mcpManager.managedServerNames.contains(srv.config.name)
        }
    }

    var body: some View {
        List {
            // Mac mini Streamable HTTP / SSE Gateway (bridges macOS stdio servers to iOS)
            Section {
                TextField(
                    "Gateway URL (e.g. http://192.168.0.59:8780)",
                    text: Binding(
                        get: { appState.settings.mcpGateway.remoteGatewayURL },
                        set: { newValue in
                            appState.settings.mcpGateway.remoteGatewayURL = newValue
                            appState.saveSettings()
                        }
                    )
                )
                .font(.body.monospaced())
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Toggle(
                    "Auto-Connect Gateway on Launch",
                    isOn: Binding(
                        get: { appState.settings.mcpGateway.autoConnectRemoteGatewayOnIOS },
                        set: { newValue in
                            appState.settings.mcpGateway.autoConnectRemoteGatewayOnIOS = newValue
                            appState.saveSettings()
                        }
                    )
                )

                HStack(spacing: 10) {
                    Image(systemName: appState.hasMCPGatewayToken ? "lock.shield.fill" : "key.fill")
                        .foregroundStyle(appState.hasMCPGatewayToken ? Color.emeraldAccent : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.hasMCPGatewayToken ? "Gateway Bearer Token in Keychain" : "Gateway Bearer Token")
                            .font(.subheadline.weight(.medium))
                        if let preview = appState.mcpGatewayTokenMaskedPreview() {
                            Text("Device-only Keychain · \(preview)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Paste the token generated in macOS Settings → MCP → iOS SSE Gateway.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                SecureField(
                    appState.hasMCPGatewayToken ? "Paste new Bearer token to replace..." : "Paste Gateway Bearer token...",
                    text: $gatewayTokenDraft
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                HStack(spacing: 12) {
                    Button("Save Token") {
                        saveGatewayToken()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if appState.hasMCPGatewayToken {
                        Button("Remove", role: .destructive) {
                            appState.clearMCPGatewayToken()
                            gatewayTokenDraft = ""
                            gatewayTokenFeedback = "Gateway token removed from iOS Keychain."
                            gatewayTokenFeedbackIsError = false
                        }
                    }
                }

                if let tokenFB = gatewayTokenFeedback {
                    Label(tokenFB, systemImage: gatewayTokenFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(gatewayTokenFeedbackIsError ? .red : Color.emeraldAccent)
                }

                Button {
                    discoverAndConnectGateway()
                } label: {
                    HStack {
                        Spacer()
                        if isConnectingGateway {
                            ProgressView()
                                .controlSize(.small)
                            Text("Discovering SSE Servers...")
                        } else {
                            Label("Discover & Connect SSE Servers", systemImage: "dot.radiowaves.left.and.right")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                    .frame(minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
                .disabled(
                    isConnectingGateway
                        || appState.settings.mcpGateway.remoteGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .sensoryFeedback(.success, trigger: gatewayHaptic)

                if let msg = gatewayResultMessage {
                    Label(msg, systemImage: gatewayResultSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(gatewayResultSucceeded == true ? Color.emeraldAccent : .red)
                } else if let statusMsg = appState.mcpGatewayStatusMessage, !statusMsg.isEmpty {
                    Label(statusMsg, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Mac mini Streamable HTTP / SSE Gateway")
            } footer: {
                Text("iOS connects to MCP servers strictly over Streamable HTTP / SSE. Point this to your Mac mini's LAN URL or HTTPS tunnel to access Starling Banking, Google Mail, and macOS stdio MCP tools natively on iOS.")
            }

            Section("Tool Approval Policy") {
                Picker("Global Approval", selection: Binding(
                    get: { appState.settings.globalToolApprovalMode },
                    set: {
                        appState.settings.globalToolApprovalMode = $0
                        appState.saveSettings()
                    }
                )) {
                    ForEach(ToolApprovalMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if !appState.settings.alwaysAllowedTools.isEmpty {
                    Button(role: .destructive) {
                        appState.settings.alwaysAllowedTools.removeAll()
                        appState.saveSettings()
                    } label: {
                        Text("Clear Always-Allowed Tools (\(appState.settings.alwaysAllowedTools.count))")
                    }
                }
            }

            Section {
                if appState.mcpManager.servers.isEmpty {
                    Text("No Streamable HTTP / SSE MCP servers connected yet. Connect your Mac mini SSE Gateway above or tap + to add a remote endpoint.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.mcpManager.servers) { srv in
                        let isStdio = srv.config.transport == .stdio
                        let isManagedGateway = appState.mcpManager.managedServerNames.contains(srv.config.name)
                        NavigationLink {
                            IOSMCPServerDetailView(serverName: srv.config.name)
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(statusColor(for: srv))
                                    .frame(width: 9, height: 9)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(srv.config.name)
                                            .font(.headline)
                                        if isManagedGateway && !isStdio {
                                            Text("SSE Gateway")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.emeraldAccent.opacity(0.15))
                                                .foregroundStyle(Color.emeraldAccent)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    if isStdio {
                                        Text(hasConnectedGatewayServer
                                             ? "Bridged via Mac mini SSE Gateway"
                                             : "macOS stdio — configure SSE Gateway above")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("Streamable HTTP / SSE · \(srv.tools.count) tools · \(srv.connectionState.label)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer(minLength: 4)

                                if !isStdio {
                                    Toggle("", isOn: Binding(
                                        get: { srv.config.enabled },
                                        set: { enabled in
                                            Task {
                                                await appState.mcpManager.setServerEnabled(named: srv.config.name, enabled: enabled)
                                            }
                                        }
                                    ))
                                    .labelsHidden()
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if !isManagedGateway {
                                Button(role: .destructive) {
                                    Task {
                                        await appState.mcpManager.deleteServer(named: srv.config.name)
                                    }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Streamable HTTP / SSE Servers")
                    Spacer()
                    Button("Reconnect") {
                        Task { await appState.mcpManager.connectAllEnabled() }
                    }
                    .font(.caption)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("MCP Servers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add Streamable HTTP / SSE Server", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            IOSAddMCPServerSheet { newConfig in
                Task {
                    await appState.mcpManager.upsertServer(newConfig)
                }
            }
        }
    }

    private func saveGatewayToken() {
        let trimmed = gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try appState.saveMCPGatewayToken(trimmed)
            gatewayTokenDraft = ""
            gatewayTokenFeedback = "Gateway Bearer token saved to iOS Keychain."
            gatewayTokenFeedbackIsError = false
        } catch {
            gatewayTokenFeedback = error.localizedDescription
            gatewayTokenFeedbackIsError = true
        }
    }

    private func discoverAndConnectGateway() {
        isConnectingGateway = true
        gatewayResultMessage = nil
        Task {
            let result = await appState.connectRemoteMCPGateway()
            isConnectingGateway = false
            switch result {
            case .success(let servers):
                gatewayResultSucceeded = true
                if servers.isEmpty {
                    gatewayResultMessage = "Connected to Gateway, but no active macOS MCP servers were found."
                } else {
                    let names = servers.map(\.name).joined(separator: ", ")
                    gatewayResultMessage = "Connected \(servers.count) Streamable HTTP/SSE server\(servers.count == 1 ? "" : "s"): \(names)"
                }
                gatewayHaptic += 1
            case .failure(let error):
                gatewayResultSucceeded = false
                gatewayResultMessage = error.localizedDescription
            }
        }
    }

    private func statusColor(for srv: MCPServerRuntimeState) -> Color {
        if srv.config.transport == .stdio { return .secondary.opacity(0.35) }
        switch srv.connectionState {
        case .connected: return Color.emeraldAccent
        case .connecting: return .orange
        case .failed: return .red
        case .disconnected: return .secondary.opacity(0.4)
        }
    }
}

private struct IOSAddMCPServerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (MCPServerConfig) -> Void

    @State private var name: String = ""
    @State private var url: String = "https://"
    @State private var headersText: String = ""
    @State private var approvalOverride: MCPServerApprovalOverride = .inheritGlobal

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Transport", value: "Streamable HTTP / SSE")
                    TextField("Server Name (e.g. my-mcp)", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Endpoint URL (https://.../mcp or .../sse)", text: $url)
                        .font(.body.monospaced())
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Approval Policy", selection: $approvalOverride) {
                        ForEach(MCPServerApprovalOverride.allCases) { opt in
                            Text(opt.displayName).tag(opt)
                        }
                    }
                } header: {
                    Text("Streamable HTTP / SSE Server")
                } footer: {
                    Text("Supports both modern MCP Streamable HTTP (POST /mcp with SSE responses) and legacy SSE (/sse) endpoints.")
                }

                Section {
                    TextEditor(text: $headersText)
                        .font(.caption.monospaced())
                        .frame(minHeight: 80)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Optional Headers (Key: Value per line)")
                } footer: {
                    Text("Example: Authorization: Bearer <token>. On iOS, MCP servers always run over Streamable HTTP / SSE (local stdio subprocesses run on macOS).")
                }
            }
            .navigationTitle("Add HTTP / SSE Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
                        var headers: [String: String] = [:]
                        for line in headersText.components(separatedBy: .newlines) {
                            guard let colon = line.firstIndex(of: ":") else { continue }
                            let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                            let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                            if !k.isEmpty { headers[k] = v }
                        }
                        let cfg = MCPServerConfig(
                            name: cleanName.isEmpty ? "http-mcp" : cleanName,
                            enabled: true,
                            transport: .http,
                            url: cleanURL,
                            headers: headers,
                            approvalOverride: approvalOverride
                        )
                        onAdd(cfg)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct IOSMCPServerDetailView: View {
    @Environment(AppState.self) private var appState
    let serverName: String

    @State private var name: String = ""
    @State private var url: String = ""
    @State private var headersText: String = ""
    @State private var approvalOverride: MCPServerApprovalOverride = .inheritGlobal
    @State private var didLoad = false

    private var runtime: MCPServerRuntimeState? {
        appState.mcpManager.servers.first(where: { $0.config.name == serverName })
    }

    var body: some View {
        if let runtime {
            let isStdio = runtime.config.transport == .stdio
            Form {
                Section("Connection") {
                    LabeledContent("Transport", value: isStdio ? "Stdio (macOS only)" : "Streamable HTTP / SSE")
                    LabeledContent("Status", value: isStdio ? "Skipped on iOS — use SSE Gateway" : runtime.connectionState.label)

                    if !isStdio {
                        HStack(spacing: 12) {
                            Button("Save & Connect") {
                                saveHTTPServer(original: runtime.config)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.emeraldAccent)

                            if runtime.connectionState.isConnected {
                                Button("Disconnect", role: .destructive) {
                                    Task { await appState.mcpManager.disconnectServer(named: runtime.config.name) }
                                }
                            }
                        }
                    }
                }

                if isStdio {
                    Section {
                        Text("This server uses a local stdio command (`\(runtime.config.command)`) which runs on macOS only. Enable the Mac mini Streamable HTTP / SSE Gateway in Settings → MCP Servers to bridge it to iOS.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("Bridged via Mac mini SSE Gateway")
                    }
                } else {
                    Section("Streamable HTTP / SSE Configuration") {
                        TextField("Server Name", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Endpoint URL", text: $url)
                            .font(.body.monospaced())
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Picker("Approval Policy", selection: $approvalOverride) {
                            ForEach(MCPServerApprovalOverride.allCases) { opt in
                                Text(opt.displayName).tag(opt)
                            }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Headers (Key: Value per line)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $headersText)
                                .font(.caption.monospaced())
                                .frame(minHeight: 72)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                }

                if !runtime.tools.isEmpty {
                    Section("Discovered Tools (\(runtime.tools.count))") {
                        ForEach(runtime.tools) { tool in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(tool.name)
                                    .font(.subheadline.monospaced().weight(.medium))
                                if !tool.description.isEmpty {
                                    Text(tool.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !runtime.resources.isEmpty {
                    Section("Resources (\(runtime.resources.count))") {
                        ForEach(runtime.resources) { res in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(res.name).font(.subheadline.weight(.medium))
                                Text(res.uri).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !runtime.prompts.isEmpty {
                    Section("Prompts (\(runtime.prompts.count))") {
                        ForEach(runtime.prompts) { p in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.subheadline.weight(.medium))
                                if let d = p.description {
                                    Text(d).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !runtime.logs.isEmpty {
                    Section("Recent Logs") {
                        Text(runtime.logs.suffix(25).joined(separator: "\n"))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(runtime.config.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if !didLoad {
                    let cfg = runtime.config
                    name = cfg.name
                    url = cfg.url
                    headersText = cfg.headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
                    approvalOverride = cfg.approvalOverride
                    didLoad = true
                }
            }
        } else {
            ContentUnavailableView("Server Not Found", systemImage: "puzzlepiece.extension")
        }
    }

    private func saveHTTPServer(original: MCPServerConfig) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }

        var headers: [String: String] = [:]
        for line in headersText.components(separatedBy: .newlines) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { headers[k] = v }
        }

        let updated = MCPServerConfig(
            name: cleanName,
            enabled: true,
            transport: .http,
            url: url.trimmingCharacters(in: .whitespacesAndNewlines),
            headers: headers,
            approvalOverride: approvalOverride
        )
        Task {
            await appState.mcpManager.upsertServer(updated, originalName: original.name)
        }
    }
}

// MARK: - 4. Email (Gmail) Settings

private struct IOSGmailSettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(Color.emeraldAccent)
                        .padding(.top, 2)
                    Text("Account labels, Workspace domains, access modes, and OAuth Client IDs sync across devices. OAuth Client Secrets and Refresh Tokens stay strictly in device-only Keychain and never sync.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Personal & Workspace Accounts") {
                if appState.settings.gmailAccounts.isEmpty {
                    Text("No Gmail accounts configured yet. Add an account here or sync existing accounts from Emerald on macOS.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.settings.gmailAccounts) { account in
                        NavigationLink {
                            IOSGmailAccountEditorView(account: account)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: account.accountType.iconName)
                                    .font(.title3)
                                    .foregroundStyle(Color.emeraldAccent)
                                    .frame(width: 28)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(account.label.isEmpty ? "Untitled Account" : account.label)
                                            .font(.headline)
                                        Text(account.accountType.badgeText)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(account.accountType == .workspace ? Color.blue.opacity(0.15) : Color.emeraldAccent.opacity(0.15))
                                            .foregroundStyle(account.accountType == .workspace ? .blue : Color.emeraldAccent)
                                            .clipShape(Capsule())
                                    }

                                    Text(account.emailAddress.isEmpty ? "Email not set" : account.emailAddress)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)

                                    Text(account.accessMode.shortLabel)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }

                                Spacer()

                                if appState.hasGmailAuthorization(for: account.id) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .foregroundStyle(Color.emeraldAccent)
                                } else {
                                    Image(systemName: "key")
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                Task {
                                    await appState.deleteGmailAccount(id: account.id)
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Email (Gmail)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        addAccount(type: .personal)
                    } label: {
                        Label("Add Personal Gmail", systemImage: "person.crop.circle")
                    }
                    Button {
                        addAccount(type: .workspace)
                    } label: {
                        Label("Add Google Workspace", systemImage: "building.2.crop.circle")
                    }
                } label: {
                    Label("Add Account", systemImage: "plus")
                }
            }
        }
    }

    private func addAccount(type: GmailAccountType) {
        let count = appState.settings.gmailAccounts.filter { $0.accountType == type }.count
        let defaultLabel = type == .workspace
            ? (count == 0 ? "Work" : "Work \(count + 1)")
            : (count == 0 ? "Personal" : "Personal \(count + 1)")
        let account = GmailAccountConfig(
            label: defaultLabel,
            accountType: type,
            accessMode: .readAndDraft,
            isEnabled: true
        )
        Task {
            await appState.upsertGmailAccount(account)
        }
    }
}

private struct IOSGmailAccountEditorView: View {
    @Environment(AppState.self) private var appState
    let account: GmailAccountConfig

    @State private var label: String
    @State private var emailAddress: String
    @State private var accountType: GmailAccountType
    @State private var hostedDomain: String
    @State private var oauthClientID: String
    @State private var accessMode: GmailAccessMode
    @State private var isEnabled: Bool
    @State private var savedBanner: Bool = false

    init(account: GmailAccountConfig) {
        self.account = account
        _label = State(initialValue: account.label)
        _emailAddress = State(initialValue: account.emailAddress)
        _accountType = State(initialValue: account.accountType)
        _hostedDomain = State(initialValue: account.hostedDomain)
        _oauthClientID = State(initialValue: account.oauthClientID)
        _accessMode = State(initialValue: account.accessMode)
        _isEnabled = State(initialValue: account.isEnabled)
    }

    var body: some View {
        let isAuthorized = appState.hasGmailAuthorization(for: account.id)

        Form {
            Section("Account Profile") {
                TextField("Label (e.g. Personal, Work)", text: $label)

                Picker("Account Type", selection: $accountType) {
                    ForEach(GmailAccountType.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                if accountType == .workspace {
                    TextField("Workspace Domain (e.g. acme.com)", text: $hostedDomain)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                TextField("Email Address", text: $emailAddress)
                    .font(.body.monospaced())
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Picker("Access Mode", selection: $accessMode) {
                    ForEach(GmailAccessMode.allCases) { mode in
                        Text(mode.shortLabel).tag(mode)
                    }
                }

                Toggle("Account Enabled", isOn: $isEnabled)
            }

            Section {
                TextField("Google OAuth Client ID", text: $oauthClientID)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack(spacing: 10) {
                    Image(systemName: isAuthorized ? "checkmark.seal.fill" : "key.fill")
                        .foregroundStyle(isAuthorized ? Color.emeraldAccent : .orange)
                    Text(isAuthorized
                         ? "OAuth tokens present in this device's Keychain."
                         : "Device-only Keychain OAuth tokens are not synced from macOS.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if isAuthorized {
                    Button("Clear Keychain Tokens on This Device", role: .destructive) {
                        Task {
                            await appState.clearGmailCredentials(for: account.id)
                        }
                    }
                }
            } header: {
                Text("Google OAuth 2.0")
            } footer: {
                Text("For security, OAuth refresh tokens and client secrets live exclusively in each device's Keychain and are never uploaded to Cloudflare Sync.")
            }

            Section("Bots with Access") {
                ForEach(appState.settings.bots) { bot in
                    let hasAccess = botCanAccessAccount(bot)
                    HStack {
                        Label(bot.name, systemImage: bot.iconName)
                        Spacer()
                        Text(hasAccess ? (bot.gmailAccess.allowWriteTools ? "Read & Write" : "Read-Only") : "No Access")
                            .font(.caption)
                            .foregroundStyle(hasAccess ? Color.emeraldAccent : .secondary)
                    }
                }
            }

            if savedBanner {
                Section {
                    Label("Account settings saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.emeraldAccent)
                }
            }
        }
        .navigationTitle(label.isEmpty ? "Gmail Account" : label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saveAccount()
                }
                .fontWeight(.semibold)
            }
        }
    }

    private func botCanAccessAccount(_ bot: BotConfig) -> Bool {
        guard bot.gmailAccess.enabled else { return false }
        if bot.gmailAccess.allowedAccountIDs.isEmpty { return true }
        return bot.gmailAccess.allowedAccountIDs.contains(account.id)
    }

    private func saveAccount() {
        let updated = GmailAccountConfig(
            id: account.id,
            label: label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? account.label : label.trimmingCharacters(in: .whitespacesAndNewlines),
            emailAddress: emailAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            accountType: accountType,
            hostedDomain: hostedDomain.trimmingCharacters(in: .whitespacesAndNewlines),
            oauthClientID: oauthClientID.trimmingCharacters(in: .whitespacesAndNewlines),
            accessMode: accessMode,
            isEnabled: isEnabled
        )
        Task {
            await appState.upsertGmailAccount(updated)
            savedBanner = true
            try? await Task.sleep(for: .seconds(2))
            savedBanner = false
        }
    }
}

// MARK: - 5. Display & Defaults Settings

private struct IOSDisplayDefaultsSettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Form {
            Section {
                Toggle("Show Thinking / Reasoning Blocks", isOn: Binding(
                    get: { appState.settings.showThinkingBlocks },
                    set: {
                        appState.settings.showThinkingBlocks = $0
                        appState.saveSettings()
                    }
                ))

                Toggle("Expand Thinking Blocks by Default", isOn: Binding(
                    get: { appState.settings.expandThinkingByDefault },
                    set: {
                        appState.settings.expandThinkingByDefault = $0
                        appState.saveSettings()
                    }
                ))
                .disabled(!appState.settings.showThinkingBlocks)

                Toggle("Poll Server Telemetry Status", isOn: Binding(
                    get: { appState.settings.showServerStatusPill },
                    set: {
                        appState.settings.showServerStatusPill = $0
                        appState.saveSettings()
                    }
                ))

                Toggle("Metal GPU Shaders & Effects", isOn: Binding(
                    get: { appState.settings.enableMetalShaders },
                    set: {
                        appState.settings.enableMetalShaders = $0
                        appState.saveSettings()
                    }
                ))
            } header: {
                Text("Thinking & Display")
            } footer: {
                Text("Metal GPU shaders automatically respect iOS Reduce Motion and pause when idle for Low Power and battery friendliness.")
            }

            Section("Default Generation Parameters") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Temperature")
                        Spacer()
                        Text(String(format: "%.2f", appState.settings.defaultGeneration.temperature))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: Binding(
                        get: { appState.settings.defaultGeneration.temperature },
                        set: {
                            appState.settings.defaultGeneration.temperature = $0
                            appState.saveSettings()
                        }
                    ), in: 0...2, step: 0.05)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Top P")
                        Spacer()
                        Text(String(format: "%.2f", appState.settings.defaultGeneration.topP))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: Binding(
                        get: { appState.settings.defaultGeneration.topP },
                        set: {
                            appState.settings.defaultGeneration.topP = $0
                            appState.saveSettings()
                        }
                    ), in: 0.05...1, step: 0.05)
                }

                HStack {
                    Text("Max Tokens")
                    Spacer()
                    TextField("Server default", text: Binding(
                        get: { appState.settings.defaultGeneration.maxTokens.map(String.init) ?? "" },
                        set: {
                            appState.settings.defaultGeneration.maxTokens = Int($0.trimmingCharacters(in: .whitespaces))
                            appState.saveSettings()
                        }
                    ))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 120)
                }

                Stepper(
                    "Max MCP tool turns: \(appState.settings.defaultGeneration.maxToolIterations)",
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

            Section {
                ForEach(appState.settings.systemPromptPresets) { preset in
                    NavigationLink {
                        IOSSystemPromptPresetEditorView(presetID: preset.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name)
                                    .font(.body.weight(.medium))
                                Text(preset.prompt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if preset.id == appState.settings.defaultSystemPromptPresetID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.emeraldAccent)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if appState.settings.systemPromptPresets.count > 1 {
                            Button(role: .destructive) {
                                deletePreset(id: preset.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }

                Button {
                    let newPreset = SystemPromptPreset(name: "New Preset", prompt: "You are a helpful assistant.")
                    appState.settings.systemPromptPresets.append(newPreset)
                    appState.saveSettings()
                } label: {
                    Label("Add System Prompt Preset", systemImage: "plus.circle")
                }
            } header: {
                Text("System Prompt Presets")
            }
        }
        .navigationTitle("Display & Defaults")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func deletePreset(id: UUID) {
        guard appState.settings.systemPromptPresets.count > 1 else { return }
        appState.settings.systemPromptPresets.removeAll { $0.id == id }
        if appState.settings.defaultSystemPromptPresetID == id {
            appState.settings.defaultSystemPromptPresetID = appState.settings.systemPromptPresets.first?.id
        }
        appState.saveSettings()
    }
}

private struct IOSSystemPromptPresetEditorView: View {
    @Environment(AppState.self) private var appState
    let presetID: UUID

    private var presetIndex: Int? {
        appState.settings.systemPromptPresets.firstIndex(where: { $0.id == presetID })
    }

    var body: some View {
        if let idx = presetIndex {
            let preset = appState.settings.systemPromptPresets[idx]
            let isDefault = preset.id == appState.settings.defaultSystemPromptPresetID

            Form {
                Section("Preset") {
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
                    .frame(minHeight: 140)
                }

                Section {
                    if isDefault {
                        Label("Default for New Chats", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.emeraldAccent)
                    } else {
                        Button("Set as Default for New Chats") {
                            appState.settings.defaultSystemPromptPresetID = preset.id
                            appState.saveSettings()
                        }
                    }
                }
            }
            .navigationTitle(preset.name)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Preset Not Found", systemImage: "text.bubble")
        }
    }
}
