import Foundation

public enum SyncError: LocalizedError, Sendable {
    case invalidWorkerURL(String)
    case missingBearerToken
    case unauthorized
    case payloadTooLarge(String)
    case httpError(Int, String)
    case networkError(String)
    case decodingError(String)
    case encryptionError(String)
    case missingPassphrase

    public var errorDescription: String? {
        switch self {
        case .invalidWorkerURL(let raw):
            return "Invalid Cloudflare Worker URL: '\(raw)'."
        case .missingBearerToken:
            return "Sync Bearer Token is not configured in Keychain."
        case .unauthorized:
            return "Unauthorized (HTTP 401/403). Check your Sync Bearer Token against EMERALD_SYNC_SECRET."
        case .payloadTooLarge(let detail):
            return "Sync payload exceeds server size limit: \(detail)"
        case .httpError(let code, let body):
            let snippet = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return snippet.isEmpty ? "Sync server returned HTTP \(code)." : "Sync server HTTP \(code): \(snippet.prefix(240))"
        case .networkError(let msg):
            return "Sync network error: \(msg)"
        case .decodingError(let msg):
            return "Failed to parse sync server response: \(msg)"
        case .encryptionError(let msg):
            return "Sync encryption error: \(msg)"
        case .missingPassphrase:
            return "End-to-end encryption is enabled, but no sync passphrase is saved in Keychain."
        }
    }
}

/// Actor-isolated URLSession client for the Emerald Cloudflare Worker sync API.
public actor CloudflareSyncClient {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 60
            self.session = URLSession(configuration: config)
        }
    }

    public static func normalizeWorkerBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.contains("://") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let suffixes = [
            "/v1/sync/status",
            "/v1/sync/pull",
            "/v1/sync/push",
            "/v1/jobs/enqueue",
            "/v1/jobs/claim",
            "/v1/jobs",
            "/v1/health",
            "/v1/sync",
            "/v1"
        ]
        for suffix in suffixes {
            if trimmed.lowercased().hasSuffix(suffix) {
                trimmed = String(trimmed.dropLast(suffix.count))
                while trimmed.hasSuffix("/") {
                    trimmed.removeLast()
                }
                break
            }
        }
        return trimmed
    }

    private func endpointURL(baseURL: String, path: String) throws -> URL {
        let normalized = Self.normalizeWorkerBaseURL(baseURL)
        guard !normalized.isEmpty,
              let url = URL(string: normalized + path),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            throw SyncError.invalidWorkerURL(baseURL)
        }
        return url
    }

    // MARK: - Endpoints

    public func health(baseURL: String) async throws -> SyncHealthResponse {
        let url = try endpointURL(baseURL: baseURL, path: "/v1/health")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await performJSONRequest(req, responseType: SyncHealthResponse.self)
    }

    public func status(baseURL: String, bearerToken: String) async throws -> SyncStatusResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/sync/status")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await performJSONRequest(req, responseType: SyncStatusResponse.self)
    }

    public func pull(
        baseURL: String,
        bearerToken: String,
        since: Date?,
        deviceId: String
    ) async throws -> SyncPullResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/sync/pull")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = SyncPullRequest(since: since, deviceId: deviceId)
        req.httpBody = try SyncDateCodec.makeEncoder().encode(body)
        return try await performJSONRequest(req, responseType: SyncPullResponse.self)
    }

    public func push(
        baseURL: String,
        bearerToken: String,
        deviceId: String,
        changes: [SyncRecord]
    ) async throws -> SyncPushResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/sync/push")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = SyncPushRequest(deviceId: deviceId, changes: changes)
        req.httpBody = try SyncDateCodec.makeEncoder().encode(body)
        return try await performJSONRequest(req, responseType: SyncPushResponse.self)
    }

    // MARK: - Relay Queue Endpoints (/v1/jobs/*)

    public func enqueueJob(
        baseURL: String,
        bearerToken: String,
        id: UUID? = nil,
        conversationId: UUID,
        botId: UUID,
        sourceDeviceId: String,
        prompt: String,
        encrypted: Bool = false
    ) async throws -> RelayJobResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/jobs/enqueue")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = RelayJobEnqueueRequest(
            id: id,
            conversationId: conversationId,
            botId: botId,
            sourceDeviceId: sourceDeviceId,
            prompt: prompt,
            encrypted: encrypted
        )
        req.httpBody = try SyncDateCodec.makeEncoder().encode(body)
        return try await performJSONRequest(req, responseType: RelayJobResponse.self)
    }

    public func claimJobs(
        baseURL: String,
        bearerToken: String,
        hostDeviceId: String,
        maxJobs: Int = 1,
        leaseSeconds: Int = 120
    ) async throws -> RelayJobsListResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/jobs/claim")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = RelayJobClaimRequest(hostDeviceId: hostDeviceId, maxJobs: maxJobs, leaseSeconds: leaseSeconds)
        req.httpBody = try SyncDateCodec.makeEncoder().encode(body)
        return try await performJSONRequest(req, responseType: RelayJobsListResponse.self)
    }

    public func updateJobProgress(
        baseURL: String,
        bearerToken: String,
        jobId: UUID,
        hostDeviceId: String,
        progressText: String,
        toolCallCount: Int? = nil,
        leaseSeconds: Int? = nil
    ) async throws -> RelayJobResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/jobs/\(jobId.uuidString)/progress")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = RelayJobProgressRequest(
            hostDeviceId: hostDeviceId,
            progressText: progressText,
            toolCallCount: toolCallCount,
            leaseSeconds: leaseSeconds
        )
        req.httpBody = try SyncDateCodec.makeEncoder().encode(body)
        return try await performJSONRequest(req, responseType: RelayJobResponse.self)
    }

    public func completeJob(
        baseURL: String,
        bearerToken: String,
        jobId: UUID,
        hostDeviceId: String,
        status: RelayJobStatus,
        responseText: String? = nil,
        errorMessage: String? = nil,
        modelUsed: String? = nil,
        toolCallCount: Int? = nil,
        encrypted: Bool? = nil
    ) async throws -> RelayJobResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/jobs/\(jobId.uuidString)/complete")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = RelayJobCompleteRequest(
            hostDeviceId: hostDeviceId,
            status: status,
            responseText: responseText,
            errorMessage: errorMessage,
            modelUsed: modelUsed,
            toolCallCount: toolCallCount,
            encrypted: encrypted
        )
        req.httpBody = try SyncDateCodec.makeEncoder().encode(body)
        return try await performJSONRequest(req, responseType: RelayJobResponse.self)
    }

    public func cancelJob(
        baseURL: String,
        bearerToken: String,
        jobId: UUID,
        deviceId: String
    ) async throws -> RelayJobResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/jobs/\(jobId.uuidString)/cancel")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let body = RelayJobCancelRequest(deviceId: deviceId)
        req.httpBody = try SyncDateCodec.makeEncoder().encode(body)
        return try await performJSONRequest(req, responseType: RelayJobResponse.self)
    }

    public func fetchJob(
        baseURL: String,
        bearerToken: String,
        jobId: UUID
    ) async throws -> RelayJobResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let url = try endpointURL(baseURL: baseURL, path: "/v1/jobs/\(jobId.uuidString)")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await performJSONRequest(req, responseType: RelayJobResponse.self)
    }

    public func listJobs(
        baseURL: String,
        bearerToken: String,
        status: RelayJobStatus? = nil,
        limit: Int? = nil
    ) async throws -> RelayJobsListResponse {
        let token = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SyncError.missingBearerToken }

        let base = try endpointURL(baseURL: baseURL, path: "/v1/jobs")
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        var queryItems: [URLQueryItem] = []
        if let status {
            queryItems.append(URLQueryItem(name: "status", value: status.rawValue))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(max(1, limit))))
        }
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        guard let url = components?.url else {
            throw SyncError.invalidWorkerURL(baseURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await performJSONRequest(req, responseType: RelayJobsListResponse.self)
    }

    // MARK: - Transport Helper

    private func performJSONRequest<Response: Decodable>(
        _ request: URLRequest,
        responseType: Response.Type
    ) async throws -> Response {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SyncError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SyncError.networkError("Received non-HTTP response.")
        }

        switch http.statusCode {
        case 200...299:
            break
        case 401, 403:
            throw SyncError.unauthorized
        case 413:
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SyncError.payloadTooLarge(body)
        default:
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SyncError.httpError(http.statusCode, body)
        }

        do {
            return try SyncDateCodec.makeDecoder().decode(Response.self, from: data)
        } catch {
            throw SyncError.decodingError(error.localizedDescription)
        }
    }
}
