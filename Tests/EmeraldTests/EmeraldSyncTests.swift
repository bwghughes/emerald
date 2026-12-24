import Foundation
import Testing
@testable import EmeraldCore
@testable import EmeraldSync

// MARK: - Mock URLProtocol for CloudflareSyncClient HTTP Tests

private final class MockSyncURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockSyncURLProtocol.self]
    return URLSession(configuration: config)
}

private func extractBodyData(from request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

@Suite("EmeraldSync Tests", .serialized)
struct EmeraldSyncTests {

    // MARK: - 1. AES-256-GCM Envelope Encryption

    @Test("AES-256-GCM round-trip encrypts with unique nonces and rejects wrong passphrase")
    func aesGcmRoundTripAndWrongPassphrase() throws {
        let plaintext = #"{"title":"Quarterly Budget","notes":"£4,250.50 — confidential 🔐"}"#
        let passphrase = "correct-horse-battery-staple"

        let cipher1 = try SyncCrypto.encrypt(plaintext, passphrase: passphrase)
        let cipher2 = try SyncCrypto.encrypt(plaintext, passphrase: passphrase)

        // Random 96-bit nonce ensures identical plaintexts produce distinct ciphertexts
        #expect(cipher1 != cipher2)
        #expect(!cipher1.contains("Quarterly Budget"))

        // Both ciphertexts decrypt back identically
        #expect(try SyncCrypto.decrypt(cipher1, passphrase: passphrase) == plaintext)
        #expect(try SyncCrypto.decrypt(cipher2, passphrase: passphrase) == plaintext)

        // Wrong passphrase must fail authentication
        #expect(throws: SyncCryptoError.self) {
            _ = try SyncCrypto.decrypt(cipher1, passphrase: "wrong-passphrase")
        }

        // Tampered ciphertext must fail authentication
        var corrupted = try #require(Data(base64Encoded: cipher1))
        corrupted[corrupted.count - 1] ^= 0xFF
        #expect(throws: SyncCryptoError.self) {
            _ = try SyncCrypto.decrypt(corrupted.base64EncodedString(), passphrase: passphrase)
        }

        // Empty passphrase must be rejected
        #expect(throws: SyncCryptoError.self) {
            _ = try SyncCrypto.encrypt(plaintext, passphrase: "")
        }
    }

    // MARK: - 2. SyncRecord & REST DTO JSON Encoding/Decoding with Fractional ISO-8601

    @Test("SyncRecord and REST DTOs round-trip with fractional and whole-second ISO-8601 dates")
    func syncRecordFractionalISO8601Codec() throws {
        let fractionalJSON = """
        {
          "serverTime": "2026-12-23T15:02:32.456Z",
          "changes": [
            {
              "id": "conv-123",
              "kind": "conversation",
              "updatedAt": "2026-12-23T15:01:10.789Z",
              "deleted": false,
              "deviceId": "dev-mac-1",
              "payload": "{\\"hello\\":\\"world\\"}",
              "encrypted": false
            },
            {
              "id": "task-456",
              "kind": "scheduled_task",
              "updatedAt": "2026-12-23T15:00:00Z",
              "deleted": true,
              "deviceId": "dev-ios-1",
              "payload": "",
              "encrypted": false
            }
          ]
        }
        """

        let decoder = SyncDateCodec.makeDecoder()
        let decoded = try decoder.decode(SyncPullResponse.self, from: Data(fractionalJSON.utf8))
        #expect(decoded.changes.count == 2)
        #expect(decoded.changes[0].kind == .conversation)
        #expect(decoded.changes[0].deleted == false)
        #expect(decoded.changes[1].kind == .scheduledTask)
        #expect(decoded.changes[1].deleted == true)

        // Verify sub-second precision is preserved on re-encode -> decode
        let encoder = SyncDateCodec.makeEncoder()
        let reEncoded = try encoder.encode(decoded)
        let reEncodedString = try #require(String(data: reEncoded, encoding: .utf8))
        #expect(reEncodedString.contains(".456Z"))
        #expect(reEncodedString.contains(".789Z"))

        let roundTripped = try decoder.decode(SyncPullResponse.self, from: reEncoded)
        #expect(abs(roundTripped.serverTime.timeIntervalSince(decoded.serverTime)) < 0.001)
        #expect(abs(roundTripped.changes[0].updatedAt.timeIntervalSince(decoded.changes[0].updatedAt)) < 0.001)

        // Verify SyncPullRequest encodes explicit null when since == nil
        let nilSinceData = try encoder.encode(SyncPullRequest(since: nil, deviceId: "dev-1"))
        let nilSinceJSON = try #require(String(data: nilSinceData, encoding: .utf8))
        #expect(nilSinceJSON.contains("\"since\":null"))
    }

    @Test("Legacy AppSettings JSON without syncConfig decodes cleanly with defaults")
    func backwardCompatibleAppSettingsDecoding() throws {
        let legacyJSON = """
        {
          "showThinkingBlocks": false,
          "statusPollIntervalSeconds": 5.0
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.showThinkingBlocks == false)
        #expect(decoded.statusPollIntervalSeconds == 5.0)
        #expect(decoded.syncConfig.isEnabled == false)
        #expect(decoded.syncConfig.workerBaseURL == "")
        #expect(decoded.syncConfig.encryptPayloads == false)
    }

    // MARK: - 3. LWW Merge & Deletion Tombstone Propagation

    @Test("LWW merge resolves conflicts by updatedAt and propagates deletion tombstones across devices")
    @MainActor
    func lwwMergeAndTombstonePropagation() throws {
        let tmpMac = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-mac-\(UUID().uuidString)", isDirectory: true)
        let tmpIOS = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-ios-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tmpMac)
            try? FileManager.default.removeItem(at: tmpIOS)
        }

        let macSecrets = InMemorySyncSecretStore(token: "tok-123", passphrase: "shared-e2e-passphrase")
        let iosSecrets = InMemorySyncSecretStore(token: "tok-123", passphrase: "shared-e2e-passphrase")

        let macState = AppState(store: PersistenceStore(baseDirectory: tmpMac), syncSecrets: macSecrets)
        let iosState = AppState(store: PersistenceStore(baseDirectory: tmpIOS), syncSecrets: iosSecrets)

        macState.settings.syncConfig.encryptPayloads = true
        iosState.settings.syncConfig.encryptPayloads = true

        // Create a conversation and scheduled task on Mac
        let conv = macState.createNewConversation()
        macState.renameConversation(id: conv.id, newTitle: "Mac Architecture Notes")
        let task = macState.upsertScheduledTask(ScheduledTask(
            name: "Morning Briefing",
            botID: BotConfig.generalBotID,
            prompt: "Summarize today."
        ))

        // Export encrypted sync records from Mac -> apply onto iOS
        let macRecords = try macState.buildLocalSyncRecords()
        #expect(macRecords.contains(where: { $0.id == conv.id.uuidString && $0.kind == .conversation && $0.encrypted }))
        #expect(macRecords.contains(where: { $0.id == task.id.uuidString && $0.kind == .scheduledTask && $0.encrypted }))

        // Wrong passphrase on iOS must throw encryptionError
        #expect(throws: SyncError.self) {
            _ = try iosState.applyRemoteSyncRecords(macRecords, passphrase: "wrong-passphrase")
        }

        // Correct passphrase merges onto iOS
        let appliedOnIOS = try iosState.applyRemoteSyncRecords(macRecords)
        #expect(appliedOnIOS >= 2)
        #expect(iosState.conversations.first(where: { $0.id == conv.id })?.title == "Mac Architecture Notes")
        #expect(iosState.scheduledTasks.first(where: { $0.id == task.id })?.name == "Morning Briefing")

        // Stale remote record MUST NOT overwrite a newer local edit (LWW)
        let staleConv = Conversation(
            id: conv.id,
            botID: conv.botID,
            title: "Stale Title That Must Lose",
            createdAt: conv.createdAt,
            updatedAt: Date().addingTimeInterval(-3600)
        )
        let stalePayload = try String(data: SyncDateCodec.makeEncoder().encode(staleConv), encoding: .utf8)!
        let staleRecord = SyncRecord(
            id: conv.id.uuidString,
            kind: .conversation,
            updatedAt: staleConv.updatedAt,
            deleted: false,
            deviceId: "old-device",
            payload: stalePayload,
            encrypted: false
        )
        let staleApplied = try iosState.applyRemoteSyncRecords([staleRecord])
        #expect(staleApplied == 0)
        #expect(iosState.conversations.first(where: { $0.id == conv.id })?.title == "Mac Architecture Notes")

        // Newer remote edit MUST win (LWW)
        let newerDate = Date().addingTimeInterval(60)
        let newerConv = Conversation(
            id: conv.id,
            botID: conv.botID,
            title: "Edited on iPad",
            createdAt: conv.createdAt,
            updatedAt: newerDate
        )
        let newerPayload = try String(data: SyncDateCodec.makeEncoder().encode(newerConv), encoding: .utf8)!
        let newerRecord = SyncRecord(
            id: conv.id.uuidString,
            kind: .conversation,
            updatedAt: newerDate,
            deleted: false,
            deviceId: "ipad-1",
            payload: newerPayload,
            encrypted: false
        )
        let newerApplied = try iosState.applyRemoteSyncRecords([newerRecord])
        #expect(newerApplied == 1)
        #expect(iosState.conversations.first(where: { $0.id == conv.id })?.title == "Edited on iPad")

        // Deletion tombstone created on Mac propagates to iOS and deletes conversation & task
        let deleteTime = Date().addingTimeInterval(120)
        macState.deleteConversation(id: conv.id)
        macState.deleteScheduledTask(id: task.id)
        macState.store.recordTombstone(id: conv.id.uuidString, kind: .conversation, deletedAt: deleteTime)
        macState.store.recordTombstone(id: task.id.uuidString, kind: .scheduledTask, deletedAt: deleteTime)

        let tombstoneRecords = try macState.buildLocalSyncRecords()
            .filter { $0.deleted }
        #expect(tombstoneRecords.contains(where: { $0.id == conv.id.uuidString && $0.kind == .conversation }))
        #expect(tombstoneRecords.contains(where: { $0.id == task.id.uuidString && $0.kind == .scheduledTask }))

        let deletedCount = try iosState.applyRemoteSyncRecords(tombstoneRecords)
        #expect(deletedCount == 2)
        #expect(!iosState.conversations.contains(where: { $0.id == conv.id }))
        #expect(!iosState.scheduledTasks.contains(where: { $0.id == task.id }))

        // Re-applying an older non-deleted record cannot resurrect a newer deletion tombstone
        let resurrected = try iosState.applyRemoteSyncRecords([newerRecord])
        #expect(resurrected == 0)
        #expect(!iosState.conversations.contains(where: { $0.id == conv.id }))
    }

    // MARK: - 4. Zero Secret Leakage Guarantee

    @Test("Sync payloads NEVER contain EndpointProfile.apiKey or Keychain secrets and preserve device-local syncConfig")
    @MainActor
    func noSecretsLeakIntoSyncPayloads() throws {
        let tmpA = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-sec-a-\(UUID().uuidString)", isDirectory: true)
        let tmpB = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-sec-b-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tmpA)
            try? FileManager.default.removeItem(at: tmpB)
        }

        let bearerSecret = "SUPER-SECRET-SYNC-BEARER-TOKEN-999"
        let e2ePassphrase = "SUPER-SECRET-E2E-PASSPHRASE-888"
        let anthropicAPIKey = "sk-ant-api03-MUST-NEVER-LEAK-777"
        let openAIAPIKey = "sk-proj-MUST-NEVER-LEAK-666"

        let secretsA = InMemorySyncSecretStore(token: bearerSecret, passphrase: e2ePassphrase)
        let stateA = AppState(store: PersistenceStore(baseDirectory: tmpA), syncSecrets: secretsA)

        var anthropic = EndpointProfile.presetAnthropic()
        anthropic.apiKey = anthropicAPIKey
        var openAI = EndpointProfile.presetOpenAI()
        openAI.apiKey = openAIAPIKey
        stateA.settings.endpointProfiles.append(anthropic)
        stateA.settings.endpointProfiles.append(openAI)
        stateA.settings.showThinkingBlocks = false
        stateA.settings.syncConfig.deviceName = "Ben's Mac Studio"
        stateA.settings.syncConfig.encryptPayloads = false
        stateA.saveSettings()

        let records = try stateA.buildLocalSyncRecords(encrypt: false)
        let allPayloadText = records.map(\.payload).joined(separator: "\n")

        #expect(!allPayloadText.contains(anthropicAPIKey))
        #expect(!allPayloadText.contains(openAIAPIKey))
        #expect(!allPayloadText.contains(bearerSecret))
        #expect(!allPayloadText.contains(e2ePassphrase))
        #expect(!allPayloadText.contains("Ben's Mac Studio"))
        #expect(!allPayloadText.contains("syncConfig"))

        // Verify sanitizedForSync() also strips all EndpointProfile apiKeys
        let sanitized = stateA.settings.sanitizedForSync()
        #expect(sanitized.endpointProfiles.allSatisfy { $0.apiKey.isEmpty })

        // Apply settings record onto Device B (fresh install) and verify Device B preserves its own deviceID & deviceName
        let stateB = AppState(store: PersistenceStore(baseDirectory: tmpB), syncSecrets: InMemorySyncSecretStore())
        let originalDeviceB_ID = stateB.settings.syncConfig.deviceID
        stateB.settings.syncConfig.deviceName = "Ben's iPhone 16 Pro"
        stateB.saveSettings()

        let settingsRecord = try #require(records.first(where: { $0.kind == .settings }))

        let applied = try stateB.applyRemoteSyncRecords([settingsRecord])
        #expect(applied == 1)
        #expect(stateB.settings.showThinkingBlocks == false)
        #expect(stateB.settings.endpointProfiles.contains(where: { $0.id == anthropic.id && $0.apiKey.isEmpty }))
        #expect(stateB.settings.syncConfig.deviceID == originalDeviceB_ID)
        #expect(stateB.settings.syncConfig.deviceName == "Ben's iPhone 16 Pro")
    }

    @Test("Fresh device configuring only Sync does not push default settings and cleanly pulls existing cloud settings")
    @MainActor
    func freshDeviceDoesNotOverwriteExistingSyncedSettings() throws {
        let tmpMac = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-existing-mac-\(UUID().uuidString)", isDirectory: true)
        let tmpFreshIOS = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-fresh-ios-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tmpMac)
            try? FileManager.default.removeItem(at: tmpFreshIOS)
        }

        // 1. Existing Mac install (already had settings.json written 1 hour ago before upgrading to Sync)
        let macStore = PersistenceStore(baseDirectory: tmpMac)
        var legacyMacSettings = AppSettings()
        legacyMacSettings.showThinkingBlocks = false
        legacyMacSettings.statusPollIntervalSeconds = 12.0
        let customBot = BotConfig(kind: .custom, name: "Ops Bot", subtitle: "Infra", iconName: "bolt.fill", systemPrompt: "Fast")
        legacyMacSettings.bots.append(customBot)
        try macStore.saveSettings(legacyMacSettings)

        let oneHourAgo = Date().addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: oneHourAgo], ofItemAtPath: macStore.settingsURL.path)

        let macState = AppState(store: macStore, syncSecrets: InMemorySyncSecretStore(token: "tok"))
        let macRecords = try macState.buildLocalSyncRecords(encrypt: false)
        let macSettingsRecord = try #require(macRecords.first(where: { $0.kind == .settings }))
        #expect(abs(macSettingsRecord.updatedAt.timeIntervalSince(oneHourAgo)) < 2.0)

        // 2. Brand-new iPhone install configures ONLY workerBaseURL + deviceName + isEnabled + Bearer token
        let freshIOSState = AppState(
            store: PersistenceStore(baseDirectory: tmpFreshIOS),
            syncSecrets: InMemorySyncSecretStore()
        )
        let iosDeviceID = freshIOSState.settings.syncConfig.deviceID
        freshIOSState.settings.syncConfig.workerBaseURL = "https://emerald-sync.example.workers.dev"
        freshIOSState.settings.syncConfig.deviceName = "Ben's New iPhone"
        freshIOSState.settings.syncConfig.isEnabled = true
        freshIOSState.saveSettings()
        try freshIOSState.saveSyncToken("tok")

        // Fresh device MUST NOT emit a .settings record that would overwrite Mac's settings (even after relaunching!)
        let freshIOSRecords = try freshIOSState.buildLocalSyncRecords(encrypt: false)
        #expect(!freshIOSRecords.contains(where: { $0.kind == .settings }))
        #expect(freshIOSState.store.loadSyncMetadata().settingsUpdatedAt == nil)

        let relaunchedIOSState = AppState(
            store: PersistenceStore(baseDirectory: tmpFreshIOS),
            syncSecrets: InMemorySyncSecretStore(token: "tok")
        )
        let relaunchedRecords = try relaunchedIOSState.buildLocalSyncRecords(encrypt: false)
        #expect(!relaunchedRecords.contains(where: { $0.kind == .settings }))

        // 3. Fresh iPhone pulls Mac's 1-hour-older settings record and applies it cleanly while keeping local syncConfig
        let applied = try relaunchedIOSState.applyRemoteSyncRecords([macSettingsRecord])
        #expect(applied == 1)
        #expect(relaunchedIOSState.settings.showThinkingBlocks == false)
        #expect(relaunchedIOSState.settings.statusPollIntervalSeconds == 12.0)
        #expect(relaunchedIOSState.settings.bots.contains(where: { $0.id == customBot.id }))
        #expect(relaunchedIOSState.settings.syncConfig.deviceID == iosDeviceID)
        #expect(relaunchedIOSState.settings.syncConfig.deviceName == "Ben's New iPhone")
        #expect(relaunchedIOSState.settings.syncConfig.workerBaseURL == "https://emerald-sync.example.workers.dev")
        #expect(relaunchedIOSState.settings.syncConfig.isEnabled == true)
    }

    // MARK: - 5. End-to-End CloudflareSyncClient & AppState.syncNow() HTTP Contract Test

    @Test("CloudflareSyncClient and AppState.syncNow() follow the exact Worker REST contract")
    @MainActor
    func cloudflareSyncClientAndAppStateEndToEnd() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-http-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockSyncURLProtocol.requestHandler = nil
            try? FileManager.default.removeItem(at: tmp)
        }

        let remoteConv = Conversation(
            title: "Pulled From iPhone",
            updatedAt: Date().addingTimeInterval(30),
            messages: [ChatMessage(role: .user, content: "Hello from iOS!")]
        )
        let remoteConvJSON = try String(data: SyncDateCodec.makeEncoder().encode(remoteConv), encoding: .utf8)!
        let remoteRecord = SyncRecord(
            id: remoteConv.id.uuidString,
            kind: .conversation,
            updatedAt: remoteConv.updatedAt,
            deleted: false,
            deviceId: "iphone-device-1",
            payload: remoteConvJSON,
            encrypted: false
        )

        MockSyncURLProtocol.requestHandler = { request in
            let url = try #require(request.url)
            let path = url.path

            if path == "/v1/health" {
                let resp = SyncHealthResponse(ok: true, service: "emerald-sync", version: "1.0.0", serverTime: Date())
                let data = try SyncDateCodec.makeEncoder().encode(resp)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            // All /v1/sync/* routes require Bearer token
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer test-worker-secret" else {
                return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data("{\"error\":\"unauthorized\"}".utf8))
            }

            if path == "/v1/sync/status" {
                let resp = SyncStatusResponse(
                    ok: true,
                    deviceCount: 2,
                    entityCounts: ["settings": 1, "conversation": 3, "scheduled_task": 1, "scheduled_run": 0],
                    serverTime: Date()
                )
                let data = try SyncDateCodec.makeEncoder().encode(resp)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            if path == "/v1/sync/push" {
                let body = extractBodyData(from: request)
                let pushReq = try SyncDateCodec.makeDecoder().decode(SyncPushRequest.self, from: body)
                let resp = SyncPushResponse(
                    serverTime: Date(),
                    accepted: pushReq.changes.map(\.id),
                    conflicts: []
                )
                let data = try SyncDateCodec.makeEncoder().encode(resp)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            if path == "/v1/sync/pull" {
                let body = extractBodyData(from: request)
                _ = try SyncDateCodec.makeDecoder().decode(SyncPullRequest.self, from: body)
                let resp = SyncPullResponse(serverTime: Date(), changes: [remoteRecord])
                let data = try SyncDateCodec.makeEncoder().encode(resp)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let client = CloudflareSyncClient(session: makeMockSession())

        // Verify URL normalization & unauthenticated /v1/health
        #expect(CloudflareSyncClient.normalizeWorkerBaseURL("emerald-sync.example.workers.dev/v1/sync/status/") == "https://emerald-sync.example.workers.dev")
        let health = try await client.health(baseURL: "https://emerald-sync.example.workers.dev/")
        #expect(health.ok == true)
        #expect(health.service == "emerald-sync")

        // Verify 401 unauthorized handling
        await #expect(throws: SyncError.self) {
            _ = try await client.status(baseURL: "https://emerald-sync.example.workers.dev", bearerToken: "wrong-token")
        }

        // Verify AppState.testSyncConnection() & AppState.syncNow()
        let secrets = InMemorySyncSecretStore()
        let appState = AppState(
            store: PersistenceStore(baseDirectory: tmp),
            syncClient: client,
            syncSecrets: secrets
        )
        appState.settings.syncConfig.workerBaseURL = "https://emerald-sync.example.workers.dev/"
        try appState.saveSyncToken("test-worker-secret")
        #expect(appState.hasSyncToken == true)

        let connResult = await appState.testSyncConnection()
        let statusResp = try connResult.get()
        #expect(statusResp.ok == true)
        #expect(statusResp.deviceCount == 2)
        #expect(statusResp.count(for: .conversation) == 3)

        await appState.syncNow()
        if case .succeeded(_, let pushed, let pulled) = appState.syncStatus {
            #expect(pushed >= 1)
            #expect(pulled == 1)
        } else {
            Issue.record("Expected syncStatus .succeeded, got \(appState.syncStatus)")
        }
        #expect(appState.conversations.contains(where: { $0.id == remoteConv.id && $0.title == "Pulled From iPhone" }))
        #expect(appState.settings.syncConfig.lastSyncCursor != nil)
        #expect(appState.settings.syncConfig.lastSuccessfulSyncAt != nil)

        appState.clearSyncToken()
        #expect(appState.hasSyncToken == false)
    }

    // MARK: - 6. Memory Docs & Action Todos Sync + Tombstone Propagation

    @Test("MemoryDocument and AgentTodoItem sync via LWW and propagate deletion tombstones")
    @MainActor
    func memoryDocAndTodoItemSyncAndTombstones() throws {
        let tmpMac = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-agent-mac-\(UUID().uuidString)", isDirectory: true)
        let tmpIOS = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sync-agent-ios-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tmpMac)
            try? FileManager.default.removeItem(at: tmpIOS)
        }

        let macState = AppState(store: PersistenceStore(baseDirectory: tmpMac), syncSecrets: InMemorySyncSecretStore(token: "tok"))
        let iosState = AppState(store: PersistenceStore(baseDirectory: tmpIOS), syncSecrets: InMemorySyncSecretStore(token: "tok"))

        var standingOrders = macState.memoryDocument(botID: nil, kind: .standingOrders)
        standingOrders.markdown = "- Always quote exact GBP balances with two decimal places."
        macState.upsertMemoryDocument(standingOrders)

        let todo = AgentTodoItem(
            botID: BotConfig.bankingBotID,
            title: "Top up Monthly Bills pot by £120",
            notes: "Before Friday",
            priority: .high,
            isCompleted: false
        )
        macState.upsertTodo(todo)

        let macRecords = try macState.buildLocalSyncRecords(encrypt: false)
        #expect(macRecords.contains(where: { $0.kind == .memoryDoc && $0.id == standingOrders.id }))
        #expect(macRecords.contains(where: { $0.kind == .todoItem && $0.id == todo.id.uuidString }))

        let applied = try iosState.applyRemoteSyncRecords(macRecords)
        #expect(applied >= 2)
        #expect(iosState.memoryDocument(botID: nil, kind: .standingOrders).markdown.contains("GBP balances"))
        #expect(iosState.agentTodos.contains(where: { $0.id == todo.id && $0.priority == .high }))

        // Delete both on Mac with future tombstone timestamp and propagate to iOS
        let deleteTime = Date().addingTimeInterval(60)
        macState.deleteMemoryDocument(id: standingOrders.id)
        macState.deleteTodo(id: todo.id)
        macState.store.recordTombstone(id: standingOrders.id, kind: .memoryDoc, deletedAt: deleteTime)
        macState.store.recordTombstone(id: todo.id.uuidString, kind: .todoItem, deletedAt: deleteTime)

        let tombstones = try macState.buildLocalSyncRecords(encrypt: false).filter(\.deleted)
        let deletedApplied = try iosState.applyRemoteSyncRecords(tombstones)
        #expect(deletedApplied == 2)
        #expect(!iosState.memoryDocuments.contains(where: { $0.id == standingOrders.id }))
        #expect(!iosState.agentTodos.contains(where: { $0.id == todo.id }))
    }

    // MARK: - 7. RelayJob Client End-to-End Mocked HTTP Round-Trip

    @Test("CloudflareSyncClient RelayJob endpoints (enqueue, claim, progress, complete, fetch, list, cancel) match Worker contract")
    func relayJobClientMockedRoundTrip() async throws {
        defer { MockSyncURLProtocol.requestHandler = nil }

        let jobID = UUID()
        let convID = UUID()
        let botID = BotConfig.bankingBotID
        let now = Date()

        let baseJob = RelayJob(
            id: jobID,
            conversationId: convID,
            botId: botID,
            sourceDeviceId: "iphone-1",
            hostDeviceId: nil,
            status: .queued,
            prompt: "Am I short before payday?",
            encrypted: false,
            progressText: "",
            responseText: nil,
            errorMessage: nil,
            modelUsed: nil,
            toolCallCount: 0,
            createdAt: now,
            updatedAt: now
        )

        MockSyncURLProtocol.requestHandler = { request in
            let url = try #require(request.url)
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer relay-secret" else {
                return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
            }

            let enc = SyncDateCodec.makeEncoder()
            let dec = SyncDateCodec.makeDecoder()
            let body = extractBodyData(from: request)

            if url.path == "/v1/jobs/enqueue" && request.httpMethod == "POST" {
                let req = try dec.decode(RelayJobEnqueueRequest.self, from: body)
                #expect(req.conversationId == convID)
                #expect(req.botId == botID)
                let data = try enc.encode(RelayJobResponse(job: baseJob, serverTime: now))
                return (HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!, data)
            }

            if url.path == "/v1/jobs/claim" && request.httpMethod == "POST" {
                let req = try dec.decode(RelayJobClaimRequest.self, from: body)
                #expect(req.hostDeviceId == "mac-mini-1")
                var claimed = baseJob
                claimed.status = .claimed
                claimed.hostDeviceId = req.hostDeviceId
                claimed.claimedAt = now
                claimed.leaseExpiresAt = now.addingTimeInterval(Double(req.leaseSeconds))
                let data = try enc.encode(RelayJobsListResponse(jobs: [claimed], serverTime: now))
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            if url.path == "/v1/jobs/\(jobID.uuidString)/progress" && request.httpMethod == "POST" {
                let req = try dec.decode(RelayJobProgressRequest.self, from: body)
                var running = baseJob
                running.status = .running
                running.hostDeviceId = req.hostDeviceId
                running.progressText = req.progressText
                running.toolCallCount = req.toolCallCount ?? 0
                let data = try enc.encode(RelayJobResponse(job: running, serverTime: now))
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            if url.path == "/v1/jobs/\(jobID.uuidString)/complete" && request.httpMethod == "POST" {
                let req = try dec.decode(RelayJobCompleteRequest.self, from: body)
                var done = baseJob
                done.status = req.status
                done.hostDeviceId = req.hostDeviceId
                done.responseText = req.responseText
                done.modelUsed = req.modelUsed
                done.toolCallCount = req.toolCallCount ?? 0
                done.completedAt = now
                let data = try enc.encode(RelayJobResponse(job: done, serverTime: now))
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            if url.path == "/v1/jobs/\(jobID.uuidString)/cancel" && request.httpMethod == "POST" {
                let req = try dec.decode(RelayJobCancelRequest.self, from: body)
                #expect(req.deviceId == "iphone-1")
                var cancelled = baseJob
                cancelled.status = .cancelled
                let data = try enc.encode(RelayJobResponse(job: cancelled, serverTime: now))
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            if url.path == "/v1/jobs/\(jobID.uuidString)" && request.httpMethod == "GET" {
                var done = baseJob
                done.status = .completed
                done.responseText = "You are £120 ahead."
                let data = try enc.encode(RelayJobResponse(job: done, serverTime: now))
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            if url.path == "/v1/jobs" && request.httpMethod == "GET" {
                let data = try enc.encode(RelayJobsListResponse(jobs: [baseJob], serverTime: now))
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }

            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let client = CloudflareSyncClient(session: makeMockSession())
        let url = "https://emerald-sync.example.workers.dev"

        let enq = try await client.enqueueJob(
            baseURL: url,
            bearerToken: "relay-secret",
            id: jobID,
            conversationId: convID,
            botId: botID,
            sourceDeviceId: "iphone-1",
            prompt: "Am I short before payday?",
            encrypted: false
        )
        #expect(enq.job.status == .queued)

        let claimed = try await client.claimJobs(
            baseURL: url,
            bearerToken: "relay-secret",
            hostDeviceId: "mac-mini-1",
            maxJobs: 2,
            leaseSeconds: 120
        )
        #expect(claimed.jobs.count == 1)
        #expect(claimed.jobs[0].status == .claimed)

        let prog = try await client.updateJobProgress(
            baseURL: url,
            bearerToken: "relay-secret",
            jobId: jobID,
            hostDeviceId: "mac-mini-1",
            progressText: "Running get_pot_forecast...",
            toolCallCount: 1,
            leaseSeconds: 120
        )
        #expect(prog.job.status == .running)
        #expect(prog.job.toolCallCount == 1)

        let comp = try await client.completeJob(
            baseURL: url,
            bearerToken: "relay-secret",
            jobId: jobID,
            hostDeviceId: "mac-mini-1",
            status: .completed,
            responseText: "You are £120 ahead.",
            errorMessage: nil,
            modelUsed: "minillm-m4",
            toolCallCount: 1,
            encrypted: false
        )
        #expect(comp.job.status == .completed)
        #expect(comp.job.responseText == "You are £120 ahead.")

        let fetched = try await client.fetchJob(baseURL: url, bearerToken: "relay-secret", jobId: jobID)
        #expect(fetched.job.status == .completed)

        let listed = try await client.listJobs(baseURL: url, bearerToken: "relay-secret", status: .queued, limit: 10)
        #expect(listed.jobs.count == 1)

        let cancelled = try await client.cancelJob(baseURL: url, bearerToken: "relay-secret", jobId: jobID, deviceId: "iphone-1")
        #expect(cancelled.job.status == .cancelled)
    }
}
