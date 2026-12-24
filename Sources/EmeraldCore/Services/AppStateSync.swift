import Foundation
import EmeraldAgent
import EmeraldLLM
import EmeraldScheduler
import EmeraldSync

// MARK: - Sync Secret Store Abstraction (Keychain by default, injectable for tests)

public protocol SyncSecretStore: Sendable {
    func saveBearerToken(_ token: String) throws
    func readBearerToken() -> String?
    func deleteBearerToken()
    func maskedBearerTokenPreview() -> String?

    func saveEncryptionPassphrase(_ passphrase: String) throws
    func readEncryptionPassphrase() -> String?
    func deleteEncryptionPassphrase()
    func maskedEncryptionPassphrasePreview() -> String?
}

public struct KeychainSyncSecretStore: SyncSecretStore, Sendable {
    public init() {}

    public func saveBearerToken(_ token: String) throws {
        try KeychainStore.saveSecret(token, account: KeychainStore.syncBearerTokenAccount)
    }

    public func readBearerToken() -> String? {
        KeychainStore.readSecret(account: KeychainStore.syncBearerTokenAccount)
    }

    public func deleteBearerToken() {
        KeychainStore.deleteSecret(account: KeychainStore.syncBearerTokenAccount)
    }

    public func maskedBearerTokenPreview() -> String? {
        KeychainStore.maskedPreview(account: KeychainStore.syncBearerTokenAccount)
    }

    public func saveEncryptionPassphrase(_ passphrase: String) throws {
        try KeychainStore.saveSecret(passphrase, account: KeychainStore.syncEncryptionPassphraseAccount)
    }

    public func readEncryptionPassphrase() -> String? {
        KeychainStore.readSecret(account: KeychainStore.syncEncryptionPassphraseAccount)
    }

    public func deleteEncryptionPassphrase() {
        KeychainStore.deleteSecret(account: KeychainStore.syncEncryptionPassphraseAccount)
    }

    public func maskedEncryptionPassphrasePreview() -> String? {
        KeychainStore.maskedPreview(account: KeychainStore.syncEncryptionPassphraseAccount)
    }
}

public final class InMemorySyncSecretStore: SyncSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    private var passphrase: String?

    public init(token: String? = nil, passphrase: String? = nil) {
        self.token = token
        self.passphrase = passphrase
    }

    public func saveBearerToken(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock { self.token = trimmed.isEmpty ? nil : trimmed }
    }

    public func readBearerToken() -> String? {
        lock.withLock { token }
    }

    public func deleteBearerToken() {
        lock.withLock { token = nil }
    }

    public func maskedBearerTokenPreview() -> String? {
        guard let secret = readBearerToken() else { return nil }
        return "••••••••••••\(secret.suffix(4))"
    }

    public func saveEncryptionPassphrase(_ passphrase: String) throws {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock { self.passphrase = trimmed.isEmpty ? nil : trimmed }
    }

    public func readEncryptionPassphrase() -> String? {
        lock.withLock { passphrase }
    }

    public func deleteEncryptionPassphrase() {
        lock.withLock { passphrase = nil }
    }

    public func maskedEncryptionPassphrasePreview() -> String? {
        guard let secret = readEncryptionPassphrase() else { return nil }
        return "••••••••••••\(secret.suffix(4))"
    }
}

// MARK: - AppState Cloudflare Sync Engine

extension AppState {

    // MARK: - Keychain Secret Management

    public func saveSyncToken(_ token: String) throws {
        try syncSecrets.saveBearerToken(token)
        refreshSyncSecretFlags()
    }

    public func clearSyncToken() {
        syncSecrets.deleteBearerToken()
        refreshSyncSecretFlags()
    }

    public func syncTokenMaskedPreview() -> String? {
        syncSecrets.maskedBearerTokenPreview()
    }

    public func saveSyncPassphrase(_ passphrase: String) throws {
        try syncSecrets.saveEncryptionPassphrase(passphrase)
        refreshSyncSecretFlags()
    }

    public func clearSyncPassphrase() {
        syncSecrets.deleteEncryptionPassphrase()
        refreshSyncSecretFlags()
    }

    public func syncPassphraseMaskedPreview() -> String? {
        syncSecrets.maskedEncryptionPassphrasePreview()
    }

    private func refreshSyncSecretFlags() {
        setSyncSecretFlags(
            hasToken: syncSecrets.readBearerToken() != nil,
            hasPassphrase: syncSecrets.readEncryptionPassphrase() != nil
        )
    }

    // MARK: - Connection Test

    public func testSyncConnection() async -> Result<SyncStatusResponse, Error> {
        let baseURL = settings.syncConfig.normalizedWorkerBaseURL
        guard !baseURL.isEmpty else {
            return .failure(SyncError.invalidWorkerURL(settings.syncConfig.workerBaseURL))
        }
        guard let token = syncSecrets.readBearerToken(), !token.isEmpty else {
            return .failure(SyncError.missingBearerToken)
        }
        do {
            let status = try await syncClient.status(baseURL: baseURL, bearerToken: token)
            return .success(status)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Background & Debounced Auto-Sync

    public func startAutoSyncLoop() {
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            // Allow initial app startup & model discovery to settle first
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if self.settings.syncConfig.isEnabled,
                   !self.settings.syncConfig.normalizedWorkerBaseURL.isEmpty,
                   self.hasSyncToken {
                    await self.syncNow()
                }
                let interval = max(15.0, self.settings.syncConfig.autoSyncIntervalSeconds)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    internal func scheduleDebouncedSync() {
        guard settings.syncConfig.isEnabled,
              !settings.syncConfig.normalizedWorkerBaseURL.isEmpty,
              hasSyncToken,
              !isApplyingRemoteSync else {
            return
        }
        debouncedSyncTask?.cancel()
        debouncedSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.settings.syncConfig.isEnabled {
                await self.syncNow()
            }
        }
    }

    // MARK: - Full Push + Pull + LWW Merge Cycle

    public func syncNow() async {
        guard !syncStatus.isSyncing else { return }

        let baseURL = settings.syncConfig.normalizedWorkerBaseURL
        guard !baseURL.isEmpty else {
            setSyncStatus(.failed(SyncError.invalidWorkerURL(settings.syncConfig.workerBaseURL).localizedDescription))
            return
        }
        guard let token = syncSecrets.readBearerToken(), !token.isEmpty else {
            setSyncStatus(.failed(SyncError.missingBearerToken.localizedDescription))
            return
        }

        let passphrase = syncSecrets.readEncryptionPassphrase()
        if settings.syncConfig.encryptPayloads && (passphrase == nil || passphrase?.isEmpty == true) {
            setSyncStatus(.failed(SyncError.missingPassphrase.localizedDescription))
            return
        }

        setSyncStatus(.syncing)
        let deviceId = settings.syncConfig.deviceID.uuidString
        let syncStartedAt = Date()
        let previousCursor = settings.syncConfig.lastSyncCursor
        var metadata = store.loadSyncMetadata()

        do {
            // 1. Gather local records modified since lastLocalPushAt (or all on first sync)
            let localChanges = try buildLocalSyncRecords(
                since: metadata.lastLocalPushAt,
                metadata: metadata,
                encrypt: settings.syncConfig.encryptPayloads,
                passphrase: passphrase
            )

            // 2. Push local changes if any
            var pushedCount = 0
            var conflictRecords: [SyncRecord] = []
            var latestServerTime: Date?

            if !localChanges.isEmpty {
                let pushResp = try await syncClient.push(
                    baseURL: baseURL,
                    bearerToken: token,
                    deviceId: deviceId,
                    changes: localChanges
                )
                pushedCount = pushResp.accepted.count
                conflictRecords = pushResp.conflicts
                latestServerTime = pushResp.serverTime
            }

            // 3. Pull remote changes since server cursor
            let pullResp = try await syncClient.pull(
                baseURL: baseURL,
                bearerToken: token,
                since: previousCursor,
                deviceId: deviceId
            )
            if let existingServerTime = latestServerTime {
                latestServerTime = max(existingServerTime, pullResp.serverTime)
            } else {
                latestServerTime = pullResp.serverTime
            }

            // 4. LWW merge push conflicts + pulled remote records
            let combinedRemote = conflictRecords + pullResp.changes
            let pulledCount = try applyRemoteSyncRecords(combinedRemote, passphrase: passphrase)

            // 5. Persist sync cursor & local push watermark without triggering re-sync
            metadata = store.loadSyncMetadata()
            metadata.lastLocalPushAt = syncStartedAt
            try? store.saveSyncMetadata(metadata)

            let completedAt = Date()
            isApplyingRemoteSync = true
            settings.syncConfig.lastSyncCursor = latestServerTime ?? completedAt
            settings.syncConfig.lastSuccessfulSyncAt = completedAt
            try? store.saveSettings(settings)
            lastSavedSettingsSnapshot = SyncedSettingsSnapshot(from: settings)
            isApplyingRemoteSync = false

            setSyncStatus(.succeeded(completedAt, pushed: pushedCount, pulled: pulledCount))
        } catch {
            isApplyingRemoteSync = false
            setSyncStatus(.failed(error.localizedDescription))
        }
    }

    // MARK: - Record Serialization (Strictly Secret-Free)

    public func buildLocalSyncRecords(
        since lastLocalPushAt: Date? = nil,
        metadata: SyncLocalMetadata? = nil,
        encrypt: Bool? = nil,
        passphrase: String? = nil
    ) throws -> [SyncRecord] {
        let meta = metadata ?? store.loadSyncMetadata()
        let shouldEncrypt = encrypt ?? settings.syncConfig.encryptPayloads
        let resolvedPassphrase = passphrase ?? syncSecrets.readEncryptionPassphrase()
        if shouldEncrypt, (resolvedPassphrase == nil || resolvedPassphrase?.isEmpty == true) {
            throw SyncError.missingPassphrase
        }

        let deviceId = settings.syncConfig.deviceID.uuidString
        let threshold = lastLocalPushAt?.addingTimeInterval(-1.0)
        let encoder = SyncDateCodec.makeEncoder()

        func shouldInclude(_ updatedAt: Date) -> Bool {
            guard let threshold else { return true }
            return updatedAt >= threshold
        }

        func encodePayload<T: Encodable>(_ value: T) throws -> (payload: String, encrypted: Bool) {
            let data = try encoder.encode(value)
            guard let json = String(data: data, encoding: .utf8) else {
                throw SyncError.encodingErrorPayload
            }
            if shouldEncrypt, let secret = resolvedPassphrase {
                do {
                    let cipher = try SyncCrypto.encrypt(json, passphrase: secret)
                    return (cipher, true)
                } catch {
                    throw SyncError.encryptionError(error.localizedDescription)
                }
            }
            return (json, false)
        }

        var records: [SyncRecord] = []

        // 1. Global Settings (strictly sanitized — no API keys, no Keychain secrets, no device-local syncConfig)
        // Only emitted when local settings have actually been saved/modified so fresh installs never clobber cloud settings.
        if let settingsUpdatedAt = meta.settingsUpdatedAt, shouldInclude(settingsUpdatedAt) {
            let snapshot = SyncedSettingsSnapshot(from: settings)
            let encoded = try encodePayload(snapshot)
            records.append(SyncRecord(
                id: "global",
                kind: .settings,
                updatedAt: settingsUpdatedAt,
                deleted: false,
                deviceId: deviceId,
                payload: encoded.payload,
                encrypted: encoded.encrypted
            ))
        }

        // 2. Conversations
        for conv in conversations where shouldInclude(conv.updatedAt) {
            let encoded = try encodePayload(conv)
            records.append(SyncRecord(
                id: conv.id.uuidString,
                kind: .conversation,
                updatedAt: conv.updatedAt,
                deleted: false,
                deviceId: deviceId,
                payload: encoded.payload,
                encrypted: encoded.encrypted
            ))
        }

        // 3. Scheduled Tasks
        for task in scheduledTasks {
            let taskUpdatedAt = effectiveScheduledTaskUpdatedAt(task, metadata: meta)
            guard shouldInclude(taskUpdatedAt) else { continue }
            let encoded = try encodePayload(task)
            records.append(SyncRecord(
                id: task.id.uuidString,
                kind: .scheduledTask,
                updatedAt: taskUpdatedAt,
                deleted: false,
                deviceId: deviceId,
                payload: encoded.payload,
                encrypted: encoded.encrypted
            ))
        }

        // 4. Scheduled Runs
        for run in scheduledTaskRuns {
            let runUpdatedAt = run.finishedAt ?? run.startedAt
            guard shouldInclude(runUpdatedAt) else { continue }
            let encoded = try encodePayload(run)
            records.append(SyncRecord(
                id: run.id.uuidString,
                kind: .scheduledRun,
                updatedAt: runUpdatedAt,
                deleted: false,
                deviceId: deviceId,
                payload: encoded.payload,
                encrypted: encoded.encrypted
            ))
        }

        // 5. Memory Documents (.memory_doc)
        for doc in memoryDocuments where shouldInclude(doc.updatedAt) {
            let encoded = try encodePayload(doc)
            records.append(SyncRecord(
                id: doc.id,
                kind: .memoryDoc,
                updatedAt: doc.updatedAt,
                deleted: false,
                deviceId: deviceId,
                payload: encoded.payload,
                encrypted: encoded.encrypted
            ))
        }

        // 6. Agent Todos (.todo_item)
        for todo in agentTodos where shouldInclude(todo.updatedAt) {
            let encoded = try encodePayload(todo)
            records.append(SyncRecord(
                id: todo.id.uuidString,
                kind: .todoItem,
                updatedAt: todo.updatedAt,
                deleted: false,
                deviceId: deviceId,
                payload: encoded.payload,
                encrypted: encoded.encrypted
            ))
        }

        // 7. Deletion Tombstones
        for tombstone in meta.tombstones where shouldInclude(tombstone.deletedAt) {
            records.append(SyncRecord(
                id: tombstone.id,
                kind: tombstone.kind,
                updatedAt: tombstone.deletedAt,
                deleted: true,
                deviceId: deviceId,
                payload: "",
                encrypted: false
            ))
        }

        return records
    }

    // MARK: - LWW Remote Record Merge

    @discardableResult
    public func applyRemoteSyncRecords(
        _ records: [SyncRecord],
        passphrase: String? = nil
    ) throws -> Int {
        guard !records.isEmpty else { return 0 }

        let resolvedPassphrase = passphrase ?? syncSecrets.readEncryptionPassphrase()
        let decoder = SyncDateCodec.makeDecoder()
        var metadata = store.loadSyncMetadata()

        var appliedCount = 0
        var settingsChanged = false
        var conversationsChanged = false
        var tasksChanged = false
        var runsChanged = false
        var memoryChanged = false
        var todosChanged = false

        isApplyingRemoteSync = true
        defer { isApplyingRemoteSync = false }

        // Deduplicate by (kind, id), keeping the newest updatedAt if present in both conflicts & pull
        var latestByKey: [String: SyncRecord] = [:]
        for record in records {
            let key = "\(record.kind.rawValue)::\(record.id)"
            if let existing = latestByKey[key] {
                if record.updatedAt >= existing.updatedAt {
                    latestByKey[key] = record
                }
            } else {
                latestByKey[key] = record
            }
        }

        let orderedRecords = latestByKey.values.sorted { $0.updatedAt < $1.updatedAt }

        func decodePayloadString(for record: SyncRecord) throws -> String {
            if record.encrypted {
                guard let secret = resolvedPassphrase, !secret.isEmpty else {
                    throw SyncError.missingPassphrase
                }
                do {
                    return try SyncCrypto.decrypt(record.payload, passphrase: secret)
                } catch {
                    throw SyncError.encryptionError(error.localizedDescription)
                }
            }
            return record.payload
        }

        for record in orderedRecords {
            switch record.kind {
            case .settings:
                guard !record.deleted else { continue }
                guard record.updatedAt > (metadata.settingsUpdatedAt ?? .distantPast) else { continue }
                let jsonStr = try decodePayloadString(for: record)
                guard let data = jsonStr.data(using: .utf8) else { continue }
                let snapshot = try decoder.decode(SyncedSettingsSnapshot.self, from: data)
                settings.applySyncedSnapshot(snapshot)
                metadata.settingsUpdatedAt = record.updatedAt
                settingsChanged = true
                appliedCount += 1

            case .conversation:
                guard let convID = UUID(uuidString: record.id) else { continue }
                let existingIdx = conversations.firstIndex(where: { $0.id == convID })
                let existingConvDate = existingIdx.map { conversations[$0].updatedAt } ?? .distantPast
                let existingTombDate = metadata.tombstones
                    .first(where: { $0.id == record.id && $0.kind == .conversation })?.deletedAt ?? .distantPast
                let localWatermark = max(existingConvDate, existingTombDate)

                guard record.updatedAt > localWatermark else { continue }

                if record.deleted {
                    if let idx = existingIdx {
                        conversations.remove(at: idx)
                        conversationsChanged = true
                    }
                    store.deleteConversation(id: convID)
                    upsertTombstone(&metadata, id: record.id, kind: .conversation, deletedAt: record.updatedAt)
                    appliedCount += 1
                } else {
                    let jsonStr = try decodePayloadString(for: record)
                    guard let data = jsonStr.data(using: .utf8) else { continue }
                    let remoteConv = try decoder.decode(Conversation.self, from: data)
                    if let idx = existingIdx {
                        conversations[idx] = remoteConv
                    } else {
                        conversations.append(remoteConv)
                    }
                    try? store.saveConversation(remoteConv)
                    metadata.tombstones.removeAll { $0.id == record.id && $0.kind == .conversation }
                    conversationsChanged = true
                    appliedCount += 1
                }

            case .scheduledTask:
                guard let taskID = UUID(uuidString: record.id) else { continue }
                let existingIdx = scheduledTasks.firstIndex(where: { $0.id == taskID })
                let existingTaskDate = existingIdx.map { effectiveScheduledTaskUpdatedAt(scheduledTasks[$0], metadata: metadata) } ?? .distantPast
                let existingTombDate = metadata.tombstones
                    .first(where: { $0.id == record.id && $0.kind == .scheduledTask })?.deletedAt ?? .distantPast
                let localWatermark = max(existingTaskDate, existingTombDate)

                guard record.updatedAt > localWatermark else { continue }

                if record.deleted {
                    if let idx = existingIdx {
                        scheduledTasks.remove(at: idx)
                        tasksChanged = true
                    }
                    metadata.taskUpdatedAtByID.removeValue(forKey: record.id)
                    upsertTombstone(&metadata, id: record.id, kind: .scheduledTask, deletedAt: record.updatedAt)
                    appliedCount += 1
                } else {
                    let jsonStr = try decodePayloadString(for: record)
                    guard let data = jsonStr.data(using: .utf8) else { continue }
                    let remoteTask = try decoder.decode(ScheduledTask.self, from: data)
                    if let idx = existingIdx {
                        scheduledTasks[idx] = remoteTask
                    } else {
                        scheduledTasks.append(remoteTask)
                    }
                    metadata.taskUpdatedAtByID[record.id] = record.updatedAt
                    metadata.tombstones.removeAll { $0.id == record.id && $0.kind == .scheduledTask }
                    tasksChanged = true
                    appliedCount += 1
                }

            case .scheduledRun:
                guard let runID = UUID(uuidString: record.id) else { continue }
                let existingIdx = scheduledTaskRuns.firstIndex(where: { $0.id == runID })
                let existingRunDate = existingIdx.map { scheduledTaskRuns[$0].finishedAt ?? scheduledTaskRuns[$0].startedAt } ?? .distantPast
                let existingTombDate = metadata.tombstones
                    .first(where: { $0.id == record.id && $0.kind == .scheduledRun })?.deletedAt ?? .distantPast
                let localWatermark = max(existingRunDate, existingTombDate)

                guard record.updatedAt > localWatermark else { continue }

                if record.deleted {
                    if let idx = existingIdx {
                        scheduledTaskRuns.remove(at: idx)
                        runsChanged = true
                    }
                    upsertTombstone(&metadata, id: record.id, kind: .scheduledRun, deletedAt: record.updatedAt)
                    appliedCount += 1
                } else {
                    let jsonStr = try decodePayloadString(for: record)
                    guard let data = jsonStr.data(using: .utf8) else { continue }
                    let remoteRun = try decoder.decode(ScheduledTaskRun.self, from: data)
                    if let idx = existingIdx {
                        scheduledTaskRuns[idx] = remoteRun
                    } else {
                        scheduledTaskRuns.append(remoteRun)
                    }
                    metadata.tombstones.removeAll { $0.id == record.id && $0.kind == .scheduledRun }
                    runsChanged = true
                    appliedCount += 1
                }

            case .memoryDoc:
                let existingIdx = memoryDocuments.firstIndex(where: { $0.id == record.id })
                let existingDocDate = existingIdx.map { memoryDocuments[$0].updatedAt } ?? .distantPast
                let existingTombDate = metadata.tombstones
                    .first(where: { $0.id == record.id && $0.kind == .memoryDoc })?.deletedAt ?? .distantPast
                let localWatermark = max(existingDocDate, existingTombDate)

                guard record.updatedAt > localWatermark else { continue }

                if record.deleted {
                    if let idx = existingIdx {
                        memoryDocuments.remove(at: idx)
                        memoryChanged = true
                    }
                    memoryStore.deleteDocument(id: record.id)
                    upsertTombstone(&metadata, id: record.id, kind: .memoryDoc, deletedAt: record.updatedAt)
                    appliedCount += 1
                } else {
                    let jsonStr = try decodePayloadString(for: record)
                    guard let data = jsonStr.data(using: .utf8) else { continue }
                    let remoteDoc = try decoder.decode(MemoryDocument.self, from: data)
                    if let idx = existingIdx {
                        memoryDocuments[idx] = remoteDoc
                    } else {
                        memoryDocuments.append(remoteDoc)
                    }
                    try? memoryStore.saveDocument(remoteDoc)
                    metadata.tombstones.removeAll { $0.id == record.id && $0.kind == .memoryDoc }
                    memoryChanged = true
                    appliedCount += 1
                }

            case .todoItem:
                guard let todoID = UUID(uuidString: record.id) else { continue }
                let existingIdx = agentTodos.firstIndex(where: { $0.id == todoID })
                let existingTodoDate = existingIdx.map { agentTodos[$0].updatedAt } ?? .distantPast
                let existingTombDate = metadata.tombstones
                    .first(where: { $0.id == record.id && $0.kind == .todoItem })?.deletedAt ?? .distantPast
                let localWatermark = max(existingTodoDate, existingTombDate)

                guard record.updatedAt > localWatermark else { continue }

                if record.deleted {
                    if let idx = existingIdx {
                        agentTodos.remove(at: idx)
                        todosChanged = true
                    }
                    upsertTombstone(&metadata, id: record.id, kind: .todoItem, deletedAt: record.updatedAt)
                    appliedCount += 1
                } else {
                    let jsonStr = try decodePayloadString(for: record)
                    guard let data = jsonStr.data(using: .utf8) else { continue }
                    let remoteTodo = try decoder.decode(AgentTodoItem.self, from: data)
                    if let idx = existingIdx {
                        agentTodos[idx] = remoteTodo
                    } else {
                        agentTodos.append(remoteTodo)
                    }
                    metadata.tombstones.removeAll { $0.id == record.id && $0.kind == .todoItem }
                    todosChanged = true
                    appliedCount += 1
                }
            }
        }

        if settingsChanged {
            try? store.saveSettings(settings)
            lastSavedSettingsSnapshot = SyncedSettingsSnapshot(from: settings)
            refreshKeychainTokenFlags()
        }

        if conversationsChanged {
            conversations.sort { $0.updatedAt > $1.updatedAt }
            if let selID = selectedConversationID,
               !conversations.contains(where: { $0.id == selID }) {
                selectedConversationID = conversationsForBot(activeBot).first?.id
            }
            if selectedConversationID == nil {
                selectedConversationID = conversationsForBot(activeBot).first?.id
            }
        }

        if tasksChanged {
            try? schedulerStore.saveTasks(scheduledTasks)
        }

        if runsChanged {
            scheduledTaskRuns.sort { $0.startedAt > $1.startedAt }
            try? schedulerStore.saveRunHistory(scheduledTaskRuns)
        }

        if memoryChanged {
            memoryDocuments.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }

        if todosChanged {
            agentTodos.sort { lhs, rhs in
                if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
                return lhs.updatedAt > rhs.updatedAt
            }
            try? todoStore.saveTodos(agentTodos)
        }

        if appliedCount > 0 {
            try? store.saveSyncMetadata(metadata)
        }

        return appliedCount
    }

    private func effectiveScheduledTaskUpdatedAt(_ task: ScheduledTask, metadata: SyncLocalMetadata) -> Date {
        let tracked = metadata.taskUpdatedAtByID[task.id.uuidString] ?? .distantPast
        let lastRun = task.lastRunAt ?? .distantPast
        return max(task.createdAt, max(lastRun, tracked))
    }

    private func upsertTombstone(
        _ metadata: inout SyncLocalMetadata,
        id: String,
        kind: SyncEntityKind,
        deletedAt: Date
    ) {
        if let idx = metadata.tombstones.firstIndex(where: { $0.id == id && $0.kind == kind }) {
            if deletedAt >= metadata.tombstones[idx].deletedAt {
                metadata.tombstones[idx].deletedAt = deletedAt
            }
        } else {
            metadata.tombstones.append(SyncTombstone(id: id, kind: kind, deletedAt: deletedAt))
        }
    }
}

private extension SyncError {
    static var encodingErrorPayload: SyncError {
        .decodingError("Failed to encode sync payload as UTF-8.")
    }
}
