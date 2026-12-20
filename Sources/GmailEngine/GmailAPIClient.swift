import Foundation

// MARK: - Single-Account Gmail REST API v1 Client

public actor GmailAccountClient {
    public nonisolated let config: GmailAccountConfig
    private var credentials: GmailOAuthCredentials
    private let oauthClient: GmailOAuthClient
    private let session: URLSession
    private let baseURL = "https://gmail.googleapis.com/gmail/v1/users/me"

    public init(
        config: GmailAccountConfig,
        credentials: GmailOAuthCredentials,
        oauthClient: GmailOAuthClient = GmailOAuthClient(),
        session: URLSession = .shared
    ) {
        self.config = config
        self.credentials = credentials
        self.oauthClient = oauthClient
        self.session = session
    }

    public func currentCredentials() -> GmailOAuthCredentials {
        credentials
    }

    private func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh && credentials.isAccessTokenValid {
            return credentials.accessToken
        }
        if !credentials.refreshToken.isEmpty {
            let refreshed = try await oauthClient.refreshAccessToken(credentials: credentials)
            self.credentials = refreshed
            return refreshed.accessToken
        }
        if !credentials.accessToken.isEmpty {
            return credentials.accessToken
        }
        throw GmailError.tokenRefreshFailed("Account '\(config.displayTitle)' has no access or refresh token.")
    }

    private func performRequest(
        method: String = "GET",
        path: String,
        queryItems: [URLQueryItem] = [],
        jsonBody: [String: Any]? = nil
    ) async throws -> Data {
        var components = URLComponents(string: "\(baseURL)\(path)")!
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw GmailError.invalidResponse("Invalid Gmail API URL for path \(path)")
        }

        func makeReq(token: String) throws -> URLRequest {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 30
            if let jsonBody {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
            }
            return req
        }

        let token = try await validAccessToken(forceRefresh: false)
        var (data, response) = try await session.data(for: try makeReq(token: token))
        guard var http = response as? HTTPURLResponse else {
            throw GmailError.invalidResponse("No HTTP response from Gmail API.")
        }

        // Retry once on 401 by forcing an OAuth token refresh
        if http.statusCode == 401 && !credentials.refreshToken.isEmpty {
            let refreshed = try await validAccessToken(forceRefresh: true)
            (data, response) = try await session.data(for: try makeReq(token: refreshed))
            guard let retryHTTP = response as? HTTPURLResponse else {
                throw GmailError.invalidResponse("No HTTP response after token refresh.")
            }
            http = retryHTTP
        }

        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw GmailError.apiError(http.statusCode, String(bodyText.prefix(500)))
        }
        return data
    }

    // MARK: - Profile & Labels

    public func fetchProfile() async throws -> GmailProfile {
        let data = try await performRequest(path: "/profile")
        return try JSONDecoder().decode(GmailProfile.self, from: data)
    }

    public func listLabels(includeDetailsForSystemLabels: Bool = true) async throws -> [GmailLabel] {
        struct ListResponse: Decodable {
            struct RawLabel: Decodable {
                let id: String
                let name: String
                let type: String?
            }
            let labels: [RawLabel]?
        }

        let data = try await performRequest(path: "/labels")
        let list = try JSONDecoder().decode(ListResponse.self, from: data)
        let rawLabels = list.labels ?? []

        let keySystemIDs: Set<String> = ["INBOX", "UNREAD", "STARRED", "SENT", "DRAFT", "IMPORTANT", "SPAM"]
        var results: [GmailLabel] = []

        for raw in rawLabels {
            if includeDetailsForSystemLabels && keySystemIDs.contains(raw.id) {
                if let detail = try? await fetchLabelDetail(id: raw.id) {
                    results.append(detail)
                    continue
                }
            }
            results.append(GmailLabel(id: raw.id, name: raw.name, type: raw.type ?? "user"))
        }
        return results
    }

    public func fetchLabelDetail(id: String) async throws -> GmailLabel {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let data = try await performRequest(path: "/labels/\(encoded)")
        struct RawDetail: Decodable {
            let id: String
            let name: String
            let type: String?
            let messagesTotal: Int?
            let messagesUnread: Int?
            let threadsTotal: Int?
            let threadsUnread: Int?
        }
        let d = try JSONDecoder().decode(RawDetail.self, from: data)
        return GmailLabel(
            id: d.id,
            name: d.name,
            type: d.type ?? "user",
            messagesTotal: d.messagesTotal,
            messagesUnread: d.messagesUnread,
            threadsTotal: d.threadsTotal,
            threadsUnread: d.threadsUnread
        )
    }

    // MARK: - Search & Read Messages / Threads

    public func searchMessages(
        query: String,
        maxResults: Int = 15,
        labelIDs: [String] = []
    ) async throws -> [GmailMessageSummary] {
        struct ListResponse: Decodable {
            struct Ref: Decodable {
                let id: String
                let threadId: String
            }
            let messages: [Ref]?
        }

        let clamped = min(max(1, maxResults), 50)
        var items: [URLQueryItem] = [
            URLQueryItem(name: "maxResults", value: String(clamped))
        ]
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanQuery.isEmpty {
            items.append(URLQueryItem(name: "q", value: cleanQuery))
        }
        for label in labelIDs where !label.isEmpty {
            items.append(URLQueryItem(name: "labelIds", value: label))
        }

        let data = try await performRequest(path: "/messages", queryItems: items)
        let list = try JSONDecoder().decode(ListResponse.self, from: data)
        guard let refs = list.messages, !refs.isEmpty else { return [] }

        var summaries: [GmailMessageSummary] = []
        for ref in refs {
            if let summary = try? await fetchMessageSummary(id: ref.id) {
                summaries.append(summary)
            }
        }
        return summaries.sorted { $0.internalDateMs > $1.internalDateMs }
    }

    public func fetchMessageSummary(id: String) async throws -> GmailMessageSummary {
        let items: [URLQueryItem] = [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "To"),
            URLQueryItem(name: "metadataHeaders", value: "Subject"),
            URLQueryItem(name: "metadataHeaders", value: "Date")
        ]
        let data = try await performRequest(path: "/messages/\(id)", queryItems: items)
        let raw = try JSONDecoder().decode(RawGmailMessage.self, from: data)
        return raw.toSummary(account: config)
    }

    public func getMessage(id: String) async throws -> GmailMessageDetail {
        let data = try await performRequest(
            path: "/messages/\(id)",
            queryItems: [URLQueryItem(name: "format", value: "full")]
        )
        let raw = try JSONDecoder().decode(RawGmailMessage.self, from: data)
        return raw.toDetail(account: config)
    }

    public func getThread(id: String) async throws -> GmailThreadDetail {
        struct RawThread: Decodable {
            let id: String
            let messages: [RawGmailMessage]?
        }
        let data = try await performRequest(
            path: "/threads/\(id)",
            queryItems: [URLQueryItem(name: "format", value: "full")]
        )
        let raw = try JSONDecoder().decode(RawThread.self, from: data)
        let details = (raw.messages ?? []).map { $0.toDetail(account: config) }
        let subject = details.first?.subject ?? "(No Subject)"
        return GmailThreadDetail(
            id: raw.id,
            accountLabel: config.label,
            accountEmail: config.emailAddress,
            accountType: config.accountType,
            subject: subject,
            messages: details
        )
    }

    // MARK: - Drafts, Send & Label Modifications

    public func createDraft(
        to: String,
        subject: String,
        body: String,
        cc: String? = nil,
        bcc: String? = nil,
        replyToMessageID: String? = nil,
        threadID: String? = nil
    ) async throws -> GmailDraftResult {
        guard config.accessMode.allowsDrafts else {
            throw GmailError.permissionDenied("Account '\(config.displayTitle)' is configured as Read-Only. Change its access mode in Settings → Email (Gmail) to enable drafts.")
        }

        var resolvedThreadID = threadID
        var inReplyTo: String?
        var references: String?
        var resolvedSubject = subject

        if let replyID = replyToMessageID?.trimmingCharacters(in: .whitespacesAndNewlines), !replyID.isEmpty {
            if let orig = try? await getMessage(id: replyID) {
                resolvedThreadID = resolvedThreadID ?? orig.threadId
                inReplyTo = orig.messageIDHeader.isEmpty ? nil : orig.messageIDHeader
                references = [orig.referencesHeader, orig.messageIDHeader]
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if resolvedSubject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolvedSubject = orig.subject.lowercased().hasPrefix("re:") ? orig.subject : "Re: \(orig.subject)"
                }
            }
        }

        let rawEncoded = GmailMIME.buildRawMessageBase64URL(
            to: to,
            subject: resolvedSubject,
            body: body,
            cc: cc,
            bcc: bcc,
            inReplyTo: inReplyTo,
            references: references
        )

        var msgDict: [String: Any] = ["raw": rawEncoded]
        if let tid = resolvedThreadID, !tid.isEmpty {
            msgDict["threadId"] = tid
        }

        let data = try await performRequest(
            method: "POST",
            path: "/drafts",
            jsonBody: ["message": msgDict]
        )

        struct DraftResponse: Decodable {
            struct MsgRef: Decodable {
                let id: String
                let threadId: String?
            }
            let id: String
            let message: MsgRef?
        }
        let resp = try JSONDecoder().decode(DraftResponse.self, from: data)
        return GmailDraftResult(
            draftID: resp.id,
            messageID: resp.message?.id ?? "",
            threadID: resp.message?.threadId ?? resolvedThreadID ?? "",
            accountLabel: config.label,
            accountEmail: config.emailAddress,
            to: to,
            subject: resolvedSubject
        )
    }

    public func sendMessage(
        to: String,
        subject: String,
        body: String,
        cc: String? = nil,
        bcc: String? = nil,
        replyToMessageID: String? = nil,
        threadID: String? = nil
    ) async throws -> GmailSendResult {
        guard config.accessMode.allowsSendAndModify else {
            throw GmailError.permissionDenied("Account '\(config.displayTitle)' is set to \(config.accessMode.shortLabel). Enable Full Access in Settings → Email (Gmail) to send emails directly, or use create_gmail_draft instead.")
        }

        var resolvedThreadID = threadID
        var inReplyTo: String?
        var references: String?
        var resolvedSubject = subject

        if let replyID = replyToMessageID?.trimmingCharacters(in: .whitespacesAndNewlines), !replyID.isEmpty {
            if let orig = try? await getMessage(id: replyID) {
                resolvedThreadID = resolvedThreadID ?? orig.threadId
                inReplyTo = orig.messageIDHeader.isEmpty ? nil : orig.messageIDHeader
                references = [orig.referencesHeader, orig.messageIDHeader]
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if resolvedSubject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolvedSubject = orig.subject.lowercased().hasPrefix("re:") ? orig.subject : "Re: \(orig.subject)"
                }
            }
        }

        let rawEncoded = GmailMIME.buildRawMessageBase64URL(
            to: to,
            subject: resolvedSubject,
            body: body,
            cc: cc,
            bcc: bcc,
            inReplyTo: inReplyTo,
            references: references
        )

        var bodyDict: [String: Any] = ["raw": rawEncoded]
        if let tid = resolvedThreadID, !tid.isEmpty {
            bodyDict["threadId"] = tid
        }

        let data = try await performRequest(
            method: "POST",
            path: "/messages/send",
            jsonBody: bodyDict
        )

        struct SendResponse: Decodable {
            let id: String
            let threadId: String?
        }
        let resp = try JSONDecoder().decode(SendResponse.self, from: data)
        return GmailSendResult(
            messageID: resp.id,
            threadID: resp.threadId ?? resolvedThreadID ?? "",
            accountLabel: config.label,
            accountEmail: config.emailAddress,
            to: to,
            subject: resolvedSubject
        )
    }

    public func modifyMessageLabels(
        messageID: String,
        addLabelIDs: [String],
        removeLabelIDs: [String]
    ) async throws -> GmailMessageSummary {
        guard config.accessMode.allowsSendAndModify else {
            throw GmailError.permissionDenied("Account '\(config.displayTitle)' is set to \(config.accessMode.shortLabel). Enable Full Access in Settings → Email (Gmail) to archive, mark read, or modify labels.")
        }
        let body: [String: Any] = [
            "addLabelIds": addLabelIDs,
            "removeLabelIds": removeLabelIDs
        ]
        _ = try await performRequest(
            method: "POST",
            path: "/messages/\(messageID)/modify",
            jsonBody: body
        )
        return try await fetchMessageSummary(id: messageID)
    }
}

// MARK: - Multi-Account Registry with Per-Bot Scope Enforcement

public actor GmailAccountRegistry {
    private var clients: [UUID: GmailAccountClient] = [:]
    private var orderedIDs: [UUID] = []

    public init(payloads: [GmailRuntimeAccountPayload], session: URLSession = .shared) {
        let oauth = GmailOAuthClient(session: session)
        for p in payloads where p.config.isEnabled && p.credentials.isAuthorized {
            clients[p.config.id] = GmailAccountClient(
                config: p.config,
                credentials: p.credentials,
                oauthClient: oauth,
                session: session
            )
            orderedIDs.append(p.config.id)
        }
    }

    /// Returns clients authorized for the optional per-bot `allowedAccountIDs` filter.
    public func authorizedClients(allowedAccountIDs: Set<UUID>? = nil) -> [GmailAccountClient] {
        orderedIDs.compactMap { id in
            if let allowed = allowedAccountIDs, !allowed.contains(id) {
                return nil
            }
            return clients[id]
        }
    }

    /// Resolves a single account by label, email, type ("personal"/"workspace"), or UUID string,
    /// enforcing per-bot `allowedAccountIDs`.
    public func resolveClient(
        selector: String?,
        allowedAccountIDs: Set<UUID>? = nil
    ) throws -> GmailAccountClient {
        let available = authorizedClients(allowedAccountIDs: allowedAccountIDs)
        guard !available.isEmpty else {
            throw GmailError.accountNotFound(selector ?? "any")
        }

        let raw = (selector ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            if available.count == 1 {
                return available[0]
            }
            return available[0]
        }

        let needle = raw.lowercased()
        // Match against authorized clients first
        if let exact = available.first(where: {
            $0.config.id.uuidString.lowercased() == needle
                || $0.config.emailAddress.lowercased() == needle
                || $0.config.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle
        }) {
            return exact
        }

        // Partial match on label, email, hosted domain, or account type
        if let partial = available.first(where: {
            $0.config.label.lowercased().contains(needle)
                || $0.config.emailAddress.lowercased().contains(needle)
                || (!$0.config.hostedDomain.isEmpty && $0.config.hostedDomain.lowercased().contains(needle))
                || $0.config.accountType.rawValue.lowercased() == needle
        }) {
            return partial
        }

        // Check whether the account exists globally but was denied to this bot
        if let allowed = allowedAccountIDs {
            let allClients = orderedIDs.compactMap { clients[$0] }
            if allClients.contains(where: {
                !allowed.contains($0.config.id) && (
                    $0.config.emailAddress.lowercased() == needle
                        || $0.config.label.lowercased() == needle
                        || $0.config.id.uuidString.lowercased() == needle
                )
            }) {
                throw GmailError.accountAccessDenied(raw)
            }
        }

        throw GmailError.accountNotFound(raw)
    }

    /// Resolves either `"all"` (every authorized account) or a single named account for cross-account search.
    public func resolveClientsForSearch(
        selector: String?,
        allowedAccountIDs: Set<UUID>? = nil
    ) throws -> [GmailAccountClient] {
        let available = authorizedClients(allowedAccountIDs: allowedAccountIDs)
        guard !available.isEmpty else {
            throw GmailError.accountNotFound("No authorized Gmail accounts connected.")
        }
        let clean = (selector ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.isEmpty || clean == "all" || clean == "*" {
            return available
        }
        // Allow filtering by accountType ("workspace" or "personal") if multiple match
        if clean == "workspace" || clean == "personal" {
            let matchingType = available.filter { $0.config.accountType.rawValue == clean }
            if !matchingType.isEmpty {
                return matchingType
            }
        }
        return [try resolveClient(selector: selector, allowedAccountIDs: allowedAccountIDs)]
    }
}

// MARK: - Raw Gmail API Wire Decoding

private struct RawGmailMessage: Decodable {
    let id: String
    let threadId: String
    let labelIds: [String]?
    let snippet: String?
    let internalDate: String?
    let payload: RawGmailPart?

    func header(_ name: String) -> String {
        guard let headers = payload?.headers else { return "" }
        return headers.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value ?? ""
    }

    func toSummary(account: GmailAccountConfig) -> GmailMessageSummary {
        let labels = labelIds ?? []
        return GmailMessageSummary(
            id: id,
            threadId: threadId,
            accountLabel: account.label,
            accountEmail: account.emailAddress,
            accountType: account.accountType,
            from: header("From"),
            to: header("To"),
            subject: header("Subject").isEmpty ? "(No Subject)" : header("Subject"),
            date: header("Date"),
            snippet: snippet ?? "",
            labelIds: labels,
            isUnread: labels.contains("UNREAD"),
            isStarred: labels.contains("STARRED"),
            internalDateMs: Int64(internalDate ?? "0") ?? 0
        )
    }

    func toDetail(account: GmailAccountConfig) -> GmailMessageDetail {
        let labels = labelIds ?? []
        var plainParts: [String] = []
        var htmlParts: [String] = []
        var attachments: [GmailAttachmentInfo] = []

        if let root = payload {
            Self.collectParts(
                from: root,
                plain: &plainParts,
                html: &htmlParts,
                attachments: &attachments
            )
        }

        let body: String
        if !plainParts.isEmpty {
            body = plainParts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        } else if !htmlParts.isEmpty {
            body = GmailMIME.stripHTML(htmlParts.joined(separator: "\n"))
        } else {
            body = snippet ?? ""
        }

        // Cap very large email bodies so LLMs stay fast and responsive
        let maxChars = 24_000
        let finalBody = body.count > maxChars
            ? String(body.prefix(maxChars)) + "\n\n[... truncated \(body.count - maxChars) characters ...]"
            : body

        return GmailMessageDetail(
            id: id,
            threadId: threadId,
            accountLabel: account.label,
            accountEmail: account.emailAddress,
            accountType: account.accountType,
            from: header("From"),
            to: header("To"),
            cc: header("Cc"),
            subject: header("Subject").isEmpty ? "(No Subject)" : header("Subject"),
            date: header("Date"),
            messageIDHeader: header("Message-ID"),
            referencesHeader: header("References"),
            snippet: snippet ?? "",
            bodyText: finalBody,
            labelIds: labels,
            isUnread: labels.contains("UNREAD"),
            attachments: attachments
        )
    }

    private static func collectParts(
        from part: RawGmailPart,
        plain: inout [String],
        html: inout [String],
        attachments: inout [GmailAttachmentInfo]
    ) {
        let mime = (part.mimeType ?? "").lowercased()
        let filename = (part.filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if !filename.isEmpty {
            attachments.append(GmailAttachmentInfo(
                filename: filename,
                mimeType: mime.isEmpty ? "application/octet-stream" : mime,
                sizeBytes: part.body?.size ?? 0,
                attachmentID: part.body?.attachmentId
            ))
        } else if let encoded = part.body?.data, !encoded.isEmpty,
                  let data = GmailMIME.decodeBase64URL(encoded),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            if mime == "text/plain" {
                plain.append(text)
            } else if mime == "text/html" {
                html.append(text)
            }
        }

        for child in part.parts ?? [] {
            collectParts(from: child, plain: &plain, html: &html, attachments: &attachments)
        }
    }
}

private struct RawGmailPart: Decodable {
    struct Header: Decodable {
        let name: String
        let value: String
    }
    struct Body: Decodable {
        let attachmentId: String?
        let size: Int?
        let data: String?
    }
    let mimeType: String?
    let filename: String?
    let headers: [Header]?
    let body: Body?
    let parts: [RawGmailPart]?
}
