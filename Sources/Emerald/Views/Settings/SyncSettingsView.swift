import SwiftUI
import EmeraldCore

struct SyncSettingsView: View {
    @Environment(AppState.self) private var appState

    @State private var tokenDraft: String = ""
    @State private var tokenFeedback: String?
    @State private var tokenFeedbackIsError: Bool = false

    @State private var passphraseDraft: String = ""
    @State private var passphraseFeedback: String?
    @State private var passphraseFeedbackIsError: Bool = false

    @State private var isTestingConnection: Bool = false
    @State private var testStatusMessage: String?
    @State private var testStatusIsError: Bool = false

    private let intervalOptions: [(label: String, seconds: Double)] = [
        ("Every 30 seconds", 30),
        ("Every 1 minute", 60),
        ("Every 2 minutes", 120),
        ("Every 5 minutes", 300),
        ("Every 15 minutes", 900)
    ]

    private let relayPollOptions: [(label: String, seconds: Double)] = [
        ("Every 2 seconds", 2),
        ("Every 3 seconds", 3),
        ("Every 5 seconds", 5),
        ("Every 10 seconds", 10)
    ]

    var body: some View {
        Form {
            Section("Cloudflare Worker Sync") {
                Toggle("Enable automatic cross-device sync", isOn: Binding(
                    get: { appState.settings.syncConfig.isEnabled },
                    set: { enabled in
                        appState.settings.syncConfig.isEnabled = enabled
                        appState.saveSettings()
                        if enabled {
                            appState.startAutoSyncLoop()
                        }
                    }
                ))

                VStack(alignment: .leading, spacing: 4) {
                    TextField(
                        "Worker Base URL (e.g. https://emerald-sync.your-subdomain.workers.dev)",
                        text: Binding(
                            get: { appState.settings.syncConfig.workerBaseURL },
                            set: {
                                appState.settings.syncConfig.workerBaseURL = $0
                                appState.saveSettings()
                            }
                        )
                    )
                    .font(.body.monospaced())

                    let normalized = appState.settings.syncConfig.normalizedWorkerBaseURL
                    if !normalized.isEmpty {
                        Text("Sync API: \(normalized)/v1/sync")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                TextField(
                    "Device Name",
                    text: Binding(
                        get: { appState.settings.syncConfig.deviceName },
                        set: {
                            appState.settings.syncConfig.deviceName = $0
                            appState.saveSettings()
                        }
                    )
                )

                LabeledContent("Device ID") {
                    Text(appState.settings.syncConfig.deviceID.uuidString)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Picker("Auto-sync interval", selection: Binding(
                    get: { nearestInterval(appState.settings.syncConfig.autoSyncIntervalSeconds) },
                    set: {
                        appState.settings.syncConfig.autoSyncIntervalSeconds = $0
                        appState.saveSettings()
                    }
                )) {
                    ForEach(intervalOptions, id: \.seconds) { opt in
                        Text(opt.label).tag(opt.seconds)
                    }
                }
                .disabled(!appState.settings.syncConfig.isEnabled)
            }

            Section("Bearer Sync Token (Device-Only Keychain)") {
                HStack(spacing: 8) {
                    Image(systemName: appState.hasSyncToken ? "lock.shield.fill" : "key")
                        .foregroundStyle(appState.hasSyncToken ? Color.emeraldAccent : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.hasSyncToken ? "Bearer Sync Token stored in Keychain" : "No Sync Token configured")
                            .font(.callout.weight(.medium))
                        if let preview = appState.syncTokenMaskedPreview() {
                            Text("Keychain · \(preview)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if appState.hasSyncToken {
                        Button("Remove", role: .destructive) {
                            appState.clearSyncToken()
                            tokenDraft = ""
                            tokenFeedback = "Sync token removed from Keychain."
                            tokenFeedbackIsError = false
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 8) {
                    SecureField(
                        appState.hasSyncToken ? "Paste new EMERALD_SYNC_SECRET to replace..." : "Paste EMERALD_SYNC_SECRET...",
                        text: $tokenDraft
                    )
                    .textFieldStyle(.roundedBorder)

                    Button("Save Token") {
                        saveToken()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let fb = tokenFeedback {
                    Label(fb, systemImage: tokenFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(tokenFeedbackIsError ? .red : Color.emeraldAccent)
                }
            }

            Section("End-to-End Encryption (Optional)") {
                Toggle("Encrypt sync payloads before upload (AES-256-GCM)", isOn: Binding(
                    get: { appState.settings.syncConfig.encryptPayloads },
                    set: {
                        appState.settings.syncConfig.encryptPayloads = $0
                        appState.saveSettings()
                    }
                ))

                Text("Derives a 256-bit key locally via HKDF-SHA256. Enter the exact same passphrase on your Mac, iPhone, and iPad so Cloudflare D1 only stores ciphertext.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Image(systemName: appState.hasSyncPassphrase ? "lock.fill" : "lock.open")
                        .foregroundStyle(appState.hasSyncPassphrase ? Color.emeraldAccent : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.hasSyncPassphrase ? "Encryption passphrase stored in Keychain" : "No passphrase saved")
                            .font(.callout.weight(.medium))
                        if let preview = appState.syncPassphraseMaskedPreview() {
                            Text("Keychain · \(preview)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if appState.hasSyncPassphrase {
                        Button("Remove", role: .destructive) {
                            appState.clearSyncPassphrase()
                            passphraseDraft = ""
                            passphraseFeedback = "Passphrase removed from Keychain."
                            passphraseFeedbackIsError = false
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 8) {
                    SecureField(
                        appState.hasSyncPassphrase ? "Enter new passphrase to replace..." : "Enter shared encryption passphrase...",
                        text: $passphraseDraft
                    )
                    .textFieldStyle(.roundedBorder)

                    Button("Save Passphrase") {
                        savePassphrase()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(passphraseDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let fb = passphraseFeedback {
                    Label(fb, systemImage: passphraseFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(passphraseFeedbackIsError ? .red : Color.emeraldAccent)
                }
            }

            Section("Status & Actions") {
                LabeledContent("Sync Status") {
                    syncStatusBadge
                }

                if let lastSync = appState.settings.syncConfig.lastSuccessfulSyncAt {
                    LabeledContent("Last Successful Sync") {
                        Text(lastSync.formatted(date: .abbreviated, time: .standard))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        runTestConnection()
                    } label: {
                        if isTestingConnection {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Test Connection", systemImage: "network")
                        }
                    }
                    .disabled(isTestingConnection || appState.syncStatus.isSyncing)

                    Button {
                        Task { await appState.syncNow() }
                    } label: {
                        if appState.syncStatus.isSyncing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(appState.syncStatus.isSyncing || !appState.hasSyncToken || appState.settings.syncConfig.normalizedWorkerBaseURL.isEmpty)

                    Spacer()
                }

                if let msg = testStatusMessage {
                    HStack(spacing: 6) {
                        Image(systemName: testStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(testStatusIsError ? .red : Color.emeraldAccent)
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(testStatusIsError ? Color.red : Color.primary)
                    }
                }
            }

            Section("Mac mini Host / Remote Relay") {
                Picker("Relay Mode", selection: Binding(
                    get: { appState.settings.syncConfig.hostRelayMode },
                    set: { mode in
                        appState.settings.syncConfig.hostRelayMode = mode
                        appState.saveSettings()
                        if mode == .macMiniHost {
                            appState.startRelayHostLoopIfNeeded()
                        }
                    }
                )) {
                    ForEach(HostRelayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Text(relayModeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if appState.settings.syncConfig.hostRelayMode != .off {
                    Picker("Relay Poll Interval", selection: Binding(
                        get: { nearestRelayInterval(appState.settings.syncConfig.relayPollIntervalSeconds) },
                        set: {
                            appState.settings.syncConfig.relayPollIntervalSeconds = $0
                            appState.saveSettings()
                        }
                    )) {
                        ForEach(relayPollOptions, id: \.seconds) { opt in
                            Text(opt.label).tag(opt.seconds)
                        }
                    }
                }

                HStack {
                    Text("Recent Relay Jobs (\(appState.recentRelayJobs.count))")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button {
                        Task { await appState.refreshRelayJobs() }
                    } label: {
                        Label("Refresh Jobs", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(!appState.hasSyncToken || appState.settings.syncConfig.normalizedWorkerBaseURL.isEmpty)
                }

                if appState.recentRelayJobs.isEmpty {
                    Text("No relay jobs recorded yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.recentRelayJobs.prefix(8)) { job in
                        HStack(alignment: .center, spacing: 8) {
                            Circle()
                                .fill(relayStatusColor(job.status))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(job.status.displayName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(relayStatusColor(job.status))
                                    if let model = job.modelUsed, !model.isEmpty {
                                        Text("· \(model)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if job.toolCallCount > 0 {
                                        Text("· \(job.toolCallCount) tool\(job.toolCallCount == 1 ? "" : "s")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(job.createdAt.formatted(date: .omitted, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                let detail = job.errorMessage ?? (job.progressText.isEmpty ? (job.encrypted ? "[Encrypted prompt]" : job.prompt) : job.progressText)
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if !job.status.isTerminal {
                                Button("Cancel", role: .destructive) {
                                    Task { await appState.cancelRelayJob(id: job.id) }
                                }
                                .controlSize(.mini)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("Security & Privacy") {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.title3)
                        .foregroundStyle(Color.emeraldAccent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Keychain Secrets Stay Device-Only")
                            .font(.callout.weight(.semibold))
                        Text("Emerald syncs your conversations, bots, non-secret settings, Gmail account metadata, scheduled tasks, and run history. API keys, Starling Bank PATs, Gmail OAuth tokens, and your sync token/passphrase remain strictly inside each device's local Keychain and are never uploaded.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var syncStatusBadge: some View {
        switch appState.syncStatus {
        case .idle:
            Label("Idle", systemImage: "circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .syncing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Syncing...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .succeeded(let date, let pushed, let pulled):
            Label(
                "Pushed \(pushed), pulled \(pulled) · \(date.formatted(date: .omitted, time: .shortened))",
                systemImage: "checkmark.circle.fill"
            )
            .font(.caption)
            .foregroundStyle(Color.emeraldAccent)
        case .failed(let err):
            Label(err, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    private func nearestInterval(_ value: Double) -> Double {
        intervalOptions.min(by: { abs($0.seconds - value) < abs($1.seconds - value) })?.seconds ?? 60
    }

    private func nearestRelayInterval(_ value: Double) -> Double {
        relayPollOptions.min(by: { abs($0.seconds - value) < abs($1.seconds - value) })?.seconds ?? 3
    }

    private var relayModeDescription: String {
        switch appState.settings.syncConfig.hostRelayMode {
        case .off:
            return "Chats execute directly on this device using its configured endpoints."
        case .macMiniHost:
            return "This Mac polls Cloudflare D1 for queued iPhone/iPad prompts, executes them locally on minillm + Starling/Gmail MCP under Remote Relay safety rules, and syncs replies back."
        case .remoteClient:
            return "Prompts sent from this device are queued via Cloudflare D1 and executed remotely on your always-on Mac mini Host."
        }
    }

    private func relayStatusColor(_ status: RelayJobStatus) -> Color {
        switch status {
        case .completed: return Color.emeraldAccent
        case .running, .claimed: return .blue
        case .queued: return .orange
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }

    private func saveToken() {
        let trimmed = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try appState.saveSyncToken(trimmed)
            tokenDraft = ""
            tokenFeedback = "Sync token saved securely in Keychain."
            tokenFeedbackIsError = false
        } catch {
            tokenFeedback = error.localizedDescription
            tokenFeedbackIsError = true
        }
    }

    private func savePassphrase() {
        let trimmed = passphraseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try appState.saveSyncPassphrase(trimmed)
            passphraseDraft = ""
            passphraseFeedback = "Encryption passphrase saved securely in Keychain."
            passphraseFeedbackIsError = false
        } catch {
            passphraseFeedback = error.localizedDescription
            passphraseFeedbackIsError = true
        }
    }

    private func runTestConnection() {
        isTestingConnection = true
        testStatusMessage = nil
        Task {
            let result = await appState.testSyncConnection()
            isTestingConnection = false
            switch result {
            case .success(let status):
                testStatusIsError = false
                let convs = status.count(for: .conversation)
                let tasks = status.count(for: .scheduledTask)
                let runs = status.count(for: .scheduledRun)
                let queuedSuffix = status.queuedJobCount.map { ", \($0) queued relay job(s)" } ?? ""
                testStatusMessage = "Connected! \(status.deviceCount) device(s), \(convs) chat(s), \(tasks) task(s), \(runs) run(s)\(queuedSuffix)."
            case .failure(let error):
                testStatusIsError = true
                testStatusMessage = error.localizedDescription
            }
        }
    }
}
