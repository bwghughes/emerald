#if os(macOS)
import Foundation
import Network
import Darwin

/// Lightweight zero-dependency macOS HTTP/1.1 + SSE MCP Gateway built on `Network.framework`.
/// Exposes every connected MCP server in `MCPManager` (including local stdio servers like
/// `starling-banking` and `google-mail`) over both **MCP 2025-03-26 Streamable HTTP (`POST /mcp/<name>`)**
/// and **Legacy MCP SSE (`GET /mcp/<name>/sse` + `POST /mcp/<name>/messages?sessionId=...`)**.
public final class MCPStreamableHTTPGateway: @unchecked Sendable {
    private struct State {
        var listener: NWListener?
        var actualPort: UInt16?
        var isRunning: Bool = false
        var bearerToken: String?
        var streamableSessions: Set<String> = []
        var legacySSESessions: [String: (serverName: String, connection: NWConnection)] = [:]
        var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    }

    private let mcpManager: MCPManager
    private let requestedPort: UInt16
    private let queue = DispatchQueue(label: "com.emerald.mcp.gateway", qos: .userInitiated)
    private let lock = NSLock()
    private var state: State

    public init(
        mcpManager: MCPManager,
        port: UInt16 = 8780,
        bearerToken: String? = nil
    ) {
        self.mcpManager = mcpManager
        self.requestedPort = port
        let trimmedToken = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.state = State(bearerToken: (trimmedToken?.isEmpty == false) ? trimmedToken : nil)
    }

    private final class OnceContinuationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?

        init(_ continuation: CheckedContinuation<Void, Error>) {
            self.continuation = continuation
        }

        func resume(with result: Result<Void, Error>) {
            let cont: CheckedContinuation<Void, Error>? = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            cont?.resume(with: result)
        }
    }

    @discardableResult
    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.withLock { body(&state) }
    }

    public var actualPort: UInt16? {
        withState { $0.actualPort }
    }

    public var isRunning: Bool {
        withState { $0.isRunning }
    }

    public func updateBearerToken(_ token: String?) {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        withState { $0.bearerToken = (trimmed?.isEmpty == false) ? trimmed : nil }
    }

    /// Starts listening on the configured TCP port (`0` selects an ephemeral OS-assigned port)
    /// and returns once the listener is `.ready` and `actualPort` is populated.
    public func start() async throws {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true

        let listener: NWListener
        if requestedPort == 0 {
            listener = try NWListener(using: params)
        } else if let nwPort = NWEndpoint.Port(rawValue: requestedPort) {
            listener = try NWListener(using: params, on: nwPort)
        } else {
            throw MCPTransportError.invalidConfiguration("Invalid MCP gateway port: \(requestedPort)")
        }

        withState { $0.listener = listener }

        listener.newConnectionHandler = { [weak self] connection in
            self?.acceptConnection(connection)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = OnceContinuationBox(continuation)

            listener.stateUpdateHandler = { [weak self] newState in
                switch newState {
                case .ready:
                    let boundPort = listener.port?.rawValue
                    self?.withState {
                        $0.actualPort = boundPort
                        $0.isRunning = true
                    }
                    box.resume(with: .success(()))
                case .failed(let err):
                    self?.withState {
                        $0.isRunning = false
                        $0.actualPort = nil
                    }
                    box.resume(with: .failure(err))
                case .cancelled:
                    self?.withState {
                        $0.isRunning = false
                        $0.actualPort = nil
                    }
                    box.resume(with: .failure(MCPTransportError.connectionClosed("MCP gateway listener cancelled")))
                default:
                    break
                }
            }

            listener.start(queue: queue)
        }
    }

    public func stop() {
        let (listener, connections, sseConnections) = withState { s -> (NWListener?, [NWConnection], [NWConnection]) in
            let l = s.listener
            let c = Array(s.activeConnections.values)
            let sse = s.legacySSESessions.values.map(\.connection)
            s.listener = nil
            s.actualPort = nil
            s.isRunning = false
            s.streamableSessions.removeAll()
            s.legacySSESessions.removeAll()
            s.activeConnections.removeAll()
            return (l, c, sse)
        }

        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()

        for conn in connections {
            conn.cancel()
        }
        for conn in sseConnections {
            conn.cancel()
        }
    }

    /// Finds the primary non-loopback LAN IPv4 address (`en0`, `en1`, etc.) so macOS UI can display
    /// a copyable URL such as `http://192.168.0.59:8780` for iOS clients.
    public static func localLANIPv4Address() -> String? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return nil
        }
        defer { freeifaddrs(ifaddrPtr) }

        var candidates: [(name: String, ip: String, priority: Int)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ptr = cursor {
            let iface = ptr.pointee
            cursor = iface.ifa_next

            let flags = Int32(iface.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = iface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }

            let ip = hostname.withUnsafeBufferPointer { buf -> String in
                let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                return String(decoding: bytes, as: UTF8.self)
            }
            guard !ip.isEmpty, !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") else { continue }

            let name = String(cString: iface.ifa_name)
            let priority: Int
            if name == "en0" {
                priority = 0
            } else if name == "en1" {
                priority = 1
            } else if name.hasPrefix("en") {
                priority = 2
            } else if name.hasPrefix("bridge") {
                priority = 3
            } else {
                priority = 4
            }
            candidates.append((name: name, ip: ip, priority: priority))
        }

        return candidates.sorted {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return $0.name < $1.name
        }.first?.ip
    }

    // MARK: - Connection & HTTP/1.1 Parsing

    private struct ParsedHTTPRequest: Sendable {
        var method: String
        var path: String
        var queryItems: [String: String]
        var headers: [String: String] // lowercased keys
        var body: Data
    }

    private func acceptConnection(_ connection: NWConnection) {
        let connID = ObjectIdentifier(connection)
        withState { $0.activeConnections[connID] = connection }

        connection.stateUpdateHandler = { [weak self] connState in
            switch connState {
            case .failed, .cancelled:
                self?.removeConnection(connID)
            default:
                break
            }
        }

        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func removeConnection(_ connID: ObjectIdentifier) {
        withState { _ = $0.activeConnections.removeValue(forKey: connID) }
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                _ = error
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            if accumulated.count > 10 * 1024 * 1024 {
                self.sendSimpleResponse(
                    on: connection,
                    status: "413 Payload Too Large",
                    contentType: "application/json; charset=utf-8",
                    body: Data(#"{"error":"payload_too_large"}"#.utf8)
                )
                return
            }

            switch self.tryParseHTTPRequest(from: accumulated) {
            case .complete(let req):
                Task { [weak self] in
                    await self?.handleRequest(req, on: connection)
                }
            case .incomplete:
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveHTTPRequest(on: connection, buffer: accumulated)
                }
            case .malformed:
                self.sendSimpleResponse(
                    on: connection,
                    status: "400 Bad Request",
                    contentType: "application/json; charset=utf-8",
                    body: Data(#"{"error":"bad_request"}"#.utf8)
                )
            }
        }
    }

    private enum ParseOutcome {
        case complete(ParsedHTTPRequest)
        case incomplete
        case malformed
    }

    private func tryParseHTTPRequest(from data: Data) -> ParseOutcome {
        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let headerRange = data.range(of: delimiter) else {
            return data.count > 65_536 ? .malformed : .incomplete
        }

        let headerData = data.subdata(in: data.startIndex..<headerRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .malformed
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .malformed }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return .malformed }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = val
            }
        }

        let rawBody = data.subdata(in: headerRange.upperBound..<data.endIndex)
        let body: Data

        if let transferEncoding = headers["transfer-encoding"]?.lowercased(),
           transferEncoding.contains("chunked") {
            guard let decoded = decodeChunkedBody(rawBody) else {
                return .incomplete
            }
            body = decoded
        } else if let contentLenStr = headers["content-length"],
                  let contentLength = Int(contentLenStr), contentLength >= 0 {
            guard rawBody.count >= contentLength else {
                return .incomplete
            }
            body = rawBody.prefix(contentLength)
        } else {
            body = rawBody
        }

        let components = URLComponents(string: "http://localhost" + (rawTarget.hasPrefix("/") ? rawTarget : "/" + rawTarget))
        let path = components?.percentEncodedPath ?? rawTarget
        var queryItems: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            queryItems[item.name] = item.value ?? ""
        }

        return .complete(ParsedHTTPRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            headers: headers,
            body: body
        ))
    }

    private func decodeChunkedBody(_ raw: Data) -> Data? {
        var result = Data()
        var idx = raw.startIndex
        let crlf = Data([0x0D, 0x0A])

        while true {
            guard let lineEnd = raw.range(of: crlf, in: idx..<raw.endIndex) else {
                return nil
            }
            let sizeLineData = raw.subdata(in: idx..<lineEnd.lowerBound)
            guard let sizeLine = String(data: sizeLineData, encoding: .utf8) else {
                return nil
            }
            let hexPart = sizeLine.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(hexPart, radix: 16) else {
                return nil
            }
            idx = lineEnd.upperBound
            if chunkSize == 0 {
                guard raw.distance(from: idx, to: raw.endIndex) >= 2 else { return nil }
                return result
            }
            guard raw.distance(from: idx, to: raw.endIndex) >= chunkSize + 2 else {
                return nil
            }
            let chunkEnd = raw.index(idx, offsetBy: chunkSize)
            result.append(raw.subdata(in: idx..<chunkEnd))
            idx = raw.index(chunkEnd, offsetBy: 2)
        }
    }

    // MARK: - Routing & Auth

    private func handleRequest(_ req: ParsedHTTPRequest, on connection: NWConnection) async {
        // CORS preflight
        if req.method == "OPTIONS" {
            sendSimpleResponse(
                on: connection,
                status: "204 No Content",
                contentType: nil,
                extraHeaders: [
                    "Access-Control-Allow-Origin": "*",
                    "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
                    "Access-Control-Allow-Headers": "Authorization, Content-Type, Accept, Mcp-Session-Id, MCP-Protocol-Version"
                ],
                body: Data()
            )
            return
        }

        guard req.path.hasPrefix("/mcp/") || req.path == "/mcp/servers" else {
            sendSimpleResponse(
                on: connection,
                status: "404 Not Found",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"not_found"}"#.utf8)
            )
            return
        }

        // Constant-time Bearer token check across all /mcp/* routes
        if !isAuthorized(headers: req.headers) {
            sendSimpleResponse(
                on: connection,
                status: "401 Unauthorized",
                contentType: "application/json; charset=utf-8",
                extraHeaders: [
                    "WWW-Authenticate": #"Bearer realm="emerald-mcp-gateway""#
                ],
                body: Data(#"{"error":"unauthorized"}"#.utf8)
            )
            return
        }

        // 1) GET /mcp/servers -> discovery response
        if req.method == "GET" && (req.path == "/mcp/servers" || req.path == "/mcp/servers/") {
            let servers = await MainActor.run { mcpManager.connectedGatewayServers }
            let payload = RemoteMCPGatewayDiscoveryResponse(
                ok: true,
                service: "emerald-mcp-gateway",
                servers: servers
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let body = (try? encoder.encode(payload)) ?? Data(#"{"ok":true,"service":"emerald-mcp-gateway","servers":[]}"#.utf8)
            sendSimpleResponse(
                on: connection,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                body: body
            )
            return
        }

        // Parse /mcp/<serverName>[/sse | /messages]
        let trimmedPrefix = String(req.path.dropFirst("/mcp/".count))
        let segments = trimmedPrefix.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let encodedServer = segments.first,
              let serverName = encodedServer.removingPercentEncoding,
              !serverName.isEmpty else {
            sendSimpleResponse(
                on: connection,
                status: "404 Not Found",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"missing_server_name"}"#.utf8)
            )
            return
        }

        let subroute = segments.count > 1 ? segments[1].lowercased() : nil

        // 2) Legacy SSE stream: GET /mcp/<serverName>/sse
        if req.method == "GET" && subroute == "sse" {
            await openLegacySSEStream(serverName: serverName, encodedServer: encodedServer, on: connection)
            return
        }

        // 3) Legacy SSE message POST: POST /mcp/<serverName>/messages?sessionId=<sid>
        if req.method == "POST" && subroute == "messages" {
            await handleLegacySSEPost(serverName: serverName, req: req, on: connection)
            return
        }

        // 4) Streamable HTTP session teardown: DELETE /mcp/<serverName>
        if req.method == "DELETE" && subroute == nil {
            if let sid = req.headers["mcp-session-id"] {
                withState { _ = $0.streamableSessions.remove(sid) }
            }
            sendSimpleResponse(
                on: connection,
                status: "204 No Content",
                contentType: nil,
                body: Data()
            )
            return
        }

        // 5) MCP 2025-03-26 Streamable HTTP: POST /mcp/<serverName>
        if req.method == "POST" && subroute == nil {
            await handleStreamableHTTPPost(serverName: serverName, req: req, on: connection)
            return
        }

        sendSimpleResponse(
            on: connection,
            status: "405 Method Not Allowed",
            contentType: "application/json; charset=utf-8",
            body: Data(#"{"error":"method_not_allowed"}"#.utf8)
        )
    }

    private func handleStreamableHTTPPost(
        serverName: String,
        req: ParsedHTTPRequest,
        on connection: NWConnection
    ) async {
        let isConnected = await MainActor.run {
            mcpManager.serverState(named: serverName)?.connectionState.isConnected == true
        }
        guard isConnected else {
            sendSimpleResponse(
                on: connection,
                status: "404 Not Found",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"server_not_connected"}"#.utf8)
            )
            return
        }

        let sessionID: String
        if let incomingSID = req.headers["mcp-session-id"], !incomingSID.isEmpty {
            sessionID = incomingSID
        } else {
            sessionID = UUID().uuidString.lowercased()
        }
        withState { $0.streamableSessions.insert(sessionID) }

        let rpcResponseData = await mcpManager.handleGatewayJSONRPC(serverName: serverName, requestData: req.body)

        let baseHeaders: [String: String] = [
            "Mcp-Session-Id": sessionID,
            "MCP-Protocol-Version": StreamableHTTPMCPTransport.protocolVersion
        ]

        // JSON-RPC notifications receive 202 Accepted with empty body.
        if rpcResponseData.isEmpty {
            sendSimpleResponse(
                on: connection,
                status: "202 Accepted",
                contentType: nil,
                extraHeaders: baseHeaders,
                body: Data()
            )
            return
        }

        let acceptHeader = (req.headers["accept"] ?? "").lowercased()
        if acceptHeader.contains("text/event-stream") {
            let jsonString = String(data: rpcResponseData, encoding: .utf8) ?? "{}"
            let sseBody = "event: message\ndata: \(jsonString)\n\n"
            sendStreamingSSEResponseAndClose(
                on: connection,
                extraHeaders: baseHeaders,
                ssePayload: Data(sseBody.utf8)
            )
        } else {
            sendSimpleResponse(
                on: connection,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                extraHeaders: baseHeaders,
                body: rpcResponseData
            )
        }
    }

    private func openLegacySSEStream(
        serverName: String,
        encodedServer: String,
        on connection: NWConnection
    ) async {
        let isConnected = await MainActor.run {
            mcpManager.serverState(named: serverName)?.connectionState.isConnected == true
        }
        guard isConnected else {
            sendSimpleResponse(
                on: connection,
                status: "404 Not Found",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"server_not_connected"}"#.utf8)
            )
            return
        }

        let sid = UUID().uuidString.lowercased()
        let connID = ObjectIdentifier(connection)

        withState { $0.legacySSESessions[sid] = (serverName: serverName, connection: connection) }

        connection.stateUpdateHandler = { [weak self] connState in
            switch connState {
            case .failed, .cancelled:
                self?.withState {
                    $0.legacySSESessions.removeValue(forKey: sid)
                    $0.activeConnections.removeValue(forKey: connID)
                }
            default:
                break
            }
        }

        let endpointPath = "/mcp/\(encodedServer)/messages?sessionId=\(sid)"
        let responseHeaders = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache",
            "Connection: keep-alive",
            "X-Accel-Buffering: no",
            "Mcp-Session-Id: \(sid)"
        ].joined(separator: "\r\n")
        let initialResponse = "\(responseHeaders)\r\n\r\nevent: endpoint\ndata: \(endpointPath)\n\n"

        connection.send(
            content: Data(initialResponse.utf8),
            contentContext: .defaultMessage,
            isComplete: false,
            completion: .contentProcessed { [weak self] err in
                if err != nil {
                    self?.withState { _ = $0.legacySSESessions.removeValue(forKey: sid) }
                    connection.cancel()
                }
            }
        )
    }

    private func handleLegacySSEPost(
        serverName: String,
        req: ParsedHTTPRequest,
        on connection: NWConnection
    ) async {
        guard let sid = req.queryItems["sessionId"] ?? req.queryItems["sessionid"],
              !sid.isEmpty else {
            sendSimpleResponse(
                on: connection,
                status: "400 Bad Request",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"missing_session_id"}"#.utf8)
            )
            return
        }

        let entry = withState { $0.legacySSESessions[sid] }

        guard let entry, entry.serverName == serverName else {
            sendSimpleResponse(
                on: connection,
                status: "404 Not Found",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"unknown_sse_session"}"#.utf8)
            )
            return
        }

        let rpcResponseData = await mcpManager.handleGatewayJSONRPC(serverName: serverName, requestData: req.body)

        if !rpcResponseData.isEmpty {
            let jsonString = String(data: rpcResponseData, encoding: .utf8) ?? "{}"
            let sseEvent = "event: message\ndata: \(jsonString)\n\n"
            entry.connection.send(
                content: Data(sseEvent.utf8),
                contentContext: .defaultMessage,
                isComplete: false,
                completion: .contentProcessed { _ in }
            )
        }

        sendSimpleResponse(
            on: connection,
            status: "202 Accepted",
            contentType: nil,
            body: Data()
        )
    }

    // MARK: - HTTP Response Helpers

    private func sendSimpleResponse(
        on connection: NWConnection,
        status: String,
        contentType: String?,
        extraHeaders: [String: String] = [:],
        body: Data
    ) {
        var lines: [String] = ["HTTP/1.1 \(status)"]
        if let contentType {
            lines.append("Content-Type: \(contentType)")
        }
        lines.append("Content-Length: \(body.count)")
        lines.append("Connection: close")
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k): \(v)")
        }

        var responseData = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        responseData.append(body)

        connection.send(
            content: responseData,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { _ in
                connection.cancel()
            }
        )
    }

    private func sendStreamingSSEResponseAndClose(
        on connection: NWConnection,
        extraHeaders: [String: String],
        ssePayload: Data
    ) {
        var lines: [String] = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache",
            "Connection: close"
        ]
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k): \(v)")
        }

        var responseData = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        responseData.append(ssePayload)

        connection.send(
            content: responseData,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { _ in
                connection.cancel()
            }
        )
    }

    // MARK: - Constant-Time Bearer Auth

    private func isAuthorized(headers: [String: String]) -> Bool {
        let expected = withState { $0.bearerToken }

        guard let expected, !expected.isEmpty else {
            return true
        }
        guard let authHeader = headers["authorization"] else {
            return false
        }
        let prefix = "bearer "
        guard authHeader.count > prefix.count,
              authHeader.prefix(prefix.count).lowercased() == prefix else {
            return false
        }
        let provided = String(authHeader.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        return Self.constantTimeEquals(provided, expected)
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }
}
#endif
