import SwiftUI
import UIKit
import EmeraldCore
import EmeraldUI

struct IOSBotsView: View {
    @Environment(AppState.self) private var appState
    @State private var showAddBotSheet = false

    var body: some View {
        NavigationStack {
            List {
                Section("Built-In Bots") {
                    ForEach(appState.settings.bots.filter { $0.kind != .custom }) { bot in
                        NavigationLink {
                            IOSBotEditorView(bot: bot)
                        } label: {
                            botRow(for: bot)
                        }
                    }
                }

                let customBots = appState.settings.bots.filter { $0.kind == .custom }
                Section("Custom Bots") {
                    if customBots.isEmpty {
                        Text("Tap + to create a custom bot with its own system prompt, model routing, and Gmail scope.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(customBots) { bot in
                            NavigationLink {
                                IOSBotEditorView(bot: bot)
                            } label: {
                                botRow(for: bot)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    appState.deleteCustomBot(id: bot.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Bots")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddBotSheet = true
                    } label: {
                        Label("Add Custom Bot", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddBotSheet) {
                IOSAddCustomBotSheet()
            }
        }
    }

    private func botRow(for bot: BotConfig) -> some View {
        let routingSummary: String = {
            if let pid = bot.preferredProfileID,
               let ep = appState.settings.endpointProfiles.first(where: { $0.id == pid }) {
                return ep.name
            }
            return "Global default (\(appState.settings.activeProfile.name))"
        }()

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.emeraldAccent.opacity(0.15))
                    .frame(width: 38, height: 38)
                Image(systemName: bot.iconName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.emeraldAccent)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(bot.name)
                        .font(.headline)
                    if bot.id == appState.activeBot.id {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.emeraldAccent.opacity(0.16))
                            .foregroundStyle(Color.emeraldAccent)
                            .clipShape(Capsule())
                    }
                }
                Text(bot.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(routingSummary)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if bot.kind == .banking {
                Image(systemName: appState.hasStarlingToken(for: bot.id) ? "lock.shield.fill" : "key.fill")
                    .font(.footnote)
                    .foregroundStyle(appState.hasStarlingToken(for: bot.id) ? Color.emeraldAccent : .orange)
            } else if bot.gmailAccess.enabled {
                Image(systemName: "envelope.fill")
                    .font(.caption)
                    .foregroundStyle(Color.emeraldAccent.opacity(0.85))
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Modal Sheet Wrapper (Opened from Chat)

struct IOSBotEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    let botID: UUID

    var body: some View {
        NavigationStack {
            if let bot = appState.settings.bots.first(where: { $0.id == botID }) {
                IOSBotEditorView(bot: bot)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { dismiss() }
                        }
                    }
            } else {
                ContentUnavailableView("Bot Not Found", systemImage: "cpu")
            }
        }
    }
}

// MARK: - Add Custom Bot Sheet

private struct IOSAddCustomBotSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var name: String = ""
    @State private var subtitle: String = ""
    @State private var iconName: String = "sparkles"
    @State private var systemPrompt: String = "You are a specialized, concise assistant."

    private let iconChoices = [
        "sparkles", "cpu.fill", "terminal.fill", "doc.text.fill",
        "magnifyingglass", "book.fill", "lightbulb.fill", "hammer.fill",
        "chart.bar.fill", "globe", "envelope.fill", "sterlingsign.circle.fill"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Bot Name", text: $name)
                    TextField("Subtitle", text: $subtitle)
                }

                Section("Icon") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 10)], spacing: 10) {
                        ForEach(iconChoices, id: \.self) { symbol in
                            Button {
                                iconName = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .frame(width: 44, height: 44)
                                    .background(iconName == symbol ? Color.emeraldAccent.opacity(0.2) : Color(uiColor: .secondarySystemFill))
                                    .foregroundStyle(iconName == symbol ? Color.emeraldAccent : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)

                    TextField("Custom SF Symbol Name", text: $iconName)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("System Prompt") {
                    TextEditor(text: $systemPrompt)
                        .font(.body)
                        .frame(minHeight: 120)
                }
            }
            .navigationTitle("New Custom Bot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanSub = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let newBot = BotConfig(
                            kind: .custom,
                            name: cleanName.isEmpty ? "Custom Bot" : cleanName,
                            subtitle: cleanSub.isEmpty ? "Specialized assistant" : cleanSub,
                            iconName: iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "sparkles" : iconName,
                            systemPrompt: systemPrompt
                        )
                        Task {
                            await appState.updateBot(newBot)
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - Per-Bot Detailed Editor

struct IOSBotEditorView: View {
    @Environment(AppState.self) private var appState
    let bot: BotConfig

    @State private var name: String
    @State private var subtitle: String
    @State private var iconName: String
    @State private var systemPrompt: String

    // Model Routing & QoS Failover
    @State private var preferredProfileID: UUID?
    @State private var preferredModelOverride: String
    @State private var fallbackProfileID: UUID?
    @State private var failoverTimeoutSeconds: Double

    // Gmail Access
    @State private var gmailEnabled: Bool
    @State private var gmailRestrictAccounts: Bool
    @State private var gmailAllowedAccountIDs: Set<UUID>
    @State private var gmailAllowWriteTools: Bool
    @State private var gmailAutoApproveReadOnly: Bool

    // Starling Banking (Pot Watch + iOS Keychain PAT)
    @State private var watchedSpaceName: String
    @State private var paydayDay: Int
    @State private var paydayOverride: String
    @State private var useSandbox: Bool
    @State private var autoApproveReadOnlyTools: Bool

    @State private var tokenDraft: String = ""
    @State private var tokenFeedback: String?
    @State private var tokenFeedbackIsError: Bool = false
    @State private var savedBanner: Bool = false
    @State private var saveHapticTrigger: Int = 0

    init(bot: BotConfig) {
        self.bot = bot
        _name = State(initialValue: bot.name)
        _subtitle = State(initialValue: bot.subtitle)
        _iconName = State(initialValue: bot.iconName)
        _systemPrompt = State(initialValue: bot.systemPrompt)

        _preferredProfileID = State(initialValue: bot.preferredProfileID)
        _preferredModelOverride = State(initialValue: bot.preferredModelOverride ?? "")
        _fallbackProfileID = State(initialValue: bot.fallbackProfileID)
        _failoverTimeoutSeconds = State(initialValue: bot.failoverTimeoutSeconds ?? 12.0)

        _gmailEnabled = State(initialValue: bot.gmailAccess.enabled)
        _gmailRestrictAccounts = State(initialValue: !bot.gmailAccess.allowedAccountIDs.isEmpty)
        _gmailAllowedAccountIDs = State(initialValue: Set(bot.gmailAccess.allowedAccountIDs))
        _gmailAllowWriteTools = State(initialValue: bot.gmailAccess.allowWriteTools)
        _gmailAutoApproveReadOnly = State(initialValue: bot.gmailAccess.autoApproveReadOnlyTools)

        let s = bot.starlingSettings ?? StarlingBotSettings()
        _watchedSpaceName = State(initialValue: s.watchedSpaceName)
        _paydayDay = State(initialValue: s.paydayDay)
        _paydayOverride = State(initialValue: s.paydayOverride)
        _useSandbox = State(initialValue: s.useSandbox)
        _autoApproveReadOnlyTools = State(initialValue: s.autoApproveReadOnlyTools)
    }

    var body: some View {
        Form {
            qosRoutingSection
            gmailAccessSection

            if bot.kind == .banking {
                starlingTokenSection
                starlingPotWatchSection
            }

            identitySection

            if savedBanner {
                Section {
                    Label("Bot settings saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.emeraldAccent)
                }
            }
        }
        .navigationTitle(bot.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saveBotConfig()
                }
                .fontWeight(.semibold)
                .sensoryFeedback(.success, trigger: saveHapticTrigger)
            }
        }
    }

    // MARK: - Model Routing & QoS Failover

    private var qosRoutingSection: some View {
        let pinnedProfile = preferredProfileID.flatMap { id in
            appState.settings.endpointProfiles.first(where: { $0.id == id })
        }

        return Section {
            Picker("Primary Endpoint", selection: $preferredProfileID) {
                Text("Global Default (\(appState.settings.activeProfile.name))")
                    .tag(UUID?.none)
                ForEach(appState.settings.endpointProfiles) { profile in
                    Text("\(profile.name) (\(profile.providerKind.shortBadge))")
                        .tag(UUID?.some(profile.id))
                }
            }

            if let pinned = pinnedProfile, !pinned.isOnDevice {
                if !pinned.availableModels.isEmpty {
                    Picker("Pinned Model", selection: $preferredModelOverride) {
                        Text("Profile Default (\(pinned.selectedModel))").tag("")
                        ForEach(pinned.availableModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                }

                TextField("Model Override (optional)", text: $preferredModelOverride)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Picker("Automatic Failover", selection: $fallbackProfileID) {
                Text("None").tag(UUID?.none)
                ForEach(appState.settings.endpointProfiles.filter {
                    $0.id != (preferredProfileID ?? appState.settings.activeProfileID)
                }) { profile in
                    Text("\(profile.name) (\(profile.providerKind.shortBadge))")
                        .tag(UUID?.some(profile.id))
                }
            }

            if fallbackProfileID != nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Failover Timeout SLA")
                        Spacer()
                        Text("\(Int(failoverTimeoutSeconds))s")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $failoverTimeoutSeconds, in: 4...45, step: 1)
                }
            }
        } header: {
            Text("Model Routing & QoS Failover")
        } footer: {
            Text("If the primary endpoint is offline, rate-limited (429), returns 5xx, or times out, Emerald automatically fails over to the backup endpoint.")
        }
    }

    // MARK: - Email Access (Google Mail Scoping)

    private var gmailAccessSection: some View {
        let allAccounts = appState.settings.gmailAccounts
        let authorizedCount = allAccounts.filter { $0.isEnabled && appState.hasGmailAuthorization(for: $0.id) }.count

        return Section {
            if bot.kind == .mail || gmailEnabled {
                streamableSSEStatusRow(
                    serverName: BotConfig.gmailMCPServerName,
                    serviceDisplayName: "Google Mail MCP"
                )
            }

            Toggle("Allow Google Mail Access", isOn: $gmailEnabled)

            if gmailEnabled {
                if allAccounts.isEmpty {
                    Text("No Gmail accounts configured yet. Add Personal or Google Workspace accounts in Settings → Email (Gmail).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Account Scope", selection: $gmailRestrictAccounts) {
                        Text("All Accounts (\(authorizedCount) authorized)").tag(false)
                        Text("Selected Accounts Only").tag(true)
                    }

                    if gmailRestrictAccounts {
                        ForEach(allAccounts) { acct in
                            Toggle(isOn: Binding(
                                get: { gmailAllowedAccountIDs.contains(acct.id) },
                                set: { checked in
                                    if checked {
                                        gmailAllowedAccountIDs.insert(acct.id)
                                    } else {
                                        gmailAllowedAccountIDs.remove(acct.id)
                                    }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(acct.displayTitle)
                                        Text(acct.accountType.badgeText)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !appState.hasGmailAuthorization(for: acct.id) {
                                        Text("Not authorized in this device's Keychain")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }

                    Toggle("Allow Draft, Send & Label Tools", isOn: $gmailAllowWriteTools)
                    Toggle("Auto-Approve Read-Only Tools", isOn: $gmailAutoApproveReadOnly)
                }
            }
        } header: {
            Text("Email Access (Google Mail)")
        } footer: {
            Text("Read-only search and reading can auto-approve; write tools (drafts, sending, labels) still require explicit approval.")
        }
    }

    // MARK: - Starling Bank PAT (iOS Keychain)

    private var starlingTokenSection: some View {
        let hasToken = appState.hasStarlingToken(for: bot.id)
        let masked = appState.starlingTokenMaskedPreview(for: bot.id)
        let starlingServerName = bot.managedMCPServerName ?? BotConfig.starlingMCPServerName

        return Section {
            streamableSSEStatusRow(
                serverName: starlingServerName,
                serviceDisplayName: "Starling Banking MCP"
            )

            HStack(spacing: 10) {
                Image(systemName: hasToken ? "lock.shield.fill" : "key.fill")
                    .font(.title3)
                    .foregroundStyle(hasToken ? Color.emeraldAccent : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hasToken ? "Token Stored in iOS Keychain" : "Starling Personal Access Token")
                        .font(.subheadline.weight(.medium))
                    if let masked {
                        Text("Device-only Keychain · \(masked)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Paste a read-only Personal Access Token from the Starling Developer Portal.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SecureField(
                hasToken ? "Paste new PAT to replace..." : "Paste Starling Personal Access Token...",
                text: $tokenDraft
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            HStack(spacing: 12) {
                Button("Save Token to Keychain") {
                    saveStarlingPAT()
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
                .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if hasToken {
                    Button("Remove", role: .destructive) {
                        Task {
                            await appState.clearStarlingToken(for: bot.id)
                            tokenDraft = ""
                            tokenFeedback = "Starling token removed from iOS Keychain."
                            tokenFeedbackIsError = false
                        }
                    }
                }
            }

            if let fb = tokenFeedback {
                Label(fb, systemImage: tokenFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(tokenFeedbackIsError ? .red : Color.emeraldAccent)
            }

            if let portalURL = URL(string: "https://developer.starlingbank.com/personal/list") {
                Link(destination: portalURL) {
                    Label("Open Starling Developer Portal", systemImage: "safari")
                }
            }
        } header: {
            Text("Starling Bank API Token")
        } footer: {
            Text("Your Starling PAT stays strictly in this device's Keychain and is never synced to Cloudflare. Read-only scopes needed: account:read, balance:read, transaction:read, mandate:read, space:read, savings-goal:read, standing-order-own:read.")
        }
    }

    // MARK: - Pot Watch Settings

    private var starlingPotWatchSection: some View {
        Section("Pot Watch Configuration") {
            TextField("Watched Bills Space Name", text: $watchedSpaceName)
            Stepper("Usual Payday: \(paydayDay)th", value: $paydayDay, in: 1...31)
            TextField("Next Payday Override (YYYY-MM-DD)", text: $paydayOverride)
                .font(.body.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("Auto-Approve Read-Only Tools", isOn: $autoApproveReadOnlyTools)
            Toggle("Use Starling Sandbox API", isOn: $useSandbox)
        }
    }

    // MARK: - Identity & System Prompt

    private var identitySection: some View {
        Section("Identity & System Prompt") {
            TextField("Bot Name", text: $name)
                .disabled(bot.kind == .general)
            TextField("Subtitle", text: $subtitle)
            if bot.kind == .custom {
                TextField("SF Symbol Icon", text: $iconName)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("System Prompt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $systemPrompt)
                    .font(.callout)
                    .frame(minHeight: 130)
            }
        }
    }

    // MARK: - Streamable HTTP / SSE Live Connection Status Helper

    @ViewBuilder
    private func streamableSSEStatusRow(serverName: String, serviceDisplayName: String) -> some View {
        let runtime = appState.mcpManager.serverState(named: serverName)
        let isConnectedViaSSE = runtime?.config.transport == .http && runtime?.connectionState.isConnected == true
        let isMacMiniRelay = appState.settings.syncConfig.hostRelayMode == .remoteClient

        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isConnectedViaSSE ? "checkmark.circle.fill" : (isMacMiniRelay ? "desktopcomputer" : "dot.radiowaves.left.and.right"))
                .font(.body)
                .foregroundStyle(isConnectedViaSSE || isMacMiniRelay ? Color.emeraldAccent : .orange)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                if isConnectedViaSSE, let runtime {
                    Text("Connected via Streamable HTTP / SSE (\(runtime.tools.count) tools)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.emeraldAccent)
                    Text("\(serviceDisplayName) is live directly on this device via the Mac mini SSE Gateway.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if isMacMiniRelay {
                    Text("Routed via Mac mini Relay Mode")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.emeraldAccent)
                    Text("Or connect directly on iOS in Settings → MCP Servers → Mac mini Streamable HTTP / SSE Gateway.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(serviceDisplayName) not connected on iOS")
                        .font(.subheadline.weight(.medium))
                    Text("Connect via Settings → MCP Servers → Mac mini Streamable HTTP / SSE Gateway, or enable Mac mini Relay Mode in Cloudflare Sync.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Actions

    private func saveStarlingPAT() {
        let trimmed = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                try await appState.saveStarlingToken(trimmed, for: bot.id)
                tokenDraft = ""
                tokenFeedback = "Saved securely in iOS Keychain."
                tokenFeedbackIsError = false
                saveHapticTrigger += 1
            } catch {
                tokenFeedback = error.localizedDescription
                tokenFeedbackIsError = true
            }
        }
    }

    private func saveBotConfig() {
        var updated = bot
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.name = cleanName.isEmpty ? bot.name : cleanName
        updated.subtitle = subtitle
        updated.iconName = iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? bot.iconName : iconName
        updated.systemPrompt = systemPrompt
        updated.preferredProfileID = preferredProfileID
        let cleanModel = preferredModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.preferredModelOverride = cleanModel.isEmpty ? nil : cleanModel
        updated.fallbackProfileID = fallbackProfileID
        updated.failoverTimeoutSeconds = fallbackProfileID != nil ? failoverTimeoutSeconds : nil
        updated.gmailAccess = BotGmailAccess(
            enabled: gmailEnabled,
            allowedAccountIDs: gmailRestrictAccounts ? Array(gmailAllowedAccountIDs) : [],
            allowWriteTools: gmailAllowWriteTools,
            autoApproveReadOnlyTools: gmailAutoApproveReadOnly
        )
        if bot.kind == .banking {
            updated.starlingSettings = StarlingBotSettings(
                watchedSpaceName: watchedSpaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Monthly Bills" : watchedSpaceName,
                paydayDay: paydayDay,
                paydayOverride: paydayOverride.trimmingCharacters(in: .whitespacesAndNewlines),
                useSandbox: useSandbox,
                autoApproveReadOnlyTools: autoApproveReadOnlyTools
            )
        }
        Task {
            await appState.updateBot(updated)
            saveHapticTrigger += 1
            savedBanner = true
            try? await Task.sleep(for: .seconds(2))
            savedBanner = false
        }
    }
}
