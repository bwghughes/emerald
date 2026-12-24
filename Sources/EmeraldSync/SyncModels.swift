import Foundation

// MARK: - Sync Entity Kinds

public enum SyncEntityKind: String, Codable, CaseIterable, Hashable, Sendable {
    case settings = "settings"
    case conversation = "conversation"
    case scheduledTask = "scheduled_task"
    case scheduledRun = "scheduled_run"
    case memoryDoc = "memory_doc"
    case todoItem = "todo_item"
}

// MARK: - Host Relay Mode

public enum HostRelayMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case off
    case macMiniHost
    case remoteClient

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off (Direct Local/Cloud)"
        case .macMiniHost: return "Mac mini Host (Execute iPhone Jobs)"
        case .remoteClient: return "Remote Client (Send to Mac mini)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .off: return "Off"
        case .macMiniHost: return "Mac mini Host"
        case .remoteClient: return "Mac mini Relay"
        }
    }
}

// MARK: - Sync Record (Wire DTO)

public struct SyncRecord: Codable, Hashable, Sendable {
    public var id: String
    public var kind: SyncEntityKind
    public var updatedAt: Date
    public var deleted: Bool
    public var deviceId: String
    public var payload: String
    public var encrypted: Bool

    public init(
        id: String,
        kind: SyncEntityKind,
        updatedAt: Date,
        deleted: Bool = false,
        deviceId: String,
        payload: String,
        encrypted: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.deviceId = deviceId
        self.payload = payload
        self.encrypted = encrypted
    }
}

// MARK: - Sync Tombstone

public struct SyncTombstone: Codable, Hashable, Sendable {
    public var id: String
    public var kind: SyncEntityKind
    public var deletedAt: Date

    public init(id: String, kind: SyncEntityKind, deletedAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.deletedAt = deletedAt
    }
}

// MARK: - Sync Configuration

public struct SyncConfiguration: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var workerBaseURL: String
    public var deviceID: UUID
    public var deviceName: String
    public var autoSyncIntervalSeconds: Double
    public var encryptPayloads: Bool
    public var lastSyncCursor: Date?
    public var lastSuccessfulSyncAt: Date?
    public var hostRelayMode: HostRelayMode
    public var relayPollIntervalSeconds: Double

    public init(
        isEnabled: Bool = false,
        workerBaseURL: String = "",
        deviceID: UUID = UUID(),
        deviceName: String = SyncConfiguration.defaultDeviceName(),
        autoSyncIntervalSeconds: Double = 60,
        encryptPayloads: Bool = false,
        lastSyncCursor: Date? = nil,
        lastSuccessfulSyncAt: Date? = nil,
        hostRelayMode: HostRelayMode = .off,
        relayPollIntervalSeconds: Double = 3.0
    ) {
        self.isEnabled = isEnabled
        self.workerBaseURL = workerBaseURL
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.autoSyncIntervalSeconds = max(15, autoSyncIntervalSeconds)
        self.encryptPayloads = encryptPayloads
        self.lastSyncCursor = lastSyncCursor
        self.lastSuccessfulSyncAt = lastSuccessfulSyncAt
        self.hostRelayMode = hostRelayMode
        self.relayPollIntervalSeconds = max(1.0, relayPollIntervalSeconds)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.workerBaseURL = try c.decodeIfPresent(String.self, forKey: .workerBaseURL) ?? ""
        self.deviceID = try c.decodeIfPresent(UUID.self, forKey: .deviceID) ?? UUID()
        self.deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? SyncConfiguration.defaultDeviceName()
        let interval = try c.decodeIfPresent(Double.self, forKey: .autoSyncIntervalSeconds) ?? 60
        self.autoSyncIntervalSeconds = max(15, interval)
        self.encryptPayloads = try c.decodeIfPresent(Bool.self, forKey: .encryptPayloads) ?? false
        self.lastSyncCursor = try c.decodeIfPresent(Date.self, forKey: .lastSyncCursor)
        self.lastSuccessfulSyncAt = try c.decodeIfPresent(Date.self, forKey: .lastSuccessfulSyncAt)
        self.hostRelayMode = try c.decodeIfPresent(HostRelayMode.self, forKey: .hostRelayMode) ?? .off
        let relayInterval = try c.decodeIfPresent(Double.self, forKey: .relayPollIntervalSeconds) ?? 3.0
        self.relayPollIntervalSeconds = max(1.0, relayInterval)
    }

    public var normalizedWorkerBaseURL: String {
        CloudflareSyncClient.normalizeWorkerBaseURL(workerBaseURL)
    }

    public static func defaultDeviceName() -> String {
        #if os(macOS)
        if let localized = Host.current().localizedName, !localized.isEmpty {
            return localized
        }
        return "Emerald Mac"
        #elseif os(iOS)
        let host = ProcessInfo.processInfo.hostName
        if !host.isEmpty && host != "localhost" {
            return host.replacingOccurrences(of: ".local", with: "")
        }
        return "Emerald iOS"
        #else
        return "Emerald Device"
        #endif
    }
}

// MARK: - REST Request & Response Models

public struct SyncHealthResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var service: String
    public var version: String
    public var serverTime: Date

    public init(ok: Bool, service: String, version: String, serverTime: Date) {
        self.ok = ok
        self.service = service
        self.version = version
        self.serverTime = serverTime
    }
}

public struct SyncStatusResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var deviceCount: Int
    public var entityCounts: [String: Int]
    public var serverTime: Date
    public var queuedJobCount: Int?

    public init(
        ok: Bool,
        deviceCount: Int,
        entityCounts: [String: Int],
        serverTime: Date,
        queuedJobCount: Int? = nil
    ) {
        self.ok = ok
        self.deviceCount = deviceCount
        self.entityCounts = entityCounts
        self.serverTime = serverTime
        self.queuedJobCount = queuedJobCount
    }

    public func count(for kind: SyncEntityKind) -> Int {
        entityCounts[kind.rawValue] ?? 0
    }

    public var totalEntities: Int {
        entityCounts.values.reduce(0, +)
    }
}

// MARK: - Event Inbox / Outbox Relay Queue Models

public enum RelayJobStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case queued
    case claimed
    case running
    case completed
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled:
            return true
        case .queued, .claimed, .running:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .queued: return "Queued"
        case .claimed: return "Claimed"
        case .running: return "Running"
        case .completed: return "Completed"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }
}

public struct RelayJob: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var conversationId: UUID
    public var botId: UUID
    public var sourceDeviceId: String
    public var hostDeviceId: String?
    public var status: RelayJobStatus
    public var prompt: String
    public var encrypted: Bool
    public var progressText: String
    public var responseText: String?
    public var errorMessage: String?
    public var modelUsed: String?
    public var toolCallCount: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var claimedAt: Date?
    public var leaseExpiresAt: Date?
    public var completedAt: Date?

    public init(
        id: UUID,
        conversationId: UUID,
        botId: UUID,
        sourceDeviceId: String,
        hostDeviceId: String? = nil,
        status: RelayJobStatus,
        prompt: String,
        encrypted: Bool = false,
        progressText: String = "",
        responseText: String? = nil,
        errorMessage: String? = nil,
        modelUsed: String? = nil,
        toolCallCount: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        claimedAt: Date? = nil,
        leaseExpiresAt: Date? = nil,
        completedAt: Date? = nil
    ) {
        self.id = id
        self.conversationId = conversationId
        self.botId = botId
        self.sourceDeviceId = sourceDeviceId
        self.hostDeviceId = hostDeviceId
        self.status = status
        self.prompt = prompt
        self.encrypted = encrypted
        self.progressText = progressText
        self.responseText = responseText
        self.errorMessage = errorMessage
        self.modelUsed = modelUsed
        self.toolCallCount = toolCallCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.claimedAt = claimedAt
        self.leaseExpiresAt = leaseExpiresAt
        self.completedAt = completedAt
    }
}

public struct RelayJobEnqueueRequest: Codable, Hashable, Sendable {
    public var id: UUID?
    public var conversationId: UUID
    public var botId: UUID
    public var sourceDeviceId: String
    public var prompt: String
    public var encrypted: Bool

    public init(
        id: UUID? = nil,
        conversationId: UUID,
        botId: UUID,
        sourceDeviceId: String,
        prompt: String,
        encrypted: Bool = false
    ) {
        self.id = id
        self.conversationId = conversationId
        self.botId = botId
        self.sourceDeviceId = sourceDeviceId
        self.prompt = prompt
        self.encrypted = encrypted
    }
}

public struct RelayJobClaimRequest: Codable, Hashable, Sendable {
    public var hostDeviceId: String
    public var maxJobs: Int
    public var leaseSeconds: Int

    public init(hostDeviceId: String, maxJobs: Int = 1, leaseSeconds: Int = 120) {
        self.hostDeviceId = hostDeviceId
        self.maxJobs = min(max(1, maxJobs), 5)
        self.leaseSeconds = max(15, leaseSeconds)
    }
}

public struct RelayJobProgressRequest: Codable, Hashable, Sendable {
    public var hostDeviceId: String
    public var progressText: String
    public var toolCallCount: Int?
    public var leaseSeconds: Int?

    public init(
        hostDeviceId: String,
        progressText: String,
        toolCallCount: Int? = nil,
        leaseSeconds: Int? = nil
    ) {
        self.hostDeviceId = hostDeviceId
        self.progressText = progressText
        self.toolCallCount = toolCallCount
        self.leaseSeconds = leaseSeconds
    }
}

public struct RelayJobCompleteRequest: Codable, Hashable, Sendable {
    public var hostDeviceId: String
    public var status: RelayJobStatus
    public var responseText: String?
    public var errorMessage: String?
    public var modelUsed: String?
    public var toolCallCount: Int?
    public var encrypted: Bool?

    public init(
        hostDeviceId: String,
        status: RelayJobStatus,
        responseText: String? = nil,
        errorMessage: String? = nil,
        modelUsed: String? = nil,
        toolCallCount: Int? = nil,
        encrypted: Bool? = nil
    ) {
        self.hostDeviceId = hostDeviceId
        self.status = status
        self.responseText = responseText
        self.errorMessage = errorMessage
        self.modelUsed = modelUsed
        self.toolCallCount = toolCallCount
        self.encrypted = encrypted
    }
}

public struct RelayJobCancelRequest: Codable, Hashable, Sendable {
    public var deviceId: String

    public init(deviceId: String) {
        self.deviceId = deviceId
    }
}

public struct RelayJobResponse: Codable, Hashable, Sendable {
    public var job: RelayJob
    public var serverTime: Date

    public init(job: RelayJob, serverTime: Date) {
        self.job = job
        self.serverTime = serverTime
    }
}

public struct RelayJobsListResponse: Codable, Hashable, Sendable {
    public var jobs: [RelayJob]
    public var serverTime: Date

    public init(jobs: [RelayJob], serverTime: Date) {
        self.jobs = jobs
        self.serverTime = serverTime
    }
}

public struct SyncPullRequest: Codable, Hashable, Sendable {
    public var since: Date?
    public var deviceId: String

    public init(since: Date?, deviceId: String) {
        self.since = since
        self.deviceId = deviceId
    }

    private enum CodingKeys: String, CodingKey {
        case since
        case deviceId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let since {
            try container.encode(since, forKey: .since)
        } else {
            try container.encodeNil(forKey: .since)
        }
        try container.encode(deviceId, forKey: .deviceId)
    }
}

public struct SyncPullResponse: Codable, Hashable, Sendable {
    public var serverTime: Date
    public var changes: [SyncRecord]

    public init(serverTime: Date, changes: [SyncRecord]) {
        self.serverTime = serverTime
        self.changes = changes
    }
}

public struct SyncPushRequest: Codable, Hashable, Sendable {
    public var deviceId: String
    public var changes: [SyncRecord]

    public init(deviceId: String, changes: [SyncRecord]) {
        self.deviceId = deviceId
        self.changes = changes
    }
}

public struct SyncPushResponse: Codable, Hashable, Sendable {
    public var serverTime: Date
    public var accepted: [String]
    public var conflicts: [SyncRecord]

    public init(serverTime: Date, accepted: [String], conflicts: [SyncRecord]) {
        self.serverTime = serverTime
        self.accepted = accepted
        self.conflicts = conflicts
    }
}

// MARK: - Sync Run Status

public enum SyncRunStatus: Hashable, Sendable {
    case idle
    case syncing
    case succeeded(Date, pushed: Int, pulled: Int)
    case failed(String)

    public var isSyncing: Bool {
        if case .syncing = self { return true }
        return false
    }

    public var summaryText: String {
        switch self {
        case .idle:
            return "Ready to sync"
        case .syncing:
            return "Syncing..."
        case .succeeded(_, let pushed, let pulled):
            return "Synced (pushed \(pushed), pulled \(pulled))"
        case .failed(let message):
            return "Sync failed: \(message)"
        }
    }
}

// MARK: - ISO-8601 Date Codec (Fractional Seconds Compatible)

public enum SyncDateCodec {
    public static func formatISO8601(_ date: Date) -> String {
        let totalMs = Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        let sec = totalMs >= 0 ? totalMs / 1000 : (totalMs - 999) / 1000
        let ms = Int(totalMs - sec * 1000)
        let wholeDate = Date(timeIntervalSince1970: TimeInterval(sec))
        let formattedWhole = Date.ISO8601FormatStyle(includingFractionalSeconds: false).format(wholeDate)
        let base = formattedWhole.hasSuffix("Z") ? String(formattedWhole.dropLast()) : formattedWhole
        return "\(base).\(String(format: "%03d", ms))Z"
    }

    public static func parseISO8601(_ string: String) -> Date? {
        let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let date = try? fractionalStyle.parse(string) {
            return date
        }
        let standardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        if let date = try? standardStyle.parse(string) {
            return date
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    public static func makeEncoder(prettyPrinted: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(formatISO8601(date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let str = try container.decode(String.self)
            guard let date = parseISO8601(str) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO-8601 date string: '\(str)'"
                )
            }
            return date
        }
        return decoder
    }
}
