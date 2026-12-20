import Foundation

// MARK: - Account Type & Access Modes

public enum GmailAccountType: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case personal
    case workspace

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .personal: return "Personal Gmail"
        case .workspace: return "Google Workspace"
        }
    }

    public var badgeText: String {
        switch self {
        case .personal: return "Personal"
        case .workspace: return "Workspace"
        }
    }

    public var iconName: String {
        switch self {
        case .personal: return "person.crop.circle"
        case .workspace: return "building.2.crop.circle"
        }
    }
}

public enum GmailAccessMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case readOnly
    case readAndDraft
    case fullManage

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnly: return "Read-Only"
        case .readAndDraft: return "Read & Drafts (Recommended)"
        case .fullManage: return "Full Access (Read, Draft, Send & Labels)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .readOnly: return "Read-Only"
        case .readAndDraft: return "Read & Draft"
        case .fullManage: return "Full Access"
        }
    }

    public var oauthScopes: [String] {
        let emailScope = "https://www.googleapis.com/auth/userinfo.email"
        switch self {
        case .readOnly:
            return [
                emailScope,
                "https://www.googleapis.com/auth/gmail.readonly"
            ]
        case .readAndDraft:
            return [
                emailScope,
                "https://www.googleapis.com/auth/gmail.readonly",
                "https://www.googleapis.com/auth/gmail.compose"
            ]
        case .fullManage:
            return [
                emailScope,
                "https://www.googleapis.com/auth/gmail.modify",
                "https://www.googleapis.com/auth/gmail.compose",
                "https://www.googleapis.com/auth/gmail.send"
            ]
        }
    }

    public var allowsDrafts: Bool {
        self == .readAndDraft || self == .fullManage
    }

    public var allowsSendAndModify: Bool {
        self == .fullManage
    }
}

// MARK: - Non-Secret Account Metadata (Persisted in AppSettings)

/// Non-secret metadata for a configured Gmail account (Personal or Workspace).
/// OAuth client secrets, access tokens, and refresh tokens are NEVER stored here —
/// they live exclusively in macOS Keychain via `KeychainStore`.
public struct GmailAccountConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var emailAddress: String
    public var accountType: GmailAccountType
    /// Optional Google Workspace domain (e.g. "acme.com") passed as `hd=` during OAuth sign-in.
    public var hostedDomain: String
    /// Desktop OAuth 2.0 Client ID from Google Cloud Console.
    public var oauthClientID: String
    public var accessMode: GmailAccessMode
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        label: String,
        emailAddress: String = "",
        accountType: GmailAccountType = .personal,
        hostedDomain: String = "",
        oauthClientID: String = "",
        accessMode: GmailAccessMode = .readAndDraft,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.label = label
        self.emailAddress = emailAddress
        self.accountType = accountType
        self.hostedDomain = hostedDomain
        self.oauthClientID = oauthClientID
        self.accessMode = accessMode
        self.isEnabled = isEnabled
    }

    public var displayTitle: String {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmail = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanLabel.isEmpty && !cleanEmail.isEmpty && cleanLabel.lowercased() != cleanEmail.lowercased() {
            return "\(cleanLabel) (\(cleanEmail))"
        }
        return !cleanEmail.isEmpty ? cleanEmail : (cleanLabel.isEmpty ? "Gmail Account" : cleanLabel)
    }

    /// Stable lowercase identifier usable by LLMs & tools (e.g. "work" or email address).
    public var normalizedKey: String {
        let base = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? emailAddress.lowercased() : base.lowercased()
    }
}

// MARK: - Secret OAuth Credentials (Keychain-Only)

/// OAuth credentials persisted strictly in Keychain (never written to plaintext JSON files).
public struct GmailOAuthCredentials: Codable, Hashable, Sendable {
    public var clientID: String
    public var clientSecret: String
    public var refreshToken: String
    public var accessToken: String
    public var accessTokenExpiresAt: Date?
    public var grantedScopes: [String]

    public init(
        clientID: String,
        clientSecret: String = "",
        refreshToken: String = "",
        accessToken: String = "",
        accessTokenExpiresAt: Date? = nil,
        grantedScopes: [String] = []
    ) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.accessTokenExpiresAt = accessTokenExpiresAt
        self.grantedScopes = grantedScopes
    }

    public var isAuthorized: Bool {
        !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isAccessTokenValid: Bool {
        guard !accessToken.isEmpty else { return false }
        guard let expiresAt = accessTokenExpiresAt else { return true }
        return expiresAt.timeIntervalSinceNow > 120
    }
}

/// Runtime account bundle passed in-memory via environment to `GmailMCPServer`.
public struct GmailRuntimeAccountPayload: Codable, Hashable, Sendable {
    public var config: GmailAccountConfig
    public var credentials: GmailOAuthCredentials

    public init(config: GmailAccountConfig, credentials: GmailOAuthCredentials) {
        self.config = config
        self.credentials = credentials
    }
}

// MARK: - Google Cloud credentials.json Importer

/// Parses a standard Desktop OAuth `credentials.json` downloaded from Google Cloud Console.
public struct GoogleDesktopCredentialsFile: Sendable {
    public let clientID: String
    public let clientSecret: String

    public static func parse(data: Data) throws -> GoogleDesktopCredentialsFile {
        struct Wrapper: Decodable {
            struct Inner: Decodable {
                let client_id: String
                let client_secret: String?
            }
            let installed: Inner?
            let web: Inner?
        }

        let decoded = try JSONDecoder().decode(Wrapper.self, from: data)
        if let inner = decoded.installed ?? decoded.web, !inner.client_id.isEmpty {
            return GoogleDesktopCredentialsFile(
                clientID: inner.client_id.trimmingCharacters(in: .whitespacesAndNewlines),
                clientSecret: (inner.client_secret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        throw GmailError.invalidCredentialsFile("JSON does not contain an `installed` or `web` OAuth client_id.")
    }
}

// MARK: - Gmail API Domain Models

public struct GmailProfile: Codable, Hashable, Sendable {
    public let emailAddress: String
    public let messagesTotal: Int
    public let threadsTotal: Int
    public let historyId: String

    public init(emailAddress: String, messagesTotal: Int, threadsTotal: Int, historyId: String) {
        self.emailAddress = emailAddress
        self.messagesTotal = messagesTotal
        self.threadsTotal = threadsTotal
        self.historyId = historyId
    }
}

public struct GmailLabel: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let type: String
    public let messagesTotal: Int?
    public let messagesUnread: Int?
    public let threadsTotal: Int?
    public let threadsUnread: Int?

    public init(
        id: String,
        name: String,
        type: String,
        messagesTotal: Int? = nil,
        messagesUnread: Int? = nil,
        threadsTotal: Int? = nil,
        threadsUnread: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.messagesTotal = messagesTotal
        self.messagesUnread = messagesUnread
        self.threadsTotal = threadsTotal
        self.threadsUnread = threadsUnread
    }
}

public struct GmailAttachmentInfo: Codable, Hashable, Sendable {
    public let filename: String
    public let mimeType: String
    public let sizeBytes: Int
    public let attachmentID: String?

    public init(filename: String, mimeType: String, sizeBytes: Int, attachmentID: String? = nil) {
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.attachmentID = attachmentID
    }
}

public struct GmailMessageSummary: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let threadId: String
    public let accountLabel: String
    public let accountEmail: String
    public let accountType: GmailAccountType
    public let from: String
    public let to: String
    public let subject: String
    public let date: String
    public let snippet: String
    public let labelIds: [String]
    public let isUnread: Bool
    public let isStarred: Bool
    public let internalDateMs: Int64

    public init(
        id: String,
        threadId: String,
        accountLabel: String,
        accountEmail: String,
        accountType: GmailAccountType,
        from: String,
        to: String,
        subject: String,
        date: String,
        snippet: String,
        labelIds: [String],
        isUnread: Bool,
        isStarred: Bool,
        internalDateMs: Int64
    ) {
        self.id = id
        self.threadId = threadId
        self.accountLabel = accountLabel
        self.accountEmail = accountEmail
        self.accountType = accountType
        self.from = from
        self.to = to
        self.subject = subject
        self.date = date
        self.snippet = snippet
        self.labelIds = labelIds
        self.isUnread = isUnread
        self.isStarred = isStarred
        self.internalDateMs = internalDateMs
    }
}

public struct GmailMessageDetail: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let threadId: String
    public let accountLabel: String
    public let accountEmail: String
    public let accountType: GmailAccountType
    public let from: String
    public let to: String
    public let cc: String
    public let subject: String
    public let date: String
    public let messageIDHeader: String
    public let referencesHeader: String
    public let snippet: String
    public let bodyText: String
    public let labelIds: [String]
    public let isUnread: Bool
    public let attachments: [GmailAttachmentInfo]

    public init(
        id: String,
        threadId: String,
        accountLabel: String,
        accountEmail: String,
        accountType: GmailAccountType,
        from: String,
        to: String,
        cc: String,
        subject: String,
        date: String,
        messageIDHeader: String,
        referencesHeader: String,
        snippet: String,
        bodyText: String,
        labelIds: [String],
        isUnread: Bool,
        attachments: [GmailAttachmentInfo]
    ) {
        self.id = id
        self.threadId = threadId
        self.accountLabel = accountLabel
        self.accountEmail = accountEmail
        self.accountType = accountType
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.date = date
        self.messageIDHeader = messageIDHeader
        self.referencesHeader = referencesHeader
        self.snippet = snippet
        self.bodyText = bodyText
        self.labelIds = labelIds
        self.isUnread = isUnread
        self.attachments = attachments
    }
}

public struct GmailThreadDetail: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let accountLabel: String
    public let accountEmail: String
    public let accountType: GmailAccountType
    public let subject: String
    public let messages: [GmailMessageDetail]

    public init(
        id: String,
        accountLabel: String,
        accountEmail: String,
        accountType: GmailAccountType,
        subject: String,
        messages: [GmailMessageDetail]
    ) {
        self.id = id
        self.accountLabel = accountLabel
        self.accountEmail = accountEmail
        self.accountType = accountType
        self.subject = subject
        self.messages = messages
    }
}

public struct GmailDraftResult: Codable, Hashable, Sendable {
    public let draftID: String
    public let messageID: String
    public let threadID: String
    public let accountLabel: String
    public let accountEmail: String
    public let to: String
    public let subject: String

    public init(
        draftID: String,
        messageID: String,
        threadID: String,
        accountLabel: String,
        accountEmail: String,
        to: String,
        subject: String
    ) {
        self.draftID = draftID
        self.messageID = messageID
        self.threadID = threadID
        self.accountLabel = accountLabel
        self.accountEmail = accountEmail
        self.to = to
        self.subject = subject
    }
}

public struct GmailSendResult: Codable, Hashable, Sendable {
    public let messageID: String
    public let threadID: String
    public let accountLabel: String
    public let accountEmail: String
    public let to: String
    public let subject: String

    public init(
        messageID: String,
        threadID: String,
        accountLabel: String,
        accountEmail: String,
        to: String,
        subject: String
    ) {
        self.messageID = messageID
        self.threadID = threadID
        self.accountLabel = accountLabel
        self.accountEmail = accountEmail
        self.to = to
        self.subject = subject
    }
}

// MARK: - Errors

public enum GmailError: LocalizedError, Sendable {
    case invalidCredentialsFile(String)
    case missingClientID
    case oauthFailed(String)
    case oauthCancelled
    case loopbackServerFailed(String)
    case accountNotFound(String)
    case accountAccessDenied(String)
    case permissionDenied(String)
    case tokenRefreshFailed(String)
    case apiError(Int, String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCredentialsFile(let msg):
            return "Invalid Google credentials JSON: \(msg)"
        case .missingClientID:
            return "Google OAuth Client ID is required before signing in."
        case .oauthFailed(let msg):
            return "Google OAuth sign-in failed: \(msg)"
        case .oauthCancelled:
            return "Google OAuth sign-in was cancelled."
        case .loopbackServerFailed(let msg):
            return "Could not start local OAuth callback listener: \(msg)"
        case .accountNotFound(let name):
            return "Gmail account '\(name)' was not found or is not connected."
        case .accountAccessDenied(let name):
            return "This bot does not have permission to access Gmail account '\(name)'."
        case .permissionDenied(let msg):
            return "Gmail permission denied: \(msg)"
        case .tokenRefreshFailed(let msg):
            return "Failed to refresh Google OAuth token: \(msg). Re-authorize the account in Settings → Email (Gmail)."
        case .apiError(let code, let body):
            return "Gmail API HTTP \(code): \(body)"
        case .invalidResponse(let msg):
            return "Unexpected Gmail API response: \(msg)"
        }
    }
}
