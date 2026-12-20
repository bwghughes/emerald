import Foundation
import Testing
@testable import EmeraldCore
@testable import EmeraldMCP
@testable import GmailEngine

@Suite("GmailEngine & Multi-Bot Gmail MCP Tests")
struct GmailMCPTests {
    @Test("GoogleDesktopCredentialsFile parses standard Google Cloud Desktop OAuth JSON")
    func parseGoogleCredentialsJSON() throws {
        let json = """
        {
          "installed": {
            "client_id": "1234567890-abc.apps.googleusercontent.com",
            "project_id": "my-emerald-mail",
            "auth_uri": "https://accounts.google.com/o/oauth2/auth",
            "token_uri": "https://oauth2.googleapis.com/token",
            "client_secret": "GOCSPX-testsecret123",
            "redirect_uris": ["http://localhost"]
          }
        }
        """
        let parsed = try GoogleDesktopCredentialsFile.parse(data: Data(json.utf8))
        #expect(parsed.clientID == "1234567890-abc.apps.googleusercontent.com")
        #expect(parsed.clientSecret == "GOCSPX-testsecret123")
    }

    @Test("GmailMIME encodes/decodes base64url, strips HTML, and builds threaded RFC 2822 raw messages")
    func mimeHelpers() throws {
        let sample = "Hello £12.50 — Workspace & Personal!"
        let encoded = GmailMIME.encodeBase64URL(Data(sample.utf8))
        #expect(!encoded.contains("+"))
        #expect(!encoded.contains("/"))
        #expect(!encoded.contains("="))
        let decoded = try #require(GmailMIME.decodeBase64URL(encoded))
        #expect(String(data: decoded, encoding: .utf8) == sample)

        let html = "<html><head><style>.a{color:red}</style></head><body><p>Hi Ben,</p><p>Invoice &pound;42.00 due.</p></body></html>"
        let plain = GmailMIME.stripHTML(html)
        #expect(plain.contains("Hi Ben,"))
        #expect(plain.contains("Invoice £42.00 due."))
        #expect(!plain.contains("color:red"))

        let rawB64 = GmailMIME.buildRawMessageBase64URL(
            to: "alice@acme.com",
            subject: "Re: Q4 Budget — £50k",
            body: "Looks good!",
            cc: "bob@acme.com",
            inReplyTo: "<msg1@acme.com>",
            references: "<msg0@acme.com> <msg1@acme.com>"
        )
        let rawData = try #require(GmailMIME.decodeBase64URL(rawB64))
        let rawText = try #require(String(data: rawData, encoding: .utf8))
        #expect(rawText.contains("To: alice@acme.com"))
        #expect(rawText.contains("Cc: bob@acme.com"))
        #expect(rawText.contains("In-Reply-To: <msg1@acme.com>"))
        #expect(rawText.contains("References: <msg0@acme.com> <msg1@acme.com>"))
        #expect(rawText.contains("Subject: =?UTF-8?B?"))
        #expect(rawText.contains("Looks good!"))
    }

    @Test("GmailOAuthClient builds RFC 8252 PKCE URL with hd= for Google Workspace accounts")
    func oauthAuthorizationURL() throws {
        let pkce = GmailPKCEChallenge()
        let url = try GmailOAuthClient.buildAuthorizationURL(
            clientID: "client-id.apps.googleusercontent.com",
            redirectURI: "http://127.0.0.1:54321/callback",
            scopes: GmailAccessMode.readAndDraft.oauthScopes,
            pkce: pkce,
            hostedDomain: "acme.com",
            loginHint: "ben@acme.com"
        )
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let map = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })

        #expect(map["client_id"] == "client-id.apps.googleusercontent.com")
        #expect(map["redirect_uri"] == "http://127.0.0.1:54321/callback")
        #expect(map["code_challenge"] == pkce.codeChallenge)
        #expect(map["code_challenge_method"] == "S256")
        #expect(map["access_type"] == "offline")
        #expect(map["prompt"] == "consent select_account")
        #expect(map["hd"] == "acme.com")
        #expect(map["login_hint"] == "ben@acme.com")
        #expect(map["scope"]?.contains("gmail.readonly") == true)
        #expect(map["scope"]?.contains("gmail.compose") == true)
    }

    @Test("GmailAccountRegistry enforces per-bot allowedAccountIDs isolation between Workspace and Personal")
    func registryAccountIsolation() async throws {
        let personalID = UUID()
        let workID = UUID()

        let personal = GmailAccountConfig(
            id: personalID,
            label: "Personal",
            emailAddress: "ben@gmail.com",
            accountType: .personal,
            accessMode: .readOnly
        )
        let work = GmailAccountConfig(
            id: workID,
            label: "Work",
            emailAddress: "ben@acme.com",
            accountType: .workspace,
            hostedDomain: "acme.com",
            accessMode: .readAndDraft
        )
        let dummyCreds = GmailOAuthCredentials(clientID: "cid", refreshToken: "rt-123")

        let registry = GmailAccountRegistry(payloads: [
            GmailRuntimeAccountPayload(config: personal, credentials: dummyCreds),
            GmailRuntimeAccountPayload(config: work, credentials: dummyCreds)
        ])

        // Full access (Mail bot) sees both accounts
        let allClients = await registry.authorizedClients(allowedAccountIDs: nil)
        #expect(allClients.count == 2)

        // Work-only bot sees only Workspace account
        let workOnly: Set<UUID> = [workID]
        let scopedClients = await registry.authorizedClients(allowedAccountIDs: workOnly)
        #expect(scopedClients.count == 1)
        #expect(scopedClients.first?.config.emailAddress == "ben@acme.com")

        // Attempting to resolve "Personal" from Work-only bot throws accountAccessDenied
        do {
            _ = try await registry.resolveClient(selector: "Personal", allowedAccountIDs: workOnly)
            Issue.record("Expected accountAccessDenied when Work-only bot accesses Personal account")
        } catch let err as GmailError {
            if case .accountAccessDenied = err {
                // Expected
            } else {
                Issue.record("Expected accountAccessDenied, got: \(err)")
            }
        }
    }

    @Test("Live GmailMCPServer (Swift MCP SDK 1.0 + Generable) responds over stdio and enforces bot account scopes")
    func liveGmailMCPServerStdio() async throws {
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(".build/debug/GmailMCPServer"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(".build/arm64-apple-macosx/debug/GmailMCPServer")
        ]
        guard let binURL = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return
        }

        let personalID = UUID()
        let workID = UUID()
        let payloads = [
            GmailRuntimeAccountPayload(
                config: GmailAccountConfig(
                    id: personalID,
                    label: "Personal",
                    emailAddress: "ben@gmail.com",
                    accountType: .personal,
                    accessMode: .readOnly
                ),
                credentials: GmailOAuthCredentials(clientID: "cid-personal", refreshToken: "rt-personal")
            ),
            GmailRuntimeAccountPayload(
                config: GmailAccountConfig(
                    id: workID,
                    label: "Work",
                    emailAddress: "ben@acme.com",
                    accountType: .workspace,
                    hostedDomain: "acme.com",
                    accessMode: .readAndDraft
                ),
                credentials: GmailOAuthCredentials(clientID: "cid-work", refreshToken: "rt-work")
            )
        ]

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let accountsJSON = try #require(String(data: enc.encode(payloads), encoding: .utf8))

        let config = MCPServerConfig(
            name: "google-mail",
            enabled: true,
            transport: .stdio,
            command: binURL.path,
            args: [],
            env: ["GMAIL_ACCOUNTS_JSON": accountsJSON],
            approvalOverride: .autoApprove
        )

        let client = MCPClient(config: config) { _ in }
        let summary = try await client.connectAndDiscover()
        defer { Task { await client.disconnect() } }

        #expect(summary.serverName == "emerald-gmail")
        let toolNames = Set(summary.tools.map(\.name))
        #expect(toolNames.contains("list_gmail_accounts"))
        #expect(toolNames.contains("check_gmail_connection"))
        #expect(toolNames.contains("list_gmail_labels"))
        #expect(toolNames.contains("search_gmail_messages"))
        #expect(toolNames.contains("get_gmail_message"))
        #expect(toolNames.contains("get_gmail_thread"))
        #expect(toolNames.contains("create_gmail_draft"))
        #expect(toolNames.contains("send_gmail_message"))
        #expect(toolNames.contains("modify_gmail_labels"))
        #expect(summary.resources.contains(where: { $0.uri == "gmail://accounts" }))
        #expect(summary.prompts.contains(where: { $0.name == "morning_inbox_triage" }))

        // Calling list_gmail_accounts scoped ONLY to the Workspace account must hide Personal
        let scopedResult = try await client.callTool(
            name: "list_gmail_accounts",
            arguments: .object([
                "_allowed_account_ids": .string(workID.uuidString)
            ])
        )
        #expect(!scopedResult.isError)
        #expect(scopedResult.text.contains("ben@acme.com"))
        #expect(!scopedResult.text.contains("ben@gmail.com"))
    }
}
