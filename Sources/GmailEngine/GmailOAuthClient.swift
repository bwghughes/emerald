import Foundation
import CryptoKit
#if os(macOS)
import Darwin
import AppKit
#endif

// MARK: - PKCE & Google OAuth 2.0 Client (Desktop Loopback + Cross-Platform Token Refresh)

public struct GmailPKCEChallenge: Sendable {
    public let codeVerifier: String
    public let codeChallenge: String
    public let state: String

    public init() {
        var verifierBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, verifierBytes.count, &verifierBytes)
        let verifier = GmailMIME.encodeBase64URL(Data(verifierBytes))
        let hash = SHA256.hash(data: Data(verifier.utf8))
        let challenge = GmailMIME.encodeBase64URL(Data(hash))

        var stateBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, stateBytes.count, &stateBytes)
        let stateToken = GmailMIME.encodeBase64URL(Data(stateBytes))

        self.codeVerifier = verifier
        self.codeChallenge = challenge
        self.state = stateToken
    }
}

public struct GmailOAuthClient: Sendable {
    public static let authorizationEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenEndpoint = "https://oauth2.googleapis.com/token"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Builds the Google OAuth 2.0 authorization URL supporting both Personal Gmail and Google Workspace (`hd=`).
    public static func buildAuthorizationURL(
        clientID: String,
        redirectURI: String,
        scopes: [String],
        pkce: GmailPKCEChallenge,
        hostedDomain: String? = nil,
        loginHint: String? = nil
    ) throws -> URL {
        let cleanClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanClientID.isEmpty else {
            throw GmailError.missingClientID
        }
        var components = URLComponents(string: authorizationEndpoint)!
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "client_id", value: cleanClientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent select_account"),
            URLQueryItem(name: "include_granted_scopes", value: "true"),
            URLQueryItem(name: "code_challenge", value: pkce.codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state)
        ]
        if let hd = hostedDomain?.trimmingCharacters(in: .whitespacesAndNewlines), !hd.isEmpty {
            queryItems.append(URLQueryItem(name: "hd", value: hd))
        }
        if let hint = loginHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            queryItems.append(URLQueryItem(name: "login_hint", value: hint))
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw GmailError.oauthFailed("Could not construct Google OAuth URL.")
        }
        return url
    }

    /// Exchanges an authorization code for access + refresh tokens.
    public func exchangeAuthorizationCode(
        code: String,
        clientID: String,
        clientSecret: String,
        redirectURI: String,
        codeVerifier: String,
        requestedScopes: [String]
    ) async throws -> GmailOAuthCredentials {
        var params: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            "redirect_uri": redirectURI,
            "code_verifier": codeVerifier
        ]
        let cleanSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSecret.isEmpty {
            params["client_secret"] = cleanSecret
        }

        let response = try await postForm(to: Self.tokenEndpoint, params: params)
        let expiresAt = response.expires_in.map { Date().addingTimeInterval(TimeInterval($0)) }
        let scopes = response.scope?.split(separator: " ").map(String.init) ?? requestedScopes

        return GmailOAuthCredentials(
            clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: cleanSecret,
            refreshToken: response.refresh_token ?? "",
            accessToken: response.access_token,
            accessTokenExpiresAt: expiresAt,
            grantedScopes: scopes
        )
    }

    /// Refreshes an expired access token using the stored `refresh_token`.
    public func refreshAccessToken(credentials: GmailOAuthCredentials) async throws -> GmailOAuthCredentials {
        let cleanRefresh = credentials.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRefresh.isEmpty else {
            throw GmailError.tokenRefreshFailed("No refresh token stored.")
        }
        var params: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": cleanRefresh,
            "client_id": credentials.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        let cleanSecret = credentials.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSecret.isEmpty {
            params["client_secret"] = cleanSecret
        }

        do {
            let response = try await postForm(to: Self.tokenEndpoint, params: params)
            let expiresAt = response.expires_in.map { Date().addingTimeInterval(TimeInterval($0)) }
            let scopes = response.scope?.split(separator: " ").map(String.init) ?? credentials.grantedScopes

            return GmailOAuthCredentials(
                clientID: credentials.clientID,
                clientSecret: credentials.clientSecret,
                refreshToken: response.refresh_token ?? credentials.refreshToken,
                accessToken: response.access_token,
                accessTokenExpiresAt: expiresAt,
                grantedScopes: scopes
            )
        } catch {
            throw GmailError.tokenRefreshFailed(error.localizedDescription)
        }
    }

    #if os(macOS)
    /// Runs a full interactive Desktop OAuth 2.0 + PKCE flow via an ephemeral `127.0.0.1` loopback listener.
    public func authorizeInteractiveDesktop(
        clientID: String,
        clientSecret: String,
        accessMode: GmailAccessMode,
        hostedDomain: String? = nil,
        loginHint: String? = nil,
        timeoutSeconds: TimeInterval = 240
    ) async throws -> GmailOAuthCredentials {
        let pkce = GmailPKCEChallenge()
        let listener = try LoopbackOAuthListener()
        let redirectURI = "http://127.0.0.1:\(listener.port)/callback"
        let authURL = try Self.buildAuthorizationURL(
            clientID: clientID,
            redirectURI: redirectURI,
            scopes: accessMode.oauthScopes,
            pkce: pkce,
            hostedDomain: hostedDomain,
            loginHint: loginHint
        )

        _ = await MainActor.run {
            NSWorkspace.shared.open(authURL)
        }

        let callback = try await listener.waitForCallback(timeoutSeconds: timeoutSeconds)
        if let err = callback.error {
            if err == "access_denied" {
                throw GmailError.oauthCancelled
            }
            throw GmailError.oauthFailed(callback.errorDescription ?? err)
        }
        guard callback.state == pkce.state else {
            throw GmailError.oauthFailed("OAuth state mismatch (possible interrupted sign-in).")
        }
        guard let code = callback.code, !code.isEmpty else {
            throw GmailError.oauthFailed("Google did not return an authorization code.")
        }

        return try await exchangeAuthorizationCode(
            code: code,
            clientID: clientID,
            clientSecret: clientSecret,
            redirectURI: redirectURI,
            codeVerifier: pkce.codeVerifier,
            requestedScopes: accessMode.oauthScopes
        )
    }
    #endif

    // MARK: - Token Endpoint Request

    private struct OAuthTokenResponse: Decodable {
        let access_token: String
        let expires_in: Int?
        let refresh_token: String?
        let scope: String?
        let token_type: String?
    }

    private struct OAuthErrorResponse: Decodable {
        let error: String?
        let error_description: String?
    }

    private func postForm(to endpoint: String, params: [String: String]) async throws -> OAuthTokenResponse {
        guard let url = URL(string: endpoint) else {
            throw GmailError.oauthFailed("Invalid token endpoint URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30

        let encoded = params
            .sorted(by: { $0.key < $1.key })
            .map { key, value in
                "\(urlFormEncode(key))=\(urlFormEncode(value))"
            }
            .joined(separator: "&")
        request.httpBody = Data(encoded.utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GmailError.invalidResponse("No HTTP response from Google OAuth token endpoint.")
        }
        guard (200...299).contains(http.statusCode) else {
            if let errObj = try? JSONDecoder().decode(OAuthErrorResponse.self, from: data) {
                let msg = [errObj.error, errObj.error_description].compactMap { $0 }.joined(separator: ": ")
                throw GmailError.oauthFailed(msg.isEmpty ? "HTTP \(http.statusCode)" : msg)
            }
            let body = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw GmailError.oauthFailed(body)
        }
        return try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
    }

    private func urlFormEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }
}

#if os(macOS)
// MARK: - Ephemeral 127.0.0.1 Loopback OAuth Callback Listener (RFC 8252)

private struct LoopbackCallbackResult: Sendable {
    let code: String?
    let state: String?
    let error: String?
    let errorDescription: String?
}

private final class LoopbackOAuthListener: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw GmailError.loopbackServerFailed("socket() failed (errno \(errno))")
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // OS picks an ephemeral free port
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            close(fd)
            throw GmailError.loopbackServerFailed("bind() failed (errno \(errno))")
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &boundLen)
            }
        }
        guard nameRes == 0 else {
            close(fd)
            throw GmailError.loopbackServerFailed("getsockname() failed")
        }

        guard listen(fd, 4) == 0 else {
            close(fd)
            throw GmailError.loopbackServerFailed("listen() failed (errno \(errno))")
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    func waitForCallback(timeoutSeconds: TimeInterval) async throws -> LoopbackCallbackResult {
        let fd = self.listenFD
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { close(fd) }

                    var tv = timeval()
                    tv.tv_sec = Int(max(5, timeoutSeconds))
                    tv.tv_usec = 0
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

                    // Loop briefly so favicon requests don't consume the callback
                    let deadline = Date().addingTimeInterval(timeoutSeconds)
                    while Date() < deadline {
                        var clientAddr = sockaddr_in()
                        var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                        let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                                accept(fd, sa, &clientLen)
                            }
                        }
                        if clientFD < 0 {
                            continuation.resume(throwing: GmailError.oauthFailed("Timed out waiting for Google sign-in callback."))
                            return
                        }

                        var buffer = [UInt8](repeating: 0, count: 8192)
                        let bytesRead = recv(clientFD, &buffer, buffer.count, 0)
                        guard bytesRead > 0,
                              let rawRequest = String(bytes: buffer[0..<bytesRead], encoding: .utf8),
                              let requestLine = rawRequest.split(separator: "\r\n").first else {
                            close(clientFD)
                            continue
                        }

                        let parts = requestLine.split(separator: " ")
                        guard parts.count >= 2 else {
                            close(clientFD)
                            continue
                        }
                        let pathAndQuery = String(parts[1])
                        guard pathAndQuery.hasPrefix("/callback") else {
                            let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                            _ = notFound.withCString { send(clientFD, $0, strlen($0), 0) }
                            close(clientFD)
                            continue
                        }

                        let comps = URLComponents(string: "http://127.0.0.1\(pathAndQuery)")
                        let items = comps?.queryItems ?? []
                        let code = items.first(where: { $0.name == "code" })?.value
                        let state = items.first(where: { $0.name == "state" })?.value
                        let err = items.first(where: { $0.name == "error" })?.value
                        let errDesc = items.first(where: { $0.name == "error_description" })?.value

                        let html = Self.responseHTML(succeeded: err == nil && code != nil, error: errDesc ?? err)
                        let httpResp = """
                        HTTP/1.1 200 OK\r
                        Content-Type: text/html; charset=utf-8\r
                        Content-Length: \(html.utf8.count)\r
                        Connection: close\r
                        \r
                        \(html)
                        """
                        _ = httpResp.withCString { send(clientFD, $0, strlen($0), 0) }
                        close(clientFD)

                        continuation.resume(returning: LoopbackCallbackResult(
                            code: code,
                            state: state,
                            error: err,
                            errorDescription: errDesc
                        ))
                        return
                    }

                    continuation.resume(throwing: GmailError.oauthFailed("Timed out waiting for Google sign-in."))
                }
            }
        } onCancel: {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    private static func responseHTML(succeeded: Bool, error: String?) -> String {
        let title = succeeded ? "Gmail Connected to Emerald" : "Google Sign-In Issue"
        let subtitle = succeeded
            ? "Your Google account is authorized and stored securely in macOS Keychain. You can close this tab and return to Emerald."
            : "Authorization did not complete: \(error ?? "Unknown error"). You can close this tab and try again in Emerald."
        let accent = succeeded ? "#12B886" : "#E03131"
        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8" />
          <title>\(title)</title>
          <style>
            body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #0f1412; color: #f1f5f3; display: flex; align-items: center; justify-content: center; height: 100vh; margin: 0; }
            .card { background: #18211e; border: 1px solid rgba(255,255,255,0.1); border-radius: 16px; padding: 32px 36px; max-width: 440px; text-align: center; box-shadow: 0 20px 50px rgba(0,0,0,0.4); }
            .badge { width: 48px; height: 48px; border-radius: 14px; background: \(accent); color: white; font-size: 24px; line-height: 48px; margin: 0 auto 16px; }
            h1 { font-size: 20px; margin: 0 0 10px; }
            p { font-size: 14px; line-height: 1.5; color: #b7c4bf; margin: 0; }
          </style>
        </head>
        <body>
          <div class="card">
            <div class="badge">\(succeeded ? "✓" : "!")</div>
            <h1>\(title)</h1>
            <p>\(subtitle)</p>
          </div>
        </body>
        </html>
        """
    }
}
#endif
