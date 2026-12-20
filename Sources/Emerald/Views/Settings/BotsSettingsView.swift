import SwiftUI
import AppKit
import EmeraldCore

struct BotsSettingsView: View {
    @Environment(AppState.self) private var appState
    @State var selectedBotID: UUID?

    init(initialBotID: UUID? = nil) {
        _selectedBotID = State(initialValue: initialBotID)
    }

    var body: some View {
        HSplitView {
            // Left: Bots list
            VStack(spacing: 0) {
                List(selection: $selectedBotID) {
                    ForEach(appState.settings.bots) { bot in
                        HStack(spacing: 8) {
                            Image(systemName: bot.iconName)
                                .font(.callout)
                                .foregroundStyle(Color.emeraldAccent)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bot.name)
                                    .font(.callout.weight(.medium))
                                Text(bot.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if bot.kind == .banking {
                                Circle()
                                    .fill(bankingDotColor(for: bot))
                                    .frame(width: 7, height: 7)
                            } else if bot.kind == .mail {
                                Circle()
                                    .fill(mailDotColor(for: bot))
                                    .frame(width: 7, height: 7)
                            } else if bot.gmailAccess.enabled && !appState.authorizedGmailAccounts(for: bot).isEmpty {
                                Image(systemName: "envelope.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Color.emeraldAccent.opacity(0.85))
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(bot.id)
                    }
                }
                .listStyle(.inset)

                Divider()

                HStack(spacing: 8) {
                    Button {
                        addCustomBot()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Add Custom Bot")

                    Button {
                        if let id = selectedBotID {
                            appState.deleteCustomBot(id: id)
                            selectedBotID = appState.settings.bots.first?.id
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canDeleteSelected)
                    .help("Delete Custom Bot")

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .frame(minWidth: 195, idealWidth: 215, maxWidth: 245)

            // Right: Selected Bot editor
            if let bot = selectedBot {
                BotDetailEditorView(bot: bot)
                    .id(bot.id)
            } else {
                ContentUnavailableView("Select a Bot", systemImage: "cpu")
            }
        }
        .onAppear {
            if selectedBotID == nil {
                selectedBotID = appState.settings.bankingBot?.id ?? appState.settings.bots.first?.id
            }
        }
    }

    private var selectedBot: BotConfig? {
        guard let id = selectedBotID else { return nil }
        return appState.settings.bots.first(where: { $0.id == id })
    }

    private var canDeleteSelected: Bool {
        selectedBot?.kind == .custom
    }

    private func bankingDotColor(for bot: BotConfig) -> Color {
        let srvName = bot.managedMCPServerName ?? BotConfig.starlingMCPServerName
        if appState.mcpManager.serverState(named: srvName)?.connectionState.isConnected == true {
            return Color.emeraldAccent
        }
        return appState.hasStarlingToken(for: bot.id) ? .orange : .secondary.opacity(0.4)
    }

    private func mailDotColor(for bot: BotConfig) -> Color {
        if !appState.authorizedGmailAccounts(for: bot).isEmpty,
           appState.mcpManager.serverState(named: BotConfig.gmailMCPServerName)?.connectionState.isConnected == true {
            return Color.emeraldAccent
        }
        return !appState.settings.gmailAccounts.isEmpty ? .orange : .secondary.opacity(0.4)
    }

    private func addCustomBot() {
        let newBot = BotConfig(
            kind: .custom,
            name: "Custom Bot",
            subtitle: "Specialized assistant",
            iconName: "sparkles",
            systemPrompt: "You are a specialized assistant."
        )
        Task {
            await appState.updateBot(newBot)
            selectedBotID = newBot.id
        }
    }
}

struct BotSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    let botID: UUID

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Bot Settings")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            BotsSettingsView(initialBotID: botID)
        }
        .frame(width: 760, height: 580)
    }
}

// MARK: - Bot Detail Editor

private struct BotDetailEditorView: View {
    @Environment(AppState.self) private var appState
    let bot: BotConfig

    @State private var name: String
    @State private var subtitle: String
    @State private var iconName: String
    @State private var systemPrompt: String

    // Per-Bot QoS Routing & Failover
    @State private var preferredProfileID: UUID?
    @State private var preferredModelOverride: String
    @State private var fallbackProfileID: UUID?
    @State private var failoverTimeoutSeconds: Double

    // Per-Bot Google Mail Access (Shared Multi-Bot Email Scoping)
    @State private var gmailEnabled: Bool
    @State private var gmailRestrictAccounts: Bool
    @State private var gmailAllowedAccountIDs: Set<UUID>
    @State private var gmailAllowWriteTools: Bool
    @State private var gmailAutoApproveReadOnly: Bool
    @State private var showGmailAccountsSheet: Bool = false

    // Starling Banking settings
    @State private var watchedSpaceName: String
    @State private var paydayDay: Int
    @State private var paydayOverride: String
    @State private var useSandbox: Bool
    @State private var autoApproveReadOnlyTools: Bool

    // Starling PAT (ephemeral input, saved strictly to macOS Keychain)
    @State private var tokenDraft: String = ""
    @State private var tokenFeedback: String?
    @State private var tokenFeedbackIsError: Bool = false
    @State private var isTestingStarling: Bool = false
    @State private var testResultText: String?
    @State private var testSucceeded: Bool?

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

            Section("Bot Identity & Instructions") {
                TextField("Bot Name", text: $name)
                    .disabled(bot.kind == .general)
                TextField("Subtitle", text: $subtitle)
                if bot.kind == .custom {
                    TextField("SF Symbol Icon", text: $iconName)
                        .font(.body.monospaced())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("System Prompt")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $systemPrompt)
                        .font(.callout)
                        .frame(height: 110)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                }

                HStack {
                    Spacer()
                    Button("Save Bot Settings") {
                        saveBotConfig()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showGmailAccountsSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text("Google Mail Accounts (Personal & Workspace)")
                        .font(.headline)
                    Spacer()
                    Button("Done") { showGmailAccountsSheet = false }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider()
                GmailSettingsView()
            }
            .frame(width: 780, height: 580)
        }
    }

    // MARK: - Per-Bot Google Mail Access (Multi-Bot Email Scoping)

    private var gmailAccessSection: some View {
        let allAccounts = appState.settings.gmailAccounts
        let authorizedCount = allAccounts.filter { $0.isEnabled && appState.hasGmailAuthorization(for: $0.id) }.count

        return Section {
            Toggle("Allow this bot to access Google Mail (Gmail MCP)", isOn: $gmailEnabled)

            if gmailEnabled {
                if allAccounts.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "envelope.badge")
                            .foregroundStyle(.orange)
                        Text("No Gmail accounts configured yet. Add Personal or Google Workspace accounts once, then share them across bots.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Manage Gmail Accounts...") {
                            showGmailAccountsSheet = true
                        }
                        .controlSize(.small)
                    }
                } else {
                    Picker("Account Scope", selection: $gmailRestrictAccounts) {
                        Text("All Connected Accounts (\(authorizedCount) authorized)").tag(false)
                        Text("Selected Accounts Only").tag(true)
                    }

                    if gmailRestrictAccounts {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(allAccounts) { acct in
                                let isAuth = appState.hasGmailAuthorization(for: acct.id)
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
                                    HStack(spacing: 6) {
                                        Image(systemName: acct.accountType.iconName)
                                            .foregroundStyle(Color.emeraldAccent)
                                        Text(acct.displayTitle)
                                            .font(.callout)
                                        Text(acct.accountType.badgeText)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        if !isAuth {
                                            Text("(Not signed in)")
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Toggle("Allow Draft, Send & Label-Modify tools", isOn: $gmailAllowWriteTools)
                    Toggle("Auto-approve read-only Gmail tools", isOn: $gmailAutoApproveReadOnly)

                    HStack {
                        Text("Read-only search & reading can auto-approve; creating drafts, sending emails, and modifying labels still ask for your approval.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Manage Gmail Accounts...") {
                            showGmailAccountsSheet = true
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
            }
        } header: {
            Text("Email Access (Google Mail MCP)")
        }
    }

    // MARK: - Per-Bot QoS Model Routing & Failover

    private var qosRoutingSection: some View {
        let pinnedProfile = preferredProfileID.flatMap { id in
            appState.settings.endpointProfiles.first(where: { $0.id == id })
        }

        return Section {
            Picker("Primary Endpoint", selection: $preferredProfileID) {
                Text("Use Global Default (\(appState.settings.activeProfile.name))")
                    .tag(UUID?.none)
                Divider()
                ForEach(appState.settings.endpointProfiles) { profile in
                    Text("\(profile.name) (\(profile.providerKind.shortBadge))")
                        .tag(UUID?.some(profile.id))
                }
            }

            if let pinned = pinnedProfile, !pinned.isOnDevice {
                if !pinned.availableModels.isEmpty {
                    Picker("Pinned Model", selection: $preferredModelOverride) {
                        Text("Profile Default (\(pinned.selectedModel))").tag("")
                        Divider()
                        ForEach(pinned.availableModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                }

                TextField("Model Override (optional)", text: $preferredModelOverride)
                    .font(.body.monospaced())
            }

            Picker("Automatic Failover", selection: $fallbackProfileID) {
                Text("None (No automatic failover)").tag(UUID?.none)
                Divider()
                ForEach(appState.settings.endpointProfiles.filter { $0.id != (preferredProfileID ?? appState.settings.activeProfileID) }) { profile in
                    Text("\(profile.name) (\(profile.providerKind.shortBadge))")
                        .tag(UUID?.some(profile.id))
                }
            }

            if fallbackProfileID != nil {
                HStack {
                    Text("Failover Timeout SLA")
                    Spacer()
                    Slider(value: $failoverTimeoutSeconds, in: 4...45, step: 1)
                        .frame(width: 170)
                    Text("\(Int(failoverTimeoutSeconds))s")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }

                Text("If the primary provider is offline, rate-limited (429), returns 5xx, or doesn't respond within \(Int(failoverTimeoutSeconds))s, Emerald automatically fails over to the backup provider.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Model Routing & Failover (QoS)")
        }
    }

    // MARK: - Starling API Token Section (Keychain-Only)

    @ViewBuilder
    private var starlingTokenSection: some View {
        let hasToken = appState.hasStarlingToken(for: bot.id)
        let masked = appState.starlingTokenMaskedPreview(for: bot.id)
        let srvName = bot.managedMCPServerName ?? BotConfig.starlingMCPServerName
        let runtime = appState.mcpManager.serverState(named: srvName)

        Section {
            HStack(spacing: 8) {
                Image(systemName: hasToken ? "lock.shield.fill" : "key.fill")
                    .foregroundStyle(hasToken ? Color.emeraldAccent : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hasToken ? "Starling API Token Stored in macOS Keychain" : "Starling Bank API Token Required")
                        .font(.callout.weight(.medium))
                    if let masked {
                        Text("Device-only Keychain (no iCloud sync) · \(masked)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Paste a read-only Personal Access Token from the Starling Developer Portal.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if hasToken {
                    Button("Remove", role: .destructive) {
                        Task {
                            await appState.clearStarlingToken(for: bot.id)
                            tokenDraft = ""
                            tokenFeedback = "Token removed from Keychain."
                            tokenFeedbackIsError = false
                            testResultText = nil
                        }
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                SecureField(hasToken ? "Paste new token to replace existing..." : "Paste Starling Bank Personal Access Token...", text: $tokenDraft)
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

            HStack(spacing: 10) {
                Button {
                    runStarlingConnectionTest()
                } label: {
                    if isTestingStarling {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Test Starling Connection", systemImage: "checkmark.shield")
                    }
                }
                .disabled(!hasToken || isTestingStarling)

                if let runtime {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(runtime.connectionState.isConnected ? Color.emeraldAccent : .orange)
                            .frame(width: 7, height: 7)
                        Text(runtime.connectionState.isConnected
                             ? "Starling MCP connected (\(runtime.tools.count) tools)"
                             : runtime.connectionState.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button("Starling Developer Portal") {
                    if let url = URL(string: "https://developer.starlingbank.com/personal/list") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if let res = testResultText {
                ScrollView {
                    Text(res)
                        .font(.caption.monospaced())
                        .foregroundStyle(testSucceeded == true ? Color.primary : Color.red)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            Text("Read-only scopes needed: account:read, balance:read, transaction:read, mandate:read, space:read, savings-goal:read, standing-order-own:read. Emerald never moves money or edits mandates.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } header: {
            Text("Starling Bank API Token")
        }
    }

    // MARK: - Pot Watch Settings

    private var starlingPotWatchSection: some View {
        Section("Pot Watch Configuration") {
            TextField("Watched Bills Space Name", text: $watchedSpaceName)
            Stepper("Usual Payday Day: \(paydayDay)th of month", value: $paydayDay, in: 1...31)
            TextField("Next Payday Override (optional YYYY-MM-DD)", text: $paydayOverride)
                .font(.body.monospaced())
            Toggle("Auto-approve read-only Starling MCP tools", isOn: $autoApproveReadOnlyTools)
            Toggle("Use Starling Sandbox API (api-sandbox.starlingbank.com)", isOn: $useSandbox)
        }
    }

    private func saveToken() {
        let toSave = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !toSave.isEmpty else { return }
        Task {
            do {
                try await appState.saveStarlingToken(toSave, for: bot.id)
                tokenDraft = ""
                tokenFeedback = "Saved to macOS Keychain & connected Starling MCP server."
                tokenFeedbackIsError = false
            } catch {
                tokenFeedback = error.localizedDescription
                tokenFeedbackIsError = true
            }
        }
    }

    private func saveBotConfig() {
        var updated = bot
        updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? bot.name : name
        updated.subtitle = subtitle
        updated.iconName = iconName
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
        }
    }

    private func runStarlingConnectionTest() {
        isTestingStarling = true
        testResultText = nil
        saveBotConfig()
        Task {
            let result = await appState.testStarlingConnection(for: bot.id)
            isTestingStarling = false
            switch result {
            case .success(let text):
                testSucceeded = true
                testResultText = text
            case .failure(let error):
                testSucceeded = false
                testResultText = error.localizedDescription
            }
        }
    }
}
