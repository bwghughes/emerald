import Foundation
import Security
import EmeraldLLM
import EmeraldMCP

// MARK: - AppState Streamable HTTP / SSE MCP Gateway Wiring (macOS Host & iOS Client)

extension AppState {

    /// Returns the local LAN gateway URL on macOS (e.g. `http://192.168.0.59:8780`),
    /// or the configured remote gateway URL on iOS.
    public var localMCPGatewayURL: String {
        #if os(macOS)
        let host = MCPStreamableHTTPGateway.localLANIPv4Address() ?? "127.0.0.1"
        let port = mcpGatewayServer?.actualPort.map(Int.init) ?? settings.mcpGateway.gatewayPort
        return "http://\(host):\(port)"
        #else
        return MCPManager.normalizeGatewayBaseURL(settings.mcpGateway.remoteGatewayURL)
        #endif
    }

    // MARK: - Keychain Bearer Token Management

    public func saveMCPGatewayToken(_ token: String) throws {
        try KeychainStore.saveSecret(token, account: KeychainStore.mcpGatewayTokenAccount)
        let saved = KeychainStore.readSecret(account: KeychainStore.mcpGatewayTokenAccount)
        setHasMCPGatewayToken(saved != nil)
        #if os(macOS)
        mcpGatewayServer?.updateBearerToken(saved)
        #endif
    }

    public func clearMCPGatewayToken() {
        KeychainStore.deleteSecret(account: KeychainStore.mcpGatewayTokenAccount)
        setHasMCPGatewayToken(false)
        #if os(macOS)
        mcpGatewayServer?.updateBearerToken(nil)
        #endif
    }

    public func readMCPGatewayToken() -> String? {
        KeychainStore.readSecret(account: KeychainStore.mcpGatewayTokenAccount)
    }

    public func mcpGatewayTokenMaskedPreview() -> String? {
        KeychainStore.maskedPreview(account: KeychainStore.mcpGatewayTokenAccount)
    }

    /// Generates a cryptographically secure 32-byte URL-safe Bearer secret and stores it in Keychain.
    @discardableResult
    public func generateMCPGatewayToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Failed to generate random gateway token (OSStatus \(status))"]
            )
        }
        let token = Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        try saveMCPGatewayToken(token)
        return token
    }

    // MARK: - macOS Streamable HTTP / SSE Gateway Lifecycle

    /// Starts, restarts, or stops the macOS Streamable HTTP / SSE MCP Gateway based on `settings.mcpGateway`.
    /// No-op on iOS.
    public func syncMacMCPGateway() async {
        #if os(macOS)
        guard settings.mcpGateway.enableMacGateway else {
            mcpGatewayServer?.stop()
            mcpGatewayServer = nil
            setMCPGatewayRunning(false, message: nil)
            return
        }

        let requestedPort = UInt16(clamping: min(max(1024, settings.mcpGateway.gatewayPort), 65535))
        let bearerToken = KeychainStore.readSecret(account: KeychainStore.mcpGatewayTokenAccount)

        if let existing = mcpGatewayServer, existing.isRunning, existing.actualPort == requestedPort {
            existing.updateBearerToken(bearerToken)
            let exposedCount = mcpManager.connectedGatewayServers.count
            setMCPGatewayRunning(
                true,
                message: "Listening on :\(requestedPort) · \(exposedCount) server\(exposedCount == 1 ? "" : "s") exposed"
            )
            return
        }

        mcpGatewayServer?.stop()
        mcpGatewayServer = nil

        let gateway = MCPStreamableHTTPGateway(
            mcpManager: mcpManager,
            port: requestedPort,
            bearerToken: bearerToken
        )
        do {
            try await gateway.start()
            mcpGatewayServer = gateway
            let boundPort = gateway.actualPort ?? requestedPort
            let exposedCount = mcpManager.connectedGatewayServers.count
            setMCPGatewayRunning(
                true,
                message: "Listening on :\(boundPort) · \(exposedCount) server\(exposedCount == 1 ? "" : "s") exposed"
            )

            // Seed remoteGatewayURL once so Cloudflare Sync shares the Mac's LAN gateway URL to iPhone/iPad
            if settings.mcpGateway.remoteGatewayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                settings.mcpGateway.remoteGatewayURL = localMCPGatewayURL
                saveSettings()
            }
        } catch {
            gateway.stop()
            setMCPGatewayRunning(false, message: "Gateway error: \(error.localizedDescription)")
        }
        #endif
    }

    // MARK: - Remote Streamable HTTP / SSE Gateway Discovery & Connection (iOS & Remote Mac)

    /// Discovers connected MCP servers on a remote Mac Streamable HTTP / SSE Gateway (`GET /mcp/servers`)
    /// and connects each one natively over Streamable HTTP / SSE (`.http` transport — zero stdio).
    public func connectRemoteMCPGateway() async -> Result<[RemoteMCPGatewayServerInfo], Error> {
        let baseURL = MCPManager.normalizeGatewayBaseURL(settings.mcpGateway.remoteGatewayURL)
        guard !baseURL.isEmpty else {
            let err = MCPTransportError.invalidConfiguration("Remote MCP Gateway URL is empty.")
            setMCPGatewayRunning(isMCPGatewayRunning, message: err.localizedDescription)
            return .failure(err)
        }

        let bearerToken = KeychainStore.readSecret(account: KeychainStore.mcpGatewayTokenAccount)
        do {
            let discovered = try await mcpManager.fetchRemoteGatewayServers(
                baseURL: baseURL,
                bearerToken: bearerToken
            )

            var headers: [String: String] = [:]
            if let token = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
                headers["Authorization"] = "Bearer \(token)"
            }

            for server in discovered {
                let path = server.endpointPath.hasPrefix("/") ? server.endpointPath : "/" + server.endpointPath
                let config = MCPServerConfig(
                    name: server.name,
                    enabled: true,
                    transport: .http,
                    url: baseURL + path,
                    headers: headers,
                    approvalOverride: .inheritGlobal
                )
                await mcpManager.upsertManagedServer(config)
            }

            let count = discovered.count
            setMCPGatewayRunning(
                isMCPGatewayRunning,
                message: count == 0
                    ? "Gateway reachable, but no MCP servers are currently connected on Mac."
                    : "Connected \(count) Streamable HTTP / SSE server\(count == 1 ? "" : "s")"
            )
            return .success(discovered)
        } catch {
            setMCPGatewayRunning(
                isMCPGatewayRunning,
                message: "Gateway connection failed: \(error.localizedDescription)"
            )
            return .failure(error)
        }
    }
}
