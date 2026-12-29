import Foundation
import Observation

public enum ToolApprovalDecision: Sendable {
    case allowOnce
    case alwaysAllow
    case deny
}

@MainActor
@Observable
public final class AppState {
    public let store: PersistenceStore
    public let schedulerStore: FileScheduledTaskStore
    public let memoryStore: AgentMemoryStore
    public let todoStore: AgentTodoStore
    public let router: LLMRouter
    public let mcpManager: MCPManager
    public let syncClient: CloudflareSyncClient
    internal let syncSecrets: any SyncSecretStore

    public var llmClient: LLMClient { router.openAIClient }
    public var anthropicClient: AnthropicClient { router.anthropicClient }

    public var settings: AppSettings
    public var conversations: [Conversation] = []
    public var selectedConversationID: UUID?
    public var searchQuery: String = ""

    // Streaming & Tool Approval state
    public private(set) var isGenerating: Bool = false
    public var pendingApprovalToolCallIDs: Set<String> = []
    public var draftAttachments: [ChatAttachment] = []
    public var composerText: String = ""
    public var transientBannerError: String?

    // Server telemetry
    public private(set) var telemetryState: ServerTelemetryState = .unknown
    public private(set) var isRefreshingModels: Bool = false

    // Bot UI & Keychain state
    public var botSettingsSheetTargetID: UUID?
    public private(set) var starlingTokenConfiguredByBotID: [UUID: Bool] = [:]
    public private(set) var endpointAPIKeyConfiguredByProfileID: [UUID: Bool] = [:]
    public private(set) var gmailAuthorizedByAccountID: [UUID: Bool] = [:]
    public var isAuthorizingGmailAccountID: UUID?
    public var failoverBannerMessage: String?

    // Scheduled Tasks state
    public var scheduledTasks: [ScheduledTask] = []
    public var scheduledTaskRuns: [ScheduledTaskRun] = []
    public var runningScheduledTaskIDs: Set<UUID> = []
    public var showSchedulesSheet: Bool = false

    // Cloudflare Sync state
    public private(set) var syncStatus: SyncRunStatus = .idle
    public private(set) var hasSyncToken: Bool = false
    public private(set) var hasSyncPassphrase: Bool = false

    // Streamable HTTP / SSE MCP Gateway state
    public private(set) var hasMCPGatewayToken: Bool = false
    public private(set) var isMCPGatewayRunning: Bool = false
    public private(set) var mcpGatewayStatusMessage: String? = nil
    #if os(macOS)
    internal var mcpGatewayServer: MCPStreamableHTTPGateway?
    #endif

    // Agent Brain & Relay state
    public var memoryDocuments: [MemoryDocument] = []
    public var agentTodos: [AgentTodoItem] = []
    public var recentRelayJobs: [RelayJob] = []
    public private(set) var activeRelayJobStatusText: String? = nil
    public private(set) var lastCompactionSummary: String? = nil

    private var generationTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    internal var schedulerTickerTask: Task<Void, Never>?
    internal var autoSyncTask: Task<Void, Never>?
    internal var debouncedSyncTask: Task<Void, Never>?
    internal var relayHostTask: Task<Void, Never>?
    internal var activeRelayClientTask: Task<Void, Never>?
    internal var activeHostRelayJobIDs: Set<UUID> = []
    internal var isApplyingRemoteSync: Bool = false
    internal var lastSavedSettingsSnapshot: SyncedSettingsSnapshot?
    private var approvalContinuations: [String: CheckedContinuation<ToolApprovalDecision, Never>] = [:]

    public init(
        store: PersistenceStore = PersistenceStore(),
        router: LLMRouter = LLMRouter(),
        syncClient: CloudflareSyncClient = CloudflareSyncClient(),
        syncSecrets: any SyncSecretStore = KeychainSyncSecretStore()
    ) {
        self.store = store
        self.schedulerStore = FileScheduledTaskStore(directory: store.baseDirectory)
        self.memoryStore = AgentMemoryStore(directory: store.baseDirectory)
        self.todoStore = AgentTodoStore(directory: store.baseDirectory)
        self.router = router
        self.mcpManager = MCPManager(store: store)
        self.syncClient = syncClient
        self.syncSecrets = syncSecrets
        self.settings = store.loadSettings()
        self.conversations = store.loadConversations()
        self.memoryDocuments = memoryStore.loadAllDocuments()
        self.agentTodos = todoStore.loadTodos()
        store.seedSettingsUpdatedAtFromDiskIfNeeded()
        migratePlaintextEndpointKeysToKeychain()
        self.lastSavedSettingsSnapshot = SyncedSettingsSnapshot(from: self.settings)
        refreshKeychainTokenFlags()
        initializeSchedulerState()

        if let first = conversationsForBot(settings.activeBot).first {
            self.selectedConversationID = first.id
        } else {
            let initial = createConversationModel(for: settings.activeBot)
            self.conversations.insert(initial, at: 0)
            self.selectedConversationID = initial.id
            try? store.saveConversation(initial)
        }
    }

    // MARK: - Lifecycle

    public func startBackgroundServices() {
        startTelemetryPolling()
        startSchedulerLoop()
        startAutoSyncLoop()
        startRelayHostLoopIfNeeded()
        Task {
            await refreshModelsForActiveProfile(silent: true)
            await syncManagedBotMCPServers()
            await mcpManager.connectAllEnabled()
        }
    }

    public func shutdown() async {
        stopGeneration()
        telemetryTask?.cancel()
        schedulerTickerTask?.cancel()
        autoSyncTask?.cancel()
        debouncedSyncTask?.cancel()
        relayHostTask?.cancel()
        activeRelayClientTask?.cancel()
        #if os(macOS)
        mcpGatewayServer?.stop()
        mcpGatewayServer = nil
        isMCPGatewayRunning = false
        #endif
        await mcpManager.disconnectAll()
    }

    // MARK: - Computed Helpers

    public var selectedConversationIndex: Int? {
        guard let id = selectedConversationID else { return nil }
        return conversations.firstIndex(where: { $0.id == id })
    }

    public var selectedConversation: Conversation? {
        guard let idx = selectedConversationIndex else { return nil }
        return conversations[idx]
    }

    public var activeBot: BotConfig {
        settings.activeBot
    }

    public func conversationsForBot(_ bot: BotConfig) -> [Conversation] {
        conversations.filter { conv in
            if bot.kind == .general {
                return conv.botID == nil || conv.botID == bot.id
            }
            return conv.botID == bot.id
        }
    }

    public var filteredConversations: [Conversation] {
        let scoped = conversationsForBot(activeBot)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return scoped }
        return scoped.filter { conv in
            if conv.title.lowercased().contains(q) { return true }
            return conv.messages.contains { $0.content.lowercased().contains(q) }
        }
    }

    public func selectBot(id: UUID) {
        guard settings.bots.contains(where: { $0.id == id }) else { return }
        if isGenerating {
            stopGeneration()
        }
        settings.selectedBotID = id
        saveSettings()

        let bot = settings.activeBot
        if let existing = conversationsForBot(bot).first {
            selectedConversationID = existing.id
        } else {
            _ = createNewConversation()
        }
        Task {
            await pollTelemetryOnce()
        }
    }

    public func hasStarlingToken(for botID: UUID) -> Bool {
        starlingTokenConfiguredByBotID[botID] ?? KeychainStore.hasSecret(account: KeychainStore.starlingTokenKey(for: botID))
    }

    public func starlingTokenMaskedPreview(for botID: UUID) -> String? {
        KeychainStore.maskedPreview(account: KeychainStore.starlingTokenKey(for: botID))
    }

    public func refreshKeychainTokenFlags() {
        var botFlags: [UUID: Bool] = [:]
        for bot in settings.bots where bot.kind == .banking {
            botFlags[bot.id] = KeychainStore.hasSecret(account: KeychainStore.starlingTokenKey(for: bot.id))
        }
        starlingTokenConfiguredByBotID = botFlags

        var endpointFlags: [UUID: Bool] = [:]
        for profile in settings.endpointProfiles {
            endpointFlags[profile.id] = KeychainStore.hasSecret(
                account: KeychainStore.endpointAPIKeyAccount(for: profile.id)
            ) || !profile.apiKey.isEmpty
        }
        endpointAPIKeyConfiguredByProfileID = endpointFlags

        var gmailFlags: [UUID: Bool] = [:]
        for account in settings.gmailAccounts {
            gmailFlags[account.id] = readGmailCredentials(for: account.id)?.isAuthorized ?? false
        }
        gmailAuthorizedByAccountID = gmailFlags

        hasSyncToken = syncSecrets.readBearerToken() != nil
        hasSyncPassphrase = syncSecrets.readEncryptionPassphrase() != nil
        hasMCPGatewayToken = KeychainStore.hasSecret(account: KeychainStore.mcpGatewayTokenAccount)
    }

    // MARK: - Multi-Account Gmail Management (Keychain-Backed)

    public func hasGmailAuthorization(for accountID: UUID) -> Bool {
        gmailAuthorizedByAccountID[accountID] ?? (readGmailCredentials(for: accountID)?.isAuthorized ?? false)
    }

    public var hasAnyAuthorizedGmailAccount: Bool {
        settings.gmailAccounts.contains { $0.isEnabled && hasGmailAuthorization(for: $0.id) }
    }

    public func authorizedGmailAccounts(for bot: BotConfig) -> [GmailAccountConfig] {
        guard bot.gmailAccess.enabled else { return [] }
        let enabledAuthorized = settings.gmailAccounts.filter { $0.isEnabled && hasGmailAuthorization(for: $0.id) }
        if bot.gmailAccess.allowedAccountIDs.isEmpty {
            return enabledAuthorized
        }
        let allowedSet = Set(bot.gmailAccess.allowedAccountIDs)
        return enabledAuthorized.filter { allowedSet.contains($0.id) }
    }

    public func readGmailCredentials(for accountID: UUID) -> GmailOAuthCredentials? {
        guard let raw = KeychainStore.readSecret(account: KeychainStore.gmailCredentialsAccount(for: accountID)),
              let data = raw.data(using: .utf8) else {
            return nil
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(GmailOAuthCredentials.self, from: data)
    }

    public func saveGmailCredentials(_ credentials: GmailOAuthCredentials, for accountID: UUID) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(credentials)
        guard let str = String(data: data, encoding: .utf8) else { return }
        try KeychainStore.saveSecret(str, account: KeychainStore.gmailCredentialsAccount(for: accountID))
        refreshKeychainTokenFlags()
    }

    public func clearGmailCredentials(for accountID: UUID) async {
        KeychainStore.deleteSecret(account: KeychainStore.gmailCredentialsAccount(for: accountID))
        refreshKeychainTokenFlags()
        await syncManagedGmailMCPServer()
    }

    public func upsertGmailAccount(_ account: GmailAccountConfig, clientSecret: String? = nil) async {
        if let idx = settings.gmailAccounts.firstIndex(where: { $0.id == account.id }) {
            settings.gmailAccounts[idx] = account
        } else {
            settings.gmailAccounts.append(account)
        }
        saveSettings()

        if let secret = clientSecret {
            let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            var existing = readGmailCredentials(for: account.id) ?? GmailOAuthCredentials(clientID: account.oauthClientID)
            existing.clientID = account.oauthClientID
            if !trimmedSecret.isEmpty {
                existing.clientSecret = trimmedSecret
            }
            if !existing.clientSecret.isEmpty || existing.isAuthorized {
                try? saveGmailCredentials(existing, for: account.id)
            }
        }
        refreshKeychainTokenFlags()
        await syncManagedGmailMCPServer()
    }

    public func deleteGmailAccount(id: UUID) async {
        settings.gmailAccounts.removeAll { $0.id == id }
        for idx in settings.bots.indices {
            settings.bots[idx].gmailAccess.allowedAccountIDs.removeAll { $0 == id }
        }
        saveSettings()
        KeychainStore.deleteSecret(account: KeychainStore.gmailCredentialsAccount(for: id))
        refreshKeychainTokenFlags()
        await syncManagedGmailMCPServer()
    }

    #if os(macOS)
    public func authorizeGmailAccount(
        id: UUID,
        clientSecretOverride: String? = nil
    ) async -> Result<GmailProfile, Error> {
        guard let idx = settings.gmailAccounts.firstIndex(where: { $0.id == id }) else {
            return .failure(GmailError.accountNotFound(id.uuidString))
        }
        let account = settings.gmailAccounts[idx]
        let existingCreds = readGmailCredentials(for: id)
        let resolvedSecret = {
            let candidate = (clientSecretOverride ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return candidate.isEmpty ? (existingCreds?.clientSecret ?? "") : candidate
        }()

        isAuthorizingGmailAccountID = id
        defer { isAuthorizingGmailAccountID = nil }

        do {
            let oauth = GmailOAuthClient()
            let creds = try await oauth.authorizeInteractiveDesktop(
                clientID: account.oauthClientID,
                clientSecret: resolvedSecret,
                accessMode: account.accessMode,
                hostedDomain: account.accountType == .workspace ? account.hostedDomain : nil,
                loginHint: account.emailAddress.isEmpty ? nil : account.emailAddress
            )
            let client = GmailAccountClient(config: account, credentials: creds, oauthClient: oauth)
            let profile = try await client.fetchProfile()

            // Auto-populate verified email address & infer Workspace domain if applicable
            if let curIdx = settings.gmailAccounts.firstIndex(where: { $0.id == id }) {
                settings.gmailAccounts[curIdx].emailAddress = profile.emailAddress
                if let domain = profile.emailAddress.split(separator: "@").last.map(String.init) {
                    let lower = domain.lowercased()
                    if lower != "gmail.com" && lower != "googlemail.com" {
                        settings.gmailAccounts[curIdx].accountType = .workspace
                        if settings.gmailAccounts[curIdx].hostedDomain.isEmpty {
                            settings.gmailAccounts[curIdx].hostedDomain = lower
                        }
                    }
                }
                if settings.gmailAccounts[curIdx].label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    settings.gmailAccounts[curIdx].label = profile.emailAddress
                }
                saveSettings()
            }

            try saveGmailCredentials(creds, for: id)
            await syncManagedGmailMCPServer()
            return .success(profile)
        } catch {
            return .failure(error)
        }
    }
    #endif

    public func testGmailAccountConnection(id: UUID) async -> Result<String, Error> {
        await syncManagedGmailMCPServer()
        guard let account = settings.gmailAccounts.first(where: { $0.id == id }) else {
            return .failure(GmailError.accountNotFound(id.uuidString))
        }
        guard mcpManager.serverState(named: BotConfig.gmailMCPServerName)?.connectionState.isConnected == true else {
            let label = mcpManager.serverState(named: BotConfig.gmailMCPServerName)?.connectionState.label ?? "Not connected"
            return .failure(NSError(
                domain: "Emerald.Gmail",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Google Mail MCP server is not connected (\(label)). Sign in with Google first."]
            ))
        }
        do {
            let argsData = try JSONSerialization.data(withJSONObject: ["account": account.id.uuidString])
            let argsJSON = String(data: argsData, encoding: .utf8) ?? "{}"
            let res = try await mcpManager.callTool(
                serverName: BotConfig.gmailMCPServerName,
                toolName: "check_gmail_connection",
                argumentsJSON: argsJSON
            )
            if res.isError {
                return .failure(NSError(
                    domain: "Emerald.Gmail",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: res.text]
                ))
            }
            return .success(res.text)
        } catch {
            return .failure(error)
        }
    }

    public func saveStarlingToken(_ token: String, for botID: UUID) async throws {
        let account = KeychainStore.starlingTokenKey(for: botID)
        try KeychainStore.saveSecret(token, account: account)
        refreshKeychainTokenFlags()
        await syncManagedBotMCPServers()
    }

    public func clearStarlingToken(for botID: UUID) async {
        KeychainStore.deleteSecret(account: KeychainStore.starlingTokenKey(for: botID))
        refreshKeychainTokenFlags()
        await syncManagedBotMCPServers()
    }

    public func syncManagedBotMCPServers() async {
        #if os(macOS)
        for bot in settings.bots where bot.kind == .banking {
            let serverName = bot.managedMCPServerName ?? BotConfig.starlingMCPServerName
            guard let binaryPath = MCPManager.locateBundledBinary(named: "StarlingMCPServer") else {
                await mcpManager.removeManagedServer(named: serverName)
                continue
            }
            let starling = bot.starlingSettings ?? StarlingBotSettings()
            let token = KeychainStore.readSecret(account: KeychainStore.starlingTokenKey(for: bot.id)) ?? ""

            var env: [String: String] = [
                "STARLING_API_BASE_URL": starling.apiBaseURL,
                "STARLING_WATCHED_SPACE": starling.watchedSpaceName,
                "STARLING_PAYDAY_DAY": String(starling.paydayDay),
                "STARLING_RULES_PATH": store.baseDirectory.appendingPathComponent("starling_rules.json").path
            ]
            if !starling.paydayOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                env["STARLING_PAYDAY_OVERRIDE"] = starling.paydayOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !token.isEmpty {
                env["STARLING_ACCESS_TOKEN"] = token
            }

            let config = MCPServerConfig(
                name: serverName,
                enabled: !token.isEmpty,
                transport: .stdio,
                command: binaryPath,
                args: [],
                env: env,
                approvalOverride: starling.autoApproveReadOnlyTools ? .autoApprove : .inheritGlobal
            )
            await mcpManager.upsertManagedServer(config)
        }

        await syncManagedGmailMCPServer()
        await syncMacMCPGateway()
        #elseif os(iOS)
        if settings.mcpGateway.autoConnectRemoteGatewayOnIOS,
           !settings.mcpGateway.remoteGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = await connectRemoteMCPGateway()
        }
        #endif
    }

    public func syncManagedGmailMCPServer() async {
        #if os(macOS)
        let serverName = BotConfig.gmailMCPServerName
        guard let binaryPath = MCPManager.locateBundledBinary(named: "GmailMCPServer") else {
            await mcpManager.removeManagedServer(named: serverName)
            return
        }

        var payloads: [GmailRuntimeAccountPayload] = []
        for account in settings.gmailAccounts where account.isEnabled {
            if let creds = readGmailCredentials(for: account.id), creds.isAuthorized {
                payloads.append(GmailRuntimeAccountPayload(config: account, credentials: creds))
            }
        }

        guard !payloads.isEmpty else {
            await mcpManager.removeManagedServer(named: serverName)
            return
        }

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let jsonData = (try? enc.encode(payloads)) ?? Data("[]".utf8)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "[]"

        let config = MCPServerConfig(
            name: serverName,
            enabled: true,
            transport: .stdio,
            command: binaryPath,
            args: [],
            env: ["GMAIL_ACCOUNTS_JSON": jsonString],
            approvalOverride: .inheritGlobal
        )
        await mcpManager.upsertManagedServer(config)
        #endif
    }

    public func testStarlingConnection(for botID: UUID) async -> Result<String, Error> {
        await syncManagedBotMCPServers()
        let bot = settings.bots.first(where: { $0.id == botID })
        let serverName = bot?.managedMCPServerName ?? BotConfig.starlingMCPServerName
        guard mcpManager.serverState(named: serverName)?.connectionState.isConnected == true else {
            let label = mcpManager.serverState(named: serverName)?.connectionState.label ?? "Not connected"
            return .failure(NSError(
                domain: "Emerald.Banking",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Starling MCP server is not connected (\(label)). Make sure your Starling PAT is saved."]
            ))
        }
        do {
            let res = try await mcpManager.callTool(
                serverName: serverName,
                toolName: "check_starling_connection",
                argumentsJSON: "{}"
            )
            if res.isError {
                return .failure(NSError(
                    domain: "Emerald.Banking",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: res.text]
                ))
            }
            return .success(res.text)
        } catch {
            return .failure(error)
        }
    }

    public func updateBot(_ updated: BotConfig) async {
        if let idx = settings.bots.firstIndex(where: { $0.id == updated.id }) {
            settings.bots[idx] = updated
        } else {
            settings.bots.append(updated)
        }
        saveSettings()
        if updated.kind == .banking {
            await syncManagedBotMCPServers()
        }
    }

    public func deleteCustomBot(id: UUID) {
        guard let bot = settings.bots.first(where: { $0.id == id }), bot.kind == .custom else { return }
        settings.bots.removeAll { $0.id == id }
        if settings.selectedBotID == id {
            settings.selectedBotID = BotConfig.generalBotID
        }
        saveSettings()
    }

    public func bot(for conversation: Conversation?) -> BotConfig {
        if let bid = conversation?.botID,
           let match = settings.bots.first(where: { $0.id == bid }) {
            return match
        }
        return settings.activeBot
    }

    public func effectiveProfile(for conversation: Conversation?) -> EndpointProfile {
        if let pid = conversation?.endpointProfileID,
           let match = settings.endpointProfiles.first(where: { $0.id == pid }) {
            return match
        }
        let targetBot = bot(for: conversation)
        if let pinnedID = targetBot.preferredProfileID,
           let match = settings.endpointProfiles.first(where: { $0.id == pinnedID }) {
            return match
        }
        return settings.activeProfile
    }

    public func fallbackProfile(for conversation: Conversation?) -> EndpointProfile? {
        let targetBot = bot(for: conversation)
        guard let fbID = targetBot.fallbackProfileID else { return nil }
        let primary = effectiveProfile(for: conversation)
        guard fbID != primary.id else { return nil }
        return settings.endpointProfiles.first(where: { $0.id == fbID })
    }

    public func effectiveModel(for conversation: Conversation?, profile: EndpointProfile? = nil) -> String {
        let resolvedProfile = profile ?? effectiveProfile(for: conversation)
        if profile == nil, let override = conversation?.modelOverride, !override.isEmpty {
            return override
        }
        let targetBot = bot(for: conversation)
        if profile == nil || resolvedProfile.id == targetBot.preferredProfileID,
           let botModel = targetBot.preferredModelOverride, !botModel.isEmpty {
            return botModel
        }
        if !resolvedProfile.selectedModel.isEmpty {
            return resolvedProfile.selectedModel
        }
        return resolvedProfile.availableModels.first ?? "default"
    }

    public func resolvedAPIKey(for profile: EndpointProfile) -> String {
        if let secret = KeychainStore.readSecret(account: KeychainStore.endpointAPIKeyAccount(for: profile.id)),
           !secret.isEmpty {
            return secret
        }
        return profile.apiKey
    }

    public func hasEndpointAPIKey(for profileID: UUID) -> Bool {
        endpointAPIKeyConfiguredByProfileID[profileID]
            ?? KeychainStore.hasSecret(account: KeychainStore.endpointAPIKeyAccount(for: profileID))
    }

    public func endpointAPIKeyMaskedPreview(for profileID: UUID) -> String? {
        KeychainStore.maskedPreview(account: KeychainStore.endpointAPIKeyAccount(for: profileID))
    }

    public func saveEndpointAPIKey(_ key: String, for profileID: UUID) throws {
        try KeychainStore.saveSecret(key, account: KeychainStore.endpointAPIKeyAccount(for: profileID))
        if let idx = settings.endpointProfiles.firstIndex(where: { $0.id == profileID }) {
            settings.endpointProfiles[idx].apiKey = ""
            saveSettings()
        }
        refreshKeychainTokenFlags()
    }

    public func clearEndpointAPIKey(for profileID: UUID) {
        KeychainStore.deleteSecret(account: KeychainStore.endpointAPIKeyAccount(for: profileID))
        if let idx = settings.endpointProfiles.firstIndex(where: { $0.id == profileID }) {
            settings.endpointProfiles[idx].apiKey = ""
            saveSettings()
        }
        refreshKeychainTokenFlags()
    }

    private func migratePlaintextEndpointKeysToKeychain() {
        var didChange = false
        for idx in settings.endpointProfiles.indices {
            let raw = settings.endpointProfiles[idx].apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                let account = KeychainStore.endpointAPIKeyAccount(for: settings.endpointProfiles[idx].id)
                if (try? KeychainStore.saveSecret(raw, account: account)) != nil {
                    settings.endpointProfiles[idx].apiKey = ""
                    didChange = true
                }
            }
        }
        if didChange {
            saveSettings()
        }
    }

    public func effectiveGeneration(for conversation: Conversation?) -> GenerationParameters {
        conversation?.generationOverride ?? settings.defaultGeneration
    }

    // MARK: - Settings Persistence & Profiles

    public func saveSettings() {
        try? store.saveSettings(settings)
        guard !isApplyingRemoteSync else { return }
        let currentSnapshot = SyncedSettingsSnapshot(from: settings)
        if currentSnapshot != lastSavedSettingsSnapshot {
            lastSavedSettingsSnapshot = currentSnapshot
            store.touchSettingsUpdatedAt()
            scheduleDebouncedSync()
        }
    }

    public func selectActiveProfile(id: UUID) {
        if let botIdx = settings.bots.firstIndex(where: { $0.id == settings.selectedBotID }),
           settings.bots[botIdx].preferredProfileID != nil {
            // If current Bot has a pinned profile, switch that Bot's pinned profile from the toolbar
            settings.bots[botIdx].preferredProfileID = id
            settings.bots[botIdx].preferredModelOverride = nil
        } else {
            settings.activeProfileID = id
        }
        saveSettings()
        Task {
            await pollTelemetryOnce()
            _ = await refreshModels(for: id, silent: true)
        }
    }

    public func selectModelForActiveProfile(_ model: String) {
        let targetProfile = effectiveProfile(for: selectedConversation)
        if let idx = settings.endpointProfiles.firstIndex(where: { $0.id == targetProfile.id }) {
            settings.endpointProfiles[idx].selectedModel = model
            if !settings.endpointProfiles[idx].availableModels.contains(model), !model.isEmpty {
                settings.endpointProfiles[idx].availableModels.append(model)
            }
        }
        if let botIdx = settings.bots.firstIndex(where: { $0.id == settings.selectedBotID }),
           settings.bots[botIdx].preferredProfileID == targetProfile.id {
            settings.bots[botIdx].preferredModelOverride = model
        }
        saveSettings()
        if let cIdx = selectedConversationIndex {
            conversations[cIdx].modelOverride = nil
            persistConversation(at: cIdx)
        }
    }

    public func refreshModels(for profileID: UUID, silent: Bool = false) async -> Result<[String], Error> {
        guard let idx = settings.endpointProfiles.firstIndex(where: { $0.id == profileID }) else {
            return .failure(LLMClientError.invalidURL("Profile not found"))
        }

        let profile = settings.endpointProfiles[idx]
        if profile.isOnDevice {
            let state = OnDeviceFoundationModelClient.checkAvailability()
            if case .offline(let reason) = state {
                let err = OnDeviceModelError.unavailable(reason)
                if !silent { transientBannerError = reason }
                return .failure(err)
            }
            let models = [OnDeviceFoundationModelClient.modelDisplayName]
            settings.endpointProfiles[idx].availableModels = models
            settings.endpointProfiles[idx].selectedModel = models[0]
            saveSettings()
            return .success(models)
        }

        isRefreshingModels = true
        defer { isRefreshingModels = false }

        do {
            let key = resolvedAPIKey(for: profile)
            let models = try await router.fetchModels(profile: profile, apiKey: key)
            if let currentIdx = settings.endpointProfiles.firstIndex(where: { $0.id == profileID }) {
                settings.endpointProfiles[currentIdx].availableModels = models
                if settings.endpointProfiles[currentIdx].selectedModel.isEmpty, let first = models.first {
                    settings.endpointProfiles[currentIdx].selectedModel = first
                }
                saveSettings()
            }
            return .success(models)
        } catch {
            if !silent {
                transientBannerError = "Failed to fetch models: \(error.localizedDescription)"
            }
            return .failure(error)
        }
    }

    public func refreshModelsForActiveProfile(silent: Bool = false) async {
        let profile = effectiveProfile(for: selectedConversation)
        _ = await refreshModels(for: profile.id, silent: silent)
    }

    // MARK: - Telemetry Polling

    public func startTelemetryPolling() {
        telemetryTask?.cancel()
        telemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollTelemetryOnce()
                let interval = max(1.5, self.settings.statusPollIntervalSeconds)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    public func pollTelemetryOnce() async {
        let profile = effectiveProfile(for: selectedConversation)
        let key = resolvedAPIKey(for: profile)
        let state = await router.fetchTelemetry(profile: profile, apiKey: key)
        self.telemetryState = state

        // Auto-populate model name from minillm /v1/status if profile has none selected yet
        if case .minillmOnline(let status) = state,
           let modelName = status.model ?? status.engine?.model,
           !modelName.isEmpty,
           let idx = settings.endpointProfiles.firstIndex(where: { $0.id == profile.id }) {
            if settings.endpointProfiles[idx].selectedModel.isEmpty {
                settings.endpointProfiles[idx].selectedModel = modelName
                if !settings.endpointProfiles[idx].availableModels.contains(modelName) {
                    settings.endpointProfiles[idx].availableModels.insert(modelName, at: 0)
                }
                saveSettings()
            }
        }
    }

    // MARK: - Conversations CRUD

    private func createConversationModel(for bot: BotConfig? = nil) -> Conversation {
        let targetBot = bot ?? activeBot
        return Conversation(
            botID: targetBot.id,
            title: "New Chat",
            systemPrompt: targetBot.kind == .general ? settings.defaultSystemPrompt : targetBot.systemPrompt,
            systemPromptPresetID: targetBot.kind == .general ? settings.defaultSystemPromptPresetID : nil
        )
    }

    @discardableResult
    public func createNewConversation() -> Conversation {
        if isGenerating {
            stopGeneration()
        }
        let conv = createConversationModel(for: activeBot)
        conversations.insert(conv, at: 0)
        selectedConversationID = conv.id
        draftAttachments.removeAll()
        try? store.saveConversation(conv)
        if !isApplyingRemoteSync {
            store.removeTombstone(id: conv.id.uuidString, kind: .conversation)
            scheduleDebouncedSync()
        }
        return conv
    }

    public func deleteConversation(id: UUID) {
        if selectedConversationID == id && isGenerating {
            stopGeneration()
        }
        conversations.removeAll { $0.id == id }
        store.deleteConversation(id: id)
        if !isApplyingRemoteSync {
            store.recordTombstone(id: id.uuidString, kind: .conversation)
            scheduleDebouncedSync()
        }
        if selectedConversationID == id {
            if let first = conversationsForBot(activeBot).first {
                selectedConversationID = first.id
            } else {
                _ = createNewConversation()
            }
        }
    }

    public func renameConversation(id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[idx].title = trimmed
        conversations[idx].updatedAt = Date()
        persistConversation(at: idx)
    }

    public func updateSelectedConversation(_ mutate: (inout Conversation) -> Void) {
        guard let idx = selectedConversationIndex else { return }
        mutate(&conversations[idx])
        conversations[idx].updatedAt = Date()
        persistConversation(at: idx)
    }

    public func exportConversationJSON(_ conversation: Conversation) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(conversation),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private func persistConversation(at index: Int) {
        guard conversations.indices.contains(index) else { return }
        let conv = conversations[index]
        try? store.saveConversation(conv)
        if !isApplyingRemoteSync {
            store.removeTombstone(id: conv.id.uuidString, kind: .conversation)
            scheduleDebouncedSync()
        }
    }

    // MARK: - Attachments & MCP Resources / Prompts

    public func attachLocalFile(url: URL) {
        let maxBytes = 512 * 1024 // 512 KB text limit
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            if data.count > maxBytes {
                transientBannerError = "File '\(url.lastPathComponent)' is larger than 512 KB."
                return
            }
            guard let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1) else {
                transientBannerError = "Could not read '\(url.lastPathComponent)' as text."
                return
            }
            let att = ChatAttachment(
                kind: .localFile,
                name: url.lastPathComponent,
                source: url.path,
                content: text
            )
            draftAttachments.append(att)
        } catch {
            transientBannerError = "Failed to read file: \(error.localizedDescription)"
        }
    }

    public func attachMCPResource(_ resource: MCPResource) async {
        do {
            let (text, mime) = try await mcpManager.readResource(
                serverName: resource.serverName,
                uri: resource.uri
            )
            let att = ChatAttachment(
                kind: .mcpResource,
                name: resource.name,
                source: resource.uri,
                serverName: resource.serverName,
                mimeType: mime ?? resource.mimeType,
                content: text
            )
            draftAttachments.append(att)
        } catch {
            transientBannerError = "Failed to read MCP resource: \(error.localizedDescription)"
        }
    }

    public func removeDraftAttachment(id: UUID) {
        draftAttachments.removeAll { $0.id == id }
    }

    public func applyMCPPrompt(_ prompt: MCPPrompt, arguments: [String: String], sendImmediately: Bool = false) async {
        do {
            let messages = try await mcpManager.getPrompt(
                serverName: prompt.serverName,
                name: prompt.name,
                arguments: arguments
            )
            let combined = messages.map(\.text).joined(separator: "\n\n")
            guard !combined.isEmpty else { return }
            if sendImmediately {
                composerText = combined
                sendCurrentComposer()
            } else {
                if composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    composerText = combined
                } else {
                    composerText += "\n\n" + combined
                }
            }
        } catch {
            transientBannerError = "Failed to fetch MCP prompt: \(error.localizedDescription)"
        }
    }

    // MARK: - Chat Sending, Editing, Regenerating & Tool Loop

    public func sendCurrentComposer() {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !draftAttachments.isEmpty else { return }
        guard !isGenerating else { return }

        let attachmentsToSend = draftAttachments
        composerText = ""
        draftAttachments = []

        if selectedConversationIndex == nil {
            _ = createNewConversation()
        }
        guard let convID = selectedConversationID,
              let convIdx = conversations.firstIndex(where: { $0.id == convID }) else { return }

        let userMsg = ChatMessage(role: .user, content: text, attachments: attachmentsToSend)
        conversations[convIdx].messages.append(userMsg)
        conversations[convIdx].updatedAt = Date()

        if conversations[convIdx].title == "New Chat" {
            let titleSource = text.isEmpty ? (attachmentsToSend.first?.name ?? "New Chat") : text
            let singleLine = titleSource.replacingOccurrences(of: "\n", with: " ")
            conversations[convIdx].title = String(singleLine.prefix(48))
        }

        persistConversation(at: convIdx)
        sortConversationsToTop(id: convID)

        if settings.syncConfig.hostRelayMode == .remoteClient {
            let relayPrompt = userMsg.effectiveUserContentForModel
            activeRelayClientTask?.cancel()
            activeRelayClientTask = Task { [weak self] in
                await self?.sendPromptViaMacMiniRelay(conversationID: convID, prompt: relayPrompt)
            }
        } else {
            startAssistantLoop(conversationID: convID)
        }
    }

    public func editAndRerunUserMessage(messageID: UUID, newContent: String) {
        guard !isGenerating,
              let convID = selectedConversationID,
              let convIdx = conversations.firstIndex(where: { $0.id == convID }),
              let msgIdx = conversations[convIdx].messages.firstIndex(where: { $0.id == messageID }),
              conversations[convIdx].messages[msgIdx].role == .user else { return }

        let trimmed = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !conversations[convIdx].messages[msgIdx].attachments.isEmpty else { return }

        conversations[convIdx].messages[msgIdx].content = trimmed
        // Truncate everything after this edited user message
        if msgIdx + 1 < conversations[convIdx].messages.count {
            conversations[convIdx].messages.removeSubrange((msgIdx + 1)...)
        }
        conversations[convIdx].updatedAt = Date()
        persistConversation(at: convIdx)
        startAssistantLoop(conversationID: convID)
    }

    public func regenerateFromAssistantMessage(messageID: UUID) {
        guard !isGenerating,
              let convID = selectedConversationID,
              let convIdx = conversations.firstIndex(where: { $0.id == convID }),
              let msgIdx = conversations[convIdx].messages.firstIndex(where: { $0.id == messageID }) else { return }

        // Walk back to just after the most recent user message before or at msgIdx
        var cutIndex = msgIdx
        while cutIndex > 0 && conversations[convIdx].messages[cutIndex - 1].role != .user {
            cutIndex -= 1
        }
        conversations[convIdx].messages.removeSubrange(cutIndex...)
        conversations[convIdx].updatedAt = Date()
        persistConversation(at: convIdx)
        startAssistantLoop(conversationID: convID)
    }

    public func stopGeneration() {
        generationTask?.cancel()
        generationTask = nil
        activeRelayClientTask?.cancel()
        activeRelayClientTask = nil
        activeRelayJobStatusText = nil
        for (id, cont) in approvalContinuations {
            pendingApprovalToolCallIDs.remove(id)
            cont.resume(returning: .deny)
        }
        approvalContinuations.removeAll()
        isGenerating = false
    }

    public func resolveToolApproval(toolCallID: String, decision: ToolApprovalDecision) {
        pendingApprovalToolCallIDs.remove(toolCallID)
        if let cont = approvalContinuations.removeValue(forKey: toolCallID) {
            cont.resume(returning: decision)
        }
    }

    private func sortConversationsToTop(id: UUID) {
        guard let idx = conversations.firstIndex(where: { $0.id == id }), idx > 0 else { return }
        let conv = conversations.remove(at: idx)
        conversations.insert(conv, at: 0)
    }

    private func startAssistantLoop(conversationID: UUID) {
        transientBannerError = nil
        failoverBannerMessage = nil
        isGenerating = true

        generationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isGenerating = false
                self.generationTask = nil
            }

            guard let initialConv = self.conversation(by: conversationID) else { return }
            let generationParams = self.effectiveGeneration(for: initialConv)
            let primaryProfile = self.effectiveProfile(for: initialConv)
            let fallback = self.fallbackProfile(for: initialConv)
            let targetBot = self.bot(for: initialConv)
            let slaTimeout: Double? = fallback != nil ? max(3.0, targetBot.failoverTimeoutSeconds ?? 12.0) : nil

            let primaryOutcome = await self.runProviderSession(
                conversationID: conversationID,
                profile: primaryProfile,
                model: self.effectiveModel(for: initialConv, profile: primaryProfile),
                generation: generationParams,
                requestTimeoutSeconds: slaTimeout,
                isFailoverAttempt: false,
                suppressErrorIfFailoverEligible: fallback != nil
            )

            if case .failoverEligible(let reason, let failedMsgID) = primaryOutcome,
               let fallbackProfile = fallback,
               !Task.isCancelled {
                // Remove empty failed assistant shell before re-running seamlessly on the failover provider
                self.removeMessage(id: failedMsgID, in: conversationID)
                let notice = "Primary '\(primaryProfile.name)' unavailable (\(reason)) — failed over to '\(fallbackProfile.name)'."
                self.failoverBannerMessage = notice
                self.transientBannerError = notice

                let fbModel = self.effectiveModel(for: self.conversation(by: conversationID), profile: fallbackProfile)
                _ = await self.runProviderSession(
                    conversationID: conversationID,
                    profile: fallbackProfile,
                    model: fbModel,
                    generation: generationParams,
                    requestTimeoutSeconds: nil,
                    isFailoverAttempt: true,
                    suppressErrorIfFailoverEligible: false
                )
            }
        }
    }

    private enum ProviderRunOutcome {
        case succeeded
        case failed
        case failoverEligible(reason: String, messageID: UUID)
    }

    private func runProviderSession(
        conversationID: UUID,
        profile: EndpointProfile,
        model: String,
        generation: GenerationParameters,
        requestTimeoutSeconds: Double?,
        isFailoverAttempt: Bool,
        suppressErrorIfFailoverEligible: Bool
    ) async -> ProviderRunOutcome {
        if profile.isOnDevice {
            return await self.runOnDeviceFoundationModelTurn(
                conversationID: conversationID,
                generation: generation,
                isFailoverAttempt: isFailoverAttempt,
                suppressErrorIfFailoverEligible: suppressErrorIfFailoverEligible
            )
        }

        let maxIterations = max(1, generation.maxToolIterations)

        for iteration in 0..<maxIterations {
            if Task.isCancelled { return .failed }
            guard let conv = self.conversation(by: conversationID) else { return .failed }

            let tools = self.effectiveTools(for: conv)
            let displayModel = isFailoverAttempt ? "\(model) (Failover)" : model
            let assistantMsg = ChatMessage(role: .assistant, content: "", reasoning: "", modelUsed: displayModel)
            let assistantMsgID = assistantMsg.id
            self.appendMessage(assistantMsg, to: conversationID)

            let apiKey = self.resolvedAPIKey(for: profile)
            let systemPrompt = self.effectiveSystemPrompt(for: conv)
            var historyForRequest = await self.prepareMessagesForRequest(
                systemPrompt: systemPrompt,
                messages: conv.messages,
                profile: profile,
                apiKey: apiKey,
                model: model
            )

            var completedToolCalls: [StreamedToolCall] = []
            var receivedAnyOutput = false
            var streamError: Error?
            var hasRetriedCLSSpill = false

            while true {
                completedToolCalls = []
                receivedAnyOutput = false
                streamError = nil

                let stream = self.router.streamHTTPCompletion(
                    profile: profile,
                    apiKey: apiKey,
                    model: model,
                    systemPrompt: systemPrompt,
                    messages: historyForRequest,
                    tools: tools,
                    generation: generation,
                    requestTimeoutSeconds: iteration == 0 ? requestTimeoutSeconds : nil,
                    sessionID: conversationID.uuidString
                )

                do {
                    for try await event in stream {
                        if Task.isCancelled { break }
                        switch event {
                        case .contentDelta(let delta):
                            receivedAnyOutput = true
                            self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                                msg.content += delta
                            }
                        case .reasoningDelta(let delta):
                            receivedAnyOutput = true
                            self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                                msg.reasoning += delta
                            }
                        case .toolCallsUpdated(let streamedCalls):
                            receivedAnyOutput = true
                            let records = self.makeToolCallRecords(from: streamedCalls)
                            self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                                msg.toolCalls = records
                            }
                        case .metricsUpdated(let metrics):
                            self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                                msg.metrics = metrics
                            }
                        case .finished(_, let toolCalls, let metrics):
                            completedToolCalls = toolCalls
                            self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                                if let m = metrics { msg.metrics = m }
                                if !toolCalls.isEmpty {
                                    msg.toolCalls = self.makeToolCallRecords(from: toolCalls)
                                }
                            }
                        }
                    }
                } catch is CancellationError {
                    self.persistConversation(id: conversationID)
                    return .failed
                } catch let err as LLMClientError where err.errorDescription == LLMClientError.cancelled.errorDescription {
                    self.persistConversation(id: conversationID)
                    return .failed
                } catch {
                    streamError = error
                }

                if case .clsSpillCapacityExceeded = streamError as? LLMClientError,
                   !hasRetriedCLSSpill,
                   !receivedAnyOutput,
                   !Task.isCancelled,
                   let compacted = await self.forceCompactForCLSSpill(
                       conversationID: conversationID,
                       trailingAssistantMsgID: assistantMsgID,
                       systemPrompt: systemPrompt,
                       messages: historyForRequest,
                       profile: profile,
                       apiKey: apiKey,
                       model: model
                   ) {
                    hasRetriedCLSSpill = true
                    historyForRequest = compacted
                    continue
                }
                break
            }

            if let error = streamError {
                if iteration == 0 && !receivedAnyOutput && suppressErrorIfFailoverEligible && Self.isFailoverEligibleError(error) {
                    return .failoverEligible(reason: error.localizedDescription, messageID: assistantMsgID)
                }
                self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                    msg.errorMessage = error.localizedDescription
                }
                self.persistConversation(id: conversationID)
                return .failed
            }

            self.persistConversation(id: conversationID)

            if Task.isCancelled || completedToolCalls.isEmpty {
                if !Task.isCancelled {
                    let finalText = self.conversation(by: conversationID)?
                        .messages.first(where: { $0.id == assistantMsgID })?.content ?? ""
                    let botID = self.bot(for: self.conversation(by: conversationID)).id
                    self.extractAndMergeTodosIfAny(from: finalText, botID: botID, conversationID: conversationID)
                }
                return .succeeded
            }

            // Execute tool calls (with approval checks) and append tool result messages
            let records = self.makeToolCallRecords(from: completedToolCalls)
            let activeConvForTools = self.conversation(by: conversationID)
            for (tcIdx, record) in records.enumerated() {
                if Task.isCancelled { return .failed }

                let decision = await self.obtainApproval(for: record, conversation: activeConvForTools)
                if Task.isCancelled { return .failed }

                if decision == .alwaysAllow {
                    let key = AppSettings.toolPermissionKey(serverName: record.serverName, toolName: record.toolName)
                    self.settings.alwaysAllowedTools.insert(key)
                    self.saveSettings()
                }

                if decision == .deny {
                    let denialText = "Tool call denied by user."
                    self.updateToolCall(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                        tc.status = .denied
                        tc.resultText = denialText
                        tc.isError = true
                    }
                    self.appendMessage(
                        ChatMessage(
                            role: .tool,
                            content: denialText,
                            toolCallID: record.id,
                            toolName: record.qualifiedName
                        ),
                        to: conversationID
                    )
                    continue
                }

                self.updateToolCall(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                    tc.status = .running
                }

                let start = Date()
                do {
                    let rawText: String
                    let isErrorFlag: Bool
                    if record.serverName == ResearchSubagent.virtualServerName
                        && record.toolName == ResearchSubagent.virtualToolName {
                        rawText = try await self.executeResearchSubagentToolCall(
                            record: record,
                            conversation: activeConvForTools
                        )
                        isErrorFlag = false
                    } else {
                        let scopedArgs = self.scopedToolArgumentsJSON(for: record, conversation: activeConvForTools)
                        let result = try await self.mcpManager.callTool(
                            serverName: record.serverName,
                            toolName: record.toolName,
                            argumentsJSON: scopedArgs
                        )
                        rawText = result.text
                        isErrorFlag = result.isError
                    }
                    let trimmedText = ContextCompactor.trimToolOutput(
                        rawText.isEmpty ? "(empty tool result)" : rawText,
                        maxChars: self.effectiveContextBudgetConfig(for: profile).maxToolResultChars
                    )
                    let elapsed = Date().timeIntervalSince(start) * 1000.0
                    self.updateToolCall(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                        tc.status = isErrorFlag ? .failed : .completed
                        tc.resultText = trimmedText
                        tc.isError = isErrorFlag
                        tc.durationMs = elapsed
                    }
                    self.appendMessage(
                        ChatMessage(
                            role: .tool,
                            content: trimmedText,
                            toolCallID: record.id,
                            toolName: record.qualifiedName
                        ),
                        to: conversationID
                    )
                } catch {
                    let elapsed = Date().timeIntervalSince(start) * 1000.0
                    let errText = "Error executing tool: \(error.localizedDescription)"
                    self.updateToolCall(at: tcIdx, in: assistantMsgID, conversationID: conversationID) { tc in
                        tc.status = .failed
                        tc.resultText = errText
                        tc.isError = true
                        tc.durationMs = elapsed
                    }
                    self.appendMessage(
                        ChatMessage(
                            role: .tool,
                            content: errText,
                            toolCallID: record.id,
                            toolName: record.qualifiedName
                        ),
                        to: conversationID
                    )
                }
            }

            self.persistConversation(id: conversationID)
        }
        return .succeeded
    }

    public static func isFailoverEligibleError(_ error: Error) -> Bool {
        LLMRouter.isFailoverEligibleError(error)
    }

    private func runOnDeviceFoundationModelTurn(
        conversationID: UUID,
        generation: GenerationParameters,
        isFailoverAttempt: Bool,
        suppressErrorIfFailoverEligible: Bool
    ) async -> ProviderRunOutcome {
        guard let conv = self.conversation(by: conversationID) else { return .failed }
        let tools = self.effectiveTools(for: conv)
        let systemPrompt = self.effectiveSystemPrompt(for: conv)
        let profile = self.effectiveProfile(for: conv)
        let historyForRequest = await self.prepareMessagesForRequest(
            systemPrompt: systemPrompt,
            messages: conv.messages,
            profile: profile,
            apiKey: "",
            model: OnDeviceFoundationModelClient.modelDisplayName
        )

        let displayModel = isFailoverAttempt
            ? "\(OnDeviceFoundationModelClient.modelDisplayName) (Failover)"
            : OnDeviceFoundationModelClient.modelDisplayName
        let assistantMsg = ChatMessage(
            role: .assistant,
            content: "",
            reasoning: "",
            modelUsed: displayModel
        )
        let assistantMsgID = assistantMsg.id
        self.appendMessage(assistantMsg, to: conversationID)

        var receivedAnyOutput = false
        let stream = OnDeviceFoundationModelClient.streamChat(
            systemPrompt: systemPrompt,
            messages: historyForRequest,
            tools: tools,
            generation: generation
        ) { [weak self] mcpTool, argsJSON in
            guard let self else { return "Error: App closed." }
            return await self.executeOnDeviceMCPToolCall(
                tool: mcpTool,
                argumentsJSON: argsJSON,
                assistantMsgID: assistantMsgID,
                conversationID: conversationID
            )
        }

        do {
            for try await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .contentDelta(let delta):
                    receivedAnyOutput = true
                    self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                        msg.content += delta
                    }
                case .finished(let durationMs):
                    self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                        msg.metrics = MessageMetrics(durationMs: durationMs)
                    }
                }
            }
            self.persistConversation(id: conversationID)
            let finalText = self.conversation(by: conversationID)?
                .messages.first(where: { $0.id == assistantMsgID })?.content ?? ""
            let botID = self.bot(for: self.conversation(by: conversationID)).id
            self.extractAndMergeTodosIfAny(from: finalText, botID: botID, conversationID: conversationID)
            return .succeeded
        } catch is CancellationError {
            self.persistConversation(id: conversationID)
            return .failed
        } catch let err as OnDeviceModelError where err.errorDescription == OnDeviceModelError.cancelled.errorDescription {
            self.persistConversation(id: conversationID)
            return .failed
        } catch {
            if !receivedAnyOutput && suppressErrorIfFailoverEligible && Self.isFailoverEligibleError(error) {
                return .failoverEligible(reason: error.localizedDescription, messageID: assistantMsgID)
            }
            self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
                msg.errorMessage = error.localizedDescription
            }
            self.persistConversation(id: conversationID)
            return .failed
        }
    }

    private func removeMessage(id: UUID, in conversationID: UUID) {
        guard let cIdx = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        conversations[cIdx].messages.removeAll { $0.id == id }
    }

    private func executeOnDeviceMCPToolCall(
        tool: MCPTool,
        argumentsJSON: String,
        assistantMsgID: UUID,
        conversationID: UUID
    ) async -> String {
        let callID = "fm_\(UUID().uuidString.prefix(8))"
        let record = ToolCallRecord(
            id: callID,
            qualifiedName: tool.qualifiedName,
            serverName: tool.serverName,
            toolName: tool.name,
            argumentsJSON: argumentsJSON.isEmpty ? "{}" : argumentsJSON,
            status: .awaitingApproval
        )

        var insertedIndex = 0
        self.mutateMessage(id: assistantMsgID, in: conversationID) { msg in
            insertedIndex = msg.toolCalls.count
            msg.toolCalls.append(record)
        }

        let activeConv = self.conversation(by: conversationID)
        let decision = await self.obtainApproval(for: record, conversation: activeConv)
        if decision == .alwaysAllow {
            let key = AppSettings.toolPermissionKey(serverName: record.serverName, toolName: record.toolName)
            self.settings.alwaysAllowedTools.insert(key)
            self.saveSettings()
        }

        if decision == .deny {
            let denial = "Tool call denied by user."
            self.updateToolCall(at: insertedIndex, in: assistantMsgID, conversationID: conversationID) { tc in
                tc.status = .denied
                tc.resultText = denial
                tc.isError = true
            }
            return denial
        }

        self.updateToolCall(at: insertedIndex, in: assistantMsgID, conversationID: conversationID) { tc in
            tc.status = .running
        }

        let start = Date()
        do {
            let rawText: String
            let isErrorFlag: Bool
            if record.serverName == ResearchSubagent.virtualServerName
                && record.toolName == ResearchSubagent.virtualToolName {
                rawText = try await self.executeResearchSubagentToolCall(record: record, conversation: activeConv)
                isErrorFlag = false
            } else {
                let scopedArgs = self.scopedToolArgumentsJSON(for: record, conversation: activeConv)
                let result = try await self.mcpManager.callTool(
                    serverName: record.serverName,
                    toolName: record.toolName,
                    argumentsJSON: scopedArgs
                )
                rawText = result.text
                isErrorFlag = result.isError
            }
            let trimmedText = ContextCompactor.trimToolOutput(
                rawText.isEmpty ? "(empty tool result)" : rawText,
                maxChars: self.settings.contextBudget.maxToolResultChars
            )
            let elapsed = Date().timeIntervalSince(start) * 1000.0
            self.updateToolCall(at: insertedIndex, in: assistantMsgID, conversationID: conversationID) { tc in
                tc.status = isErrorFlag ? .failed : .completed
                tc.resultText = trimmedText
                tc.isError = isErrorFlag
                tc.durationMs = elapsed
            }
            self.persistConversation(id: conversationID)
            return trimmedText
        } catch {
            let elapsed = Date().timeIntervalSince(start) * 1000.0
            let errText = "Error executing tool: \(error.localizedDescription)"
            self.updateToolCall(at: insertedIndex, in: assistantMsgID, conversationID: conversationID) { tc in
                tc.status = .failed
                tc.resultText = errText
                tc.isError = true
                tc.durationMs = elapsed
            }
            self.persistConversation(id: conversationID)
            return errText
        }
    }

    // MARK: - Per-Bot Tool & Prompt Scoping (Gmail Multi-Bot Isolation)

    /// Returns MCP tools visible to a given conversation, enforcing per-bot Gmail access, read/write permissions,
    /// and optionally exposing the scoped read-only Research Subagent tool.
    public func effectiveTools(for conversation: Conversation?) -> [MCPTool] {
        let excluded = conversation?.disabledMCPServers ?? []
        let allTools = mcpManager.activeTools(excluding: excluded)
        let targetBot = bot(for: conversation)
        let allowedGmailAccounts = authorizedGmailAccounts(for: targetBot)

        var filtered = allTools.filter { tool in
            if tool.serverName == BotConfig.gmailMCPServerName {
                guard targetBot.gmailAccess.enabled && !allowedGmailAccounts.isEmpty else {
                    return false
                }
                if BotGmailAccess.writeToolNames.contains(tool.name) {
                    guard targetBot.gmailAccess.allowWriteTools else { return false }
                    if tool.name == "create_gmail_draft" {
                        return allowedGmailAccounts.contains { $0.accessMode.allowsDrafts }
                    }
                    return allowedGmailAccounts.contains { $0.accessMode.allowsSendAndModify }
                }
            }
            return true
        }

        if settings.enableResearchSubagent,
           filtered.contains(where: { ResearchSubagent.isReadOnlyTool($0) }) {
            filtered.append(ResearchSubagent.virtualMCPTool())
        }

        return filtered
    }

    /// Appends authorized Gmail account context and structured turn context (date/time, standing orders,
    /// plain-Markdown memory, and open action todos) to the conversation's system prompt.
    public func effectiveSystemPrompt(for conversation: Conversation) -> String {
        let targetBot = bot(for: conversation)
        let allowedAccounts = authorizedGmailAccounts(for: targetBot)
        var prompt = conversation.systemPrompt

        if targetBot.gmailAccess.enabled && !allowedAccounts.isEmpty {
            let accountLines = allowedAccounts.map { acct in
                let domainSuffix = acct.accountType == .workspace && !acct.hostedDomain.isEmpty ? ", domain: \(acct.hostedDomain)" : ""
                return "- \(acct.label) <\(acct.emailAddress)> [\(acct.accountType.displayName)\(domainSuffix), account mode: \(acct.accessMode.shortLabel)]"
            }.joined(separator: "\n")

            let writeNote = targetBot.gmailAccess.allowWriteTools
                ? "Write tools are enabled for this bot (prefer drafts over sending unless explicitly asked)."
                : "This bot has READ-ONLY Gmail access (do not attempt to draft, send, or modify labels)."

            prompt += """

            [Connected Google Mail Accounts Authorized for This Bot]
            \(accountLines)
            \(writeNote)
            """
        }

        let globalStanding = memoryDocuments.first(where: { $0.botID == nil && $0.kind == .standingOrders })?.markdown
        let globalMemory = memoryDocuments.first(where: { $0.botID == nil && $0.kind == .memory })?.markdown
        let botStanding = memoryDocuments.first(where: { $0.botID == targetBot.id && $0.kind == .standingOrders })?.markdown
        let botMemory = memoryDocuments.first(where: { $0.botID == targetBot.id && $0.kind == .memory })?.markdown
        let openTodos = agentTodos.filter { !$0.isCompleted && ($0.botID == nil || $0.botID == targetBot.id) }

        let turnAddendum = TurnContextBuilder.buildTurnAddendum(
            globalStandingOrders: globalStanding,
            globalMemory: globalMemory,
            botStandingOrders: botStanding,
            botMemory: botMemory,
            openTodos: openTodos
        )
        if !turnAddendum.isEmpty {
            prompt += "\n\n" + turnAddendum
        }

        return prompt
    }

    /// Injects `_allowed_account_ids` into Gmail MCP tool arguments when a bot is scoped to specific accounts.
    public func scopedToolArgumentsJSON(for record: ToolCallRecord, conversation: Conversation?) -> String {
        guard record.serverName == BotConfig.gmailMCPServerName else {
            return record.argumentsJSON
        }
        let targetBot = bot(for: conversation)
        let allowed = authorizedGmailAccounts(for: targetBot)
        guard !targetBot.gmailAccess.allowedAccountIDs.isEmpty else {
            return record.argumentsJSON
        }
        let idsCSV = allowed.map { $0.id.uuidString }.joined(separator: ",")
        let baseData = record.argumentsJSON.data(using: .utf8) ?? Data("{}".utf8)
        var dict = (try? JSONSerialization.jsonObject(with: baseData) as? [String: Any]) ?? [:]
        dict["_allowed_account_ids"] = idsCSV
        if let updated = try? JSONSerialization.data(withJSONObject: dict),
           let str = String(data: updated, encoding: .utf8) {
            return str
        }
        return record.argumentsJSON
    }

    private func obtainApproval(for record: ToolCallRecord, conversation: Conversation?) async -> ToolApprovalDecision {
        // 0a. Scoped read-only Research Subagent is always safe to run
        if record.serverName == ResearchSubagent.virtualServerName && record.toolName == ResearchSubagent.virtualToolName {
            return .allowOnce
        }

        // 0b. Evaluate declarative ToolPermissionEngine rules first (.interactive context)
        let ruleEval = ToolPermissionEngine.evaluate(
            serverName: record.serverName,
            toolName: record.toolName,
            argumentsJSON: record.argumentsJSON,
            context: .interactive,
            rules: settings.toolPermissionRules
        )
        if ruleEval.matchedRule != nil {
            switch ruleEval.action {
            case .allow:
                return .allowOnce
            case .deny:
                return .deny
            case .ask:
                // Check explicit per-tool Always Allow before prompting user
                let permKey = AppSettings.toolPermissionKey(serverName: record.serverName, toolName: record.toolName)
                if settings.alwaysAllowedTools.contains(permKey) {
                    return .allowOnce
                }
                pendingApprovalToolCallIDs.insert(record.id)
                return await withCheckedContinuation { continuation in
                    approvalContinuations[record.id] = continuation
                }
            }
        }

        // 0c. Per-bot read-only Gmail auto-approval (write/send/modify tools still require explicit approval)
        if record.serverName == BotConfig.gmailMCPServerName {
            let targetBot = bot(for: conversation)
            if targetBot.gmailAccess.autoApproveReadOnlyTools && BotGmailAccess.readOnlyToolNames.contains(record.toolName) {
                return .allowOnce
            }
        }

        // 1. Check server-specific override first
        if let serverCfg = mcpManager.serverConfig(named: record.serverName) {
            switch serverCfg.approvalOverride {
            case .autoApprove:
                return .allowOnce
            case .alwaysAsk:
                break
            case .inheritGlobal:
                if settings.globalToolApprovalMode == .autoApproveAll {
                    return .allowOnce
                }
            }
        } else if settings.globalToolApprovalMode == .autoApproveAll {
            return .allowOnce
        }

        // 2. Check per-tool Always Allow set
        let permKey = AppSettings.toolPermissionKey(serverName: record.serverName, toolName: record.toolName)
        if settings.alwaysAllowedTools.contains(permKey) {
            return .allowOnce
        }

        // 3. Suspend and wait for user click in UI
        pendingApprovalToolCallIDs.insert(record.id)
        return await withCheckedContinuation { continuation in
            approvalContinuations[record.id] = continuation
        }
    }

    private func makeToolCallRecords(from streamed: [StreamedToolCall]) -> [ToolCallRecord] {
        streamed.map { sc in
            if let tool = mcpManager.tool(forQualifiedName: sc.name) {
                return ToolCallRecord(
                    id: sc.id,
                    qualifiedName: sc.name,
                    serverName: tool.serverName,
                    toolName: tool.name,
                    argumentsJSON: sc.arguments.isEmpty ? "{}" : sc.arguments,
                    status: .awaitingApproval
                )
            }
            // Fallback split on `__`
            let parts = sc.name.components(separatedBy: "__")
            let srv = parts.count >= 2 ? parts[0] : "unknown"
            let tName = parts.count >= 2 ? parts.dropFirst().joined(separator: "__") : sc.name
            return ToolCallRecord(
                id: sc.id,
                qualifiedName: sc.name,
                serverName: srv,
                toolName: tName,
                argumentsJSON: sc.arguments.isEmpty ? "{}" : sc.arguments,
                status: .awaitingApproval
            )
        }
    }

    private func conversation(by id: UUID) -> Conversation? {
        conversations.first(where: { $0.id == id })
    }

    private func appendMessage(_ msg: ChatMessage, to conversationID: UUID) {
        guard let idx = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        conversations[idx].messages.append(msg)
        conversations[idx].updatedAt = Date()
    }

    private func mutateMessage(id: UUID, in conversationID: UUID, _ mutate: (inout ChatMessage) -> Void) {
        guard let cIdx = conversations.firstIndex(where: { $0.id == conversationID }),
              let mIdx = conversations[cIdx].messages.firstIndex(where: { $0.id == id }) else { return }
        mutate(&conversations[cIdx].messages[mIdx])
    }

    private func updateToolCall(
        at tcIndex: Int,
        in messageID: UUID,
        conversationID: UUID,
        _ mutate: (inout ToolCallRecord) -> Void
    ) {
        mutateMessage(id: messageID, in: conversationID) { msg in
            guard msg.toolCalls.indices.contains(tcIndex) else { return }
            mutate(&msg.toolCalls[tcIndex])
        }
    }

    private func persistConversation(id: UUID) {
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        persistConversation(at: idx)
    }

    // Internal bridges for ScheduledTaskRunner extension
    internal func makeToolCallRecordsPublic(from streamed: [StreamedToolCall]) -> [ToolCallRecord] {
        makeToolCallRecords(from: streamed)
    }

    internal func appendMessageToConversation(_ msg: ChatMessage, conversationID: UUID) {
        appendMessage(msg, to: conversationID)
    }

    internal func mutateMessageByID(_ id: UUID, in conversationID: UUID, _ mutate: (inout ChatMessage) -> Void) {
        mutateMessage(id: id, in: conversationID, mutate)
    }

    internal func updateToolCallByID(
        at tcIndex: Int,
        in messageID: UUID,
        conversationID: UUID,
        _ mutate: (inout ToolCallRecord) -> Void
    ) {
        updateToolCall(at: tcIndex, in: messageID, conversationID: conversationID, mutate)
    }

    internal func removeMessageByID(_ id: UUID, in conversationID: UUID) {
        removeMessage(id: id, in: conversationID)
    }

    internal func persistConversationByID(_ id: UUID) {
        persistConversation(id: id)
    }

    // Internal bridges for AppStateSync extension
    internal func setSyncStatus(_ status: SyncRunStatus) {
        self.syncStatus = status
    }

    internal func setSyncSecretFlags(hasToken: Bool, hasPassphrase: Bool) {
        self.hasSyncToken = hasToken
        self.hasSyncPassphrase = hasPassphrase
    }

    internal func setActiveRelayJobStatusText(_ text: String?) {
        self.activeRelayJobStatusText = text
    }

    internal func setLastCompactionSummary(_ summary: String?) {
        self.lastCompactionSummary = summary
    }

    internal func setIsGenerating(_ value: Bool) {
        self.isGenerating = value
    }

    // Internal bridges for AppStateMCPGateway extension
    internal func setHasMCPGatewayToken(_ value: Bool) {
        self.hasMCPGatewayToken = value
    }

    internal func setMCPGatewayRunning(_ running: Bool, message: String?) {
        self.isMCPGatewayRunning = running
        self.mcpGatewayStatusMessage = message
    }
}
