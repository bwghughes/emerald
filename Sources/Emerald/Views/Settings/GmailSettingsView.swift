import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EmeraldCore

struct GmailSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedAccountID: UUID?

    var body: some View {
        HSplitView {
            // Left: Configured Gmail accounts (Personal & Google Workspace)
            VStack(spacing: 0) {
                // Header with prominent multi-account summary & Add Account button
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Gmail Accounts")
                            .font(.headline)
                        Spacer()
                        Menu {
                            Button {
                                addAccount(type: .personal)
                            } label: {
                                Label("Personal Gmail (@gmail.com)", systemImage: "person.crop.circle")
                            }
                            Button {
                                addAccount(type: .workspace)
                            } label: {
                                Label("Google Workspace Account", systemImage: "building.2.crop.circle")
                            }
                            let reusable = appState.settings.gmailAccounts.filter { !$0.oauthClientID.isEmpty }
                            if !reusable.isEmpty {
                                Divider()
                                ForEach(reusable) { source in
                                    Button {
                                        addAccountReusingOAuth(from: source)
                                    } label: {
                                        Label("Add Another (Reuse '\(source.label)' OAuth)", systemImage: "doc.on.doc")
                                    }
                                }
                            }
                        } label: {
                            Label("Add", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .help("Add another Personal or Google Workspace Gmail account")
                    }

                    let authCount = appState.settings.gmailAccounts.filter { $0.isEnabled && appState.hasGmailAuthorization(for: $0.id) }.count
                    let wsCount = appState.settings.gmailAccounts.filter { $0.accountType == .workspace }.count
                    let personalCount = appState.settings.gmailAccounts.filter { $0.accountType == .personal }.count
                    Text("\(authCount)/\(appState.settings.gmailAccounts.count) signed in · \(wsCount) Workspace, \(personalCount) Personal")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                Divider()

                List(selection: $selectedAccountID) {
                    ForEach(appState.settings.gmailAccounts) { account in
                        HStack(spacing: 8) {
                            Image(systemName: account.accountType.iconName)
                                .font(.callout)
                                .foregroundStyle(Color.emeraldAccent)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(account.label.isEmpty ? "Untitled Account" : account.label)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text(account.accountType.badgeText)
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(account.accountType == .workspace ? Color.blue.opacity(0.15) : Color.emeraldAccent.opacity(0.15))
                                        .foregroundStyle(account.accountType == .workspace ? Color.blue : Color.emeraldAccent)
                                        .clipShape(Capsule())
                                }
                                Text(account.emailAddress.isEmpty ? "Not signed in yet" : account.emailAddress)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Circle()
                                .fill(statusColor(for: account))
                                .frame(width: 7, height: 7)
                        }
                        .padding(.vertical, 3)
                        .tag(account.id)
                    }
                }
                .listStyle(.inset)

                Divider()

                HStack(spacing: 8) {
                    Menu {
                        Button {
                            addAccount(type: .personal)
                        } label: {
                            Label("Add Personal Gmail (@gmail.com)", systemImage: "person.crop.circle")
                        }
                        Button {
                            addAccount(type: .workspace)
                        } label: {
                            Label("Add Google Workspace Account", systemImage: "building.2.crop.circle")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 24)
                    .help("Add Personal or Google Workspace Account")

                    Button {
                        if let id = selectedAccountID {
                            Task {
                                await appState.deleteGmailAccount(id: id)
                                selectedAccountID = appState.settings.gmailAccounts.first?.id
                            }
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(selectedAccountID == nil)
                    .help("Remove Selected Gmail Account")

                    Spacer()

                    let srv = appState.mcpManager.serverState(named: BotConfig.gmailMCPServerName)
                    if let srv, srv.connectionState.isConnected {
                        Text("MCP: \(srv.tools.count) tools")
                            .font(.caption2)
                            .foregroundStyle(Color.emeraldAccent)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .frame(minWidth: 220, idealWidth: 245, maxWidth: 280)

            // Right: Account detail editor or empty welcome
            if let account = selectedAccount {
                GmailAccountDetailView(
                    account: account,
                    onAddAnotherReusingOAuth: { source in
                        addAccountReusingOAuth(from: source)
                    }
                )
                .id(account.id)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "envelope.badge.shield.half.filled")
                        .font(.system(size: 36))
                        .foregroundStyle(Color.emeraldAccent)
                    Text("Connect Personal & Google Workspace Mail")
                        .font(.headline)
                    Text("Configure your Google accounts once here, then grant each Bot (Mail, General, Banking, or Custom Bots) access to all accounts or only specific ones.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                    HStack(spacing: 10) {
                        Button {
                            addAccount(type: .personal)
                        } label: {
                            Label("Add Personal Gmail", systemImage: "person.crop.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.emeraldAccent)

                        Button {
                            addAccount(type: .workspace)
                        } label: {
                            Label("Add Google Workspace", systemImage: "building.2.crop.circle")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            }
        }
        .onAppear {
            if selectedAccountID == nil {
                selectedAccountID = appState.settings.gmailAccounts.first?.id
            }
        }
    }

    private var selectedAccount: GmailAccountConfig? {
        guard let id = selectedAccountID else { return nil }
        return appState.settings.gmailAccounts.first(where: { $0.id == id })
    }

    private func statusColor(for account: GmailAccountConfig) -> Color {
        guard account.isEnabled else { return .secondary.opacity(0.35) }
        if appState.hasGmailAuthorization(for: account.id) {
            return Color.emeraldAccent
        }
        return .orange
    }

    private func addAccount(type: GmailAccountType) {
        let count = appState.settings.gmailAccounts.filter { $0.accountType == type }.count
        let defaultLabel = type == .workspace
            ? (count == 0 ? "Work" : "Work \(count + 1)")
            : (count == 0 ? "Personal" : "Personal \(count + 1)")
        let newAccount = GmailAccountConfig(
            label: defaultLabel,
            accountType: type,
            accessMode: .readAndDraft,
            isEnabled: true
        )
        Task {
            await appState.upsertGmailAccount(newAccount)
            selectedAccountID = newAccount.id
        }
    }

    private func addAccountReusingOAuth(from source: GmailAccountConfig) {
        let count = appState.settings.gmailAccounts.count + 1
        let newAccount = GmailAccountConfig(
            label: "Account \(count)",
            accountType: source.accountType,
            hostedDomain: source.accountType == .workspace ? source.hostedDomain : "",
            oauthClientID: source.oauthClientID,
            accessMode: source.accessMode,
            isEnabled: true
        )
        let existingSecret = appState.readGmailCredentials(for: source.id)?.clientSecret
        Task {
            await appState.upsertGmailAccount(
                newAccount,
                clientSecret: (existingSecret?.isEmpty == false) ? existingSecret : nil
            )
            selectedAccountID = newAccount.id
        }
    }
}

// MARK: - Gmail Account Editor

private struct GmailAccountDetailView: View {
    @Environment(AppState.self) private var appState
    let account: GmailAccountConfig
    let onAddAnotherReusingOAuth: (GmailAccountConfig) -> Void

    @State private var label: String
    @State private var emailAddress: String
    @State private var accountType: GmailAccountType
    @State private var hostedDomain: String
    @State private var oauthClientID: String
    @State private var clientSecretDraft: String = ""
    @State private var accessMode: GmailAccessMode
    @State private var isEnabled: Bool

    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false
    @State private var isTesting: Bool = false
    @State private var testOutput: String?
    @State private var testSucceeded: Bool?
    @State private var showSetupGuide: Bool = false

    init(account: GmailAccountConfig, onAddAnotherReusingOAuth: @escaping (GmailAccountConfig) -> Void) {
        self.account = account
        self.onAddAnotherReusingOAuth = onAddAnotherReusingOAuth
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
        let isAuthorizing = appState.isAuthorizingGmailAccountID == account.id
        let storedCreds = appState.readGmailCredentials(for: account.id)
        let hasStoredSecret = !(storedCreds?.clientSecret.isEmpty ?? true)

        Form {
            Section("Account Profile") {
                TextField("Label (e.g. Personal, Work, Consulting)", text: $label)

                Picker("Account Type", selection: $accountType) {
                    ForEach(GmailAccountType.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                if accountType == .workspace {
                    TextField("Workspace Domain (optional, e.g. acme.com)", text: $hostedDomain)
                        .font(.body.monospaced())
                }

                TextField("Email Address (auto-filled on sign-in)", text: $emailAddress)
                    .font(.body.monospaced())

                Picker("Gmail API Access Mode", selection: $accessMode) {
                    ForEach(GmailAccessMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle("Account Enabled", isOn: $isEnabled)
                    .onChange(of: isEnabled) { _, _ in saveAccount() }
                    .onChange(of: accessMode) { _, _ in saveAccount() }
                    .onChange(of: accountType) { _, _ in saveAccount() }

                if accountType == .workspace {
                    Text("Tip: For Google Workspace, creating an Internal Desktop OAuth Client in your Workspace Google Cloud project avoids 7-day token expiry and Google verification.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Tip: For Personal Gmail, create an External (Testing) Desktop OAuth Client in Google Cloud Console and add your @gmail.com address under Test Users.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                HStack(spacing: 8) {
                    Image(systemName: isAuthorized ? "checkmark.seal.fill" : "key.fill")
                        .foregroundStyle(isAuthorized ? Color.emeraldAccent : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isAuthorized ? "Authorized via Google OAuth (macOS Keychain)" : "Google OAuth Sign-In Required")
                            .font(.callout.weight(.medium))
                        Text(isAuthorized
                             ? "OAuth refresh token & client secret are stored device-only in macOS Keychain."
                             : "Import your Desktop OAuth credentials.json or paste Client ID & Secret, then sign in.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isAuthorized {
                        Button("Sign Out", role: .destructive) {
                            Task {
                                await appState.clearGmailCredentials(for: account.id)
                                feedbackMessage = "Signed out and cleared OAuth tokens from Keychain."
                                feedbackIsError = false
                                testOutput = nil
                            }
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        importCredentialsJSON()
                    } label: {
                        Label("Import credentials.json...", systemImage: "doc.badge.plus")
                    }
                    .controlSize(.small)

                    let reusableAccounts = appState.settings.gmailAccounts.filter {
                        $0.id != account.id && !$0.oauthClientID.isEmpty
                    }
                    if !reusableAccounts.isEmpty {
                        Menu {
                            ForEach(reusableAccounts) { other in
                                Button("Copy Client ID & Secret from \(other.label)") {
                                    copyOAuthClient(from: other)
                                }
                            }
                        } label: {
                            Label("Reuse OAuth Client", systemImage: "doc.on.doc")
                        }
                        .controlSize(.small)
                    }

                    Spacer()

                    Button("Google Cloud Console") {
                        if let url = URL(string: "https://console.cloud.google.com/apis/credentials") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }

                TextField("Google OAuth Desktop Client ID", text: $oauthClientID)
                    .font(.body.monospaced())

                SecureField(
                    hasStoredSecret ? "Client Secret saved in Keychain (paste to replace)" : "Google OAuth Client Secret",
                    text: $clientSecretDraft
                )
                .font(.body.monospaced())

                HStack(spacing: 10) {
                    Button("Save Settings") {
                        saveAccount()
                    }
                    .controlSize(.regular)

                    Button {
                        signInWithGoogle()
                    } label: {
                        if isAuthorizing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(isAuthorized ? "Re-Authorize with Google" : "Sign in with Google", systemImage: "person.badge.key.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(oauthClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAuthorizing)

                    Button {
                        runConnectionTest()
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Test Connection", systemImage: "checkmark.shield")
                        }
                    }
                    .disabled(!isAuthorized || isTesting)
                }

                if !oauthClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        let current = buildUpdatedAccount()
                        let secret = clientSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            await appState.upsertGmailAccount(current, clientSecret: secret.isEmpty ? nil : secret)
                            clientSecretDraft = ""
                            onAddAnotherReusingOAuth(current)
                        }
                    } label: {
                        Label("Add Another Gmail Account (Reuse This OAuth Client)", systemImage: "plus.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                }

                if let fb = feedbackMessage {
                    Label(fb, systemImage: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(feedbackIsError ? .red : Color.emeraldAccent)
                }

                if let out = testOutput {
                    ScrollView {
                        Text(out)
                            .font(.caption.monospaced())
                            .foregroundStyle(testSucceeded == true ? Color.primary : Color.red)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 95)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            } header: {
                Text("Google OAuth 2.0 Credentials")
            }

            Section("Bots with Access to This Account") {
                ForEach(appState.settings.bots) { bot in
                    let hasAccess = botCanAccessAccount(bot)
                    HStack {
                        Image(systemName: bot.iconName)
                            .foregroundStyle(Color.emeraldAccent)
                            .frame(width: 18)
                        Text(bot.name)
                            .font(.callout)
                        Spacer()
                        if hasAccess {
                            Text(bot.gmailAccess.allowWriteTools ? "Read & Write" : "Read-Only")
                                .font(.caption)
                                .foregroundStyle(Color.emeraldAccent)
                        } else {
                            Text("No Access")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Configure per-bot Gmail account scoping & permissions in the Bots tab (or any Bot's slider icon).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section {
                DisclosureGroup("Quick Setup Checklist (Workspace & Personal)", isExpanded: $showSetupGuide) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Open Google Cloud Console → APIs & Services → Library → enable **Gmail API**.")
                        Text("2. Go to **Google Auth Platform → Audience**:")
                        Text("   • **Google Workspace:** choose **Internal** (never expires, no verification needed).")
                        Text("   • **Personal Gmail:** choose **External** (Testing) and add your `@gmail.com` under **Test users**.")
                        Text("3. Go to **Clients → Create Client → Desktop app** → download the JSON file.")
                        Text("4. Click **Import credentials.json...** above, then click **Sign in with Google**.")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func botCanAccessAccount(_ bot: BotConfig) -> Bool {
        guard bot.gmailAccess.enabled else { return false }
        if bot.gmailAccess.allowedAccountIDs.isEmpty { return true }
        return bot.gmailAccess.allowedAccountIDs.contains(account.id)
    }

    private func buildUpdatedAccount() -> GmailAccountConfig {
        GmailAccountConfig(
            id: account.id,
            label: label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? account.label : label.trimmingCharacters(in: .whitespacesAndNewlines),
            emailAddress: emailAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            accountType: accountType,
            hostedDomain: hostedDomain.trimmingCharacters(in: .whitespacesAndNewlines),
            oauthClientID: oauthClientID.trimmingCharacters(in: .whitespacesAndNewlines),
            accessMode: accessMode,
            isEnabled: isEnabled
        )
    }

    private func saveAccount() {
        let updated = buildUpdatedAccount()
        let secret = clientSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await appState.upsertGmailAccount(updated, clientSecret: secret.isEmpty ? nil : secret)
            clientSecretDraft = ""
            feedbackMessage = "Saved account settings."
            feedbackIsError = false
        }
    }

    private func importCredentialsJSON() {
        let panel = NSOpenPanel()
        panel.title = "Select Google Desktop OAuth credentials.json"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url)
            let parsed = try GoogleDesktopCredentialsFile.parse(data: data)
            oauthClientID = parsed.clientID
            clientSecretDraft = parsed.clientSecret
            let updated = buildUpdatedAccount()
            Task {
                await appState.upsertGmailAccount(updated, clientSecret: parsed.clientSecret)
                clientSecretDraft = ""
                feedbackMessage = "Imported Client ID & Secret from \(url.lastPathComponent). Click 'Sign in with Google' next."
                feedbackIsError = false
            }
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    private func copyOAuthClient(from other: GmailAccountConfig) {
        oauthClientID = other.oauthClientID
        let otherSecret = appState.readGmailCredentials(for: other.id)?.clientSecret ?? ""
        clientSecretDraft = otherSecret
        let updated = buildUpdatedAccount()
        Task {
            await appState.upsertGmailAccount(updated, clientSecret: otherSecret.isEmpty ? nil : otherSecret)
            clientSecretDraft = ""
            feedbackMessage = "Copied OAuth Client ID & Secret from '\(other.label)'."
            feedbackIsError = false
        }
    }

    private func signInWithGoogle() {
        let updated = buildUpdatedAccount()
        let secret = clientSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        feedbackMessage = "Opening Google sign-in in your browser..."
        feedbackIsError = false

        Task {
            await appState.upsertGmailAccount(updated, clientSecret: secret.isEmpty ? nil : secret)
            let result = await appState.authorizeGmailAccount(
                id: account.id,
                clientSecretOverride: secret.isEmpty ? nil : secret
            )
            clientSecretDraft = ""
            switch result {
            case .success(let profile):
                emailAddress = profile.emailAddress
                if let saved = appState.settings.gmailAccounts.first(where: { $0.id == account.id }) {
                    accountType = saved.accountType
                    hostedDomain = saved.hostedDomain
                }
                feedbackMessage = "Connected \(profile.emailAddress) (\(profile.messagesTotal) messages) and synced Google Mail MCP."
                feedbackIsError = false
            case .failure(let error):
                feedbackMessage = error.localizedDescription
                feedbackIsError = true
            }
        }
    }

    private func runConnectionTest() {
        isTesting = true
        testOutput = nil
        saveAccount()
        Task {
            let res = await appState.testGmailAccountConnection(id: account.id)
            isTesting = false
            switch res {
            case .success(let text):
                testSucceeded = true
                testOutput = text
            case .failure(let error):
                testSucceeded = false
                testOutput = error.localizedDescription
            }
        }
    }
}
