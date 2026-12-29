import Foundation

// MARK: - JSON-RPC 2.0 Types

public struct JSONRPCRequest: Encodable, Sendable {
    public var jsonrpc: String = "2.0"
    public var id: Int?
    public var method: String
    public var params: JSONValue?

    public init(id: Int? = nil, method: String, params: JSONValue? = nil) {
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct JSONRPCError: Codable, Error, LocalizedError, Sendable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public var errorDescription: String? {
        "MCP JSON-RPC error (\(code)): \(message)"
    }
}

public struct JSONRPCResponse: Decodable, Sendable {
    public var jsonrpc: String?
    public var id: JSONValue?
    public var result: JSONValue?
    public var error: JSONRPCError?

    public var intID: Int? {
        id?.intValue
    }
}

public enum MCPTransportError: LocalizedError, Sendable {
    case invalidConfiguration(String)
    case processLaunchFailed(String)
    case connectionClosed(String)
    case timeout(String)
    case httpError(Int, String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let msg): return "Invalid MCP configuration: \(msg)"
        case .processLaunchFailed(let msg): return "Failed to launch MCP process: \(msg)"
        case .connectionClosed(let msg): return "MCP connection closed: \(msg)"
        case .timeout(let msg): return "MCP request timed out: \(msg)"
        case .httpError(let code, let body): return "MCP HTTP \(code): \(body.prefix(300))"
        case .invalidResponse(let msg): return "Invalid MCP response: \(msg)"
        }
    }
}

public protocol MCPTransport: Sendable {
    func start() async throws
    func sendRequest(id: Int, method: String, params: JSONValue?, timeoutSeconds: Double) async throws -> JSONValue
    func sendNotification(method: String, params: JSONValue?) async throws
    func stop() async
}

public actor UnsupportedMCPTransport: MCPTransport {
    private let message: String
    public init(message: String) { self.message = message }
    public func start() async throws { throw MCPTransportError.invalidConfiguration(message) }
    public func sendRequest(id: Int, method: String, params: JSONValue?, timeoutSeconds: Double) async throws -> JSONValue {
        throw MCPTransportError.invalidConfiguration(message)
    }
    public func sendNotification(method: String, params: JSONValue?) async throws {
        throw MCPTransportError.invalidConfiguration(message)
    }
    public func stop() async {}
}

// MARK: - Stdio Transport (macOS)

#if os(macOS)
public actor StdioMCPTransport: MCPTransport {
    private let config: MCPServerConfig
    private let onLog: @Sendable (String) -> Void

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutReadHandle: FileHandle?
    private var stderrReadHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var isStopped = false

    public init(config: MCPServerConfig, onLog: @escaping @Sendable (String) -> Void) {
        self.config = config
        self.onLog = onLog
    }

    public func start() async throws {
        let cmd = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else {
            throw MCPTransportError.invalidConfiguration("Command is empty for server '\(config.name)'")
        }

        let proc = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        // Augment PATH so Homebrew, uv, cargo, nvm, bun, etc. work when launched from a .app bundle.
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/.asdf/shims",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        let existingPath = env["PATH"] ?? ""
        let mergedPath = (extraPaths + existingPath.split(separator: ":").map(String.init))
            .reduce(into: [String]()) { acc, item in
                if !item.isEmpty && !acc.contains(item) { acc.append(item) }
            }
            .joined(separator: ":")
        env["PATH"] = mergedPath
        for (k, v) in config.env {
            env[k] = v
        }
        proc.environment = env

        if cmd.hasPrefix("/") {
            proc.executableURL = URL(fileURLWithPath: cmd)
            proc.arguments = config.args
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = [cmd] + config.args
        }

        if let cwd = config.workingDirectory, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath: (cwd as NSString).expandingTildeInPath)
        }

        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let logFn = self.onLog
        proc.terminationHandler = { [weak self] terminated in
            let code = terminated.terminationStatus
            logFn("[process exited with status \(code)]")
            Task { [weak self] in
                await self?.handleProcessExit(status: code)
            }
        }

        do {
            try proc.run()
        } catch {
            throw MCPTransportError.processLaunchFailed(error.localizedDescription)
        }

        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.stdoutReadHandle = stdoutPipe.fileHandleForReading
        self.stderrReadHandle = stderrPipe.fileHandleForReading
        self.stdoutBuffer = Data()
        self.stderrBuffer = Data()
        self.isStopped = false
        logFn("[launched: \(cmd) \(config.args.joined(separator: " "))]")

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            Task { [weak self] in
                await self?.appendStdoutData(chunk)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            Task { [weak self] in
                await self?.appendStderrData(chunk)
            }
        }
    }

    public func sendRequest(
        id: Int,
        method: String,
        params: JSONValue?,
        timeoutSeconds: Double = 30
    ) async throws -> JSONValue {
        guard !isStopped, let stdin = stdinHandle else {
            throw MCPTransportError.connectionClosed("Server '\(config.name)' is not running")
        }

        let req = JSONRPCRequest(id: id, method: method, params: params)
        var data = try JSONEncoder().encode(req)
        data.append(0x0A) // newline delimiter

        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try stdin.write(contentsOf: data)
            } catch {
                pending.removeValue(forKey: id)
                continuation.resume(throwing: MCPTransportError.connectionClosed(error.localizedDescription))
                return
            }

            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.failPendingIfPresent(
                    id: id,
                    error: MCPTransportError.timeout("\(method) timed out after \(Int(timeoutSeconds))s")
                )
            }
        }
    }

    public func sendNotification(method: String, params: JSONValue?) async throws {
        guard !isStopped, let stdin = stdinHandle else {
            throw MCPTransportError.connectionClosed("Server '\(config.name)' is not running")
        }
        let req = JSONRPCRequest(id: nil, method: method, params: params)
        var data = try JSONEncoder().encode(req)
        data.append(0x0A)
        try stdin.write(contentsOf: data)
    }

    public func stop() async {
        isStopped = true
        stdoutReadHandle?.readabilityHandler = nil
        stderrReadHandle?.readabilityHandler = nil
        try? stdoutReadHandle?.close()
        try? stderrReadHandle?.close()
        stdoutReadHandle = nil
        stderrReadHandle = nil

        try? stdinHandle?.close()
        stdinHandle = nil

        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil

        let err = MCPTransportError.connectionClosed("Disconnected")
        for (_, cont) in pending {
            cont.resume(throwing: err)
        }
        pending.removeAll()
    }

    private func appendStdoutData(_ chunk: Data) {
        stdoutBuffer.append(chunk)
        while let nlIdx = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<nlIdx)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...nlIdx)
            if let line = String(data: lineData, encoding: .utf8) {
                handleStdoutLine(line)
            }
        }
    }

    private func appendStderrData(_ chunk: Data) {
        stderrBuffer.append(chunk)
        while let nlIdx = stderrBuffer.firstIndex(of: 0x0A) {
            let lineData = stderrBuffer.subdata(in: stderrBuffer.startIndex..<nlIdx)
            stderrBuffer.removeSubrange(stderrBuffer.startIndex...nlIdx)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                onLog(line)
            }
        }
    }

    private func handleStdoutLine(_ rawLine: String) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("{") else {
            if !trimmed.isEmpty {
                onLog("[stdout] \(trimmed)")
            }
            return
        }

        guard let data = trimmed.data(using: .utf8),
              let response = try? JSONDecoder().decode(JSONRPCResponse.self, from: data) else {
            return
        }

        guard let id = response.intID, let cont = pending.removeValue(forKey: id) else {
            return
        }

        if let err = response.error {
            cont.resume(throwing: err)
        } else {
            cont.resume(returning: response.result ?? .object([:]))
        }
    }

    private func failPendingIfPresent(id: Int, error: Error) {
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }

    private func handleProcessExit(status: Int32) {
        let err = MCPTransportError.connectionClosed("Process exited with status \(status)")
        for (_, cont) in pending {
            cont.resume(throwing: err)
        }
        pending.removeAll()
    }
}
#endif

// MARK: - Incremental SSE Byte Parser (WHATWG EventSource / MCP 2025-03-26)

struct SSEFrame: Sendable {
    var event: String
    var data: String
}

struct SSEByteParser: Sendable {
    private var lineBuffer: [UInt8] = []
    private var currentEvent: String = ""
    private var dataLines: [String] = []

    mutating func append(byte: UInt8) -> SSEFrame? {
        if byte == 0x0A { // LF
            if lineBuffer.last == 0x0D { // strip CR in CRLF
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            return processLine(line)
        } else {
            lineBuffer.append(byte)
            return nil
        }
    }

    mutating func finish() -> SSEFrame? {
        if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: false)
            if let frame = processLine(line) {
                return frame
            }
        }
        return flushFrame()
    }

    private mutating func processLine(_ line: String) -> SSEFrame? {
        if line.isEmpty {
            return flushFrame()
        }
        if line.hasPrefix(":") {
            return nil
        }
        if line.hasPrefix("event:") {
            currentEvent = stripSingleLeadingSpace(String(line.dropFirst(6)))
            return nil
        }
        if line.hasPrefix("data:") {
            dataLines.append(stripSingleLeadingSpace(String(line.dropFirst(5))))
            return nil
        }
        return nil
    }

    private mutating func flushFrame() -> SSEFrame? {
        guard !dataLines.isEmpty else {
            currentEvent = ""
            return nil
        }
        let frame = SSEFrame(event: currentEvent, data: dataLines.joined(separator: "\n"))
        currentEvent = ""
        dataLines.removeAll(keepingCapacity: true)
        return frame
    }

    private func stripSingleLeadingSpace(_ s: String) -> String {
        s.hasPrefix(" ") ? String(s.dropFirst()) : s
    }
}

// MARK: - Streamable HTTP / Legacy SSE Transport

public actor StreamableHTTPMCPTransport: MCPTransport {
    public static let protocolVersion = "2025-03-26"

    private let config: MCPServerConfig
    private let onLog: @Sendable (String) -> Void
    private let session: URLSession

    private var baseURL: URL?
    private var sessionID: String?
    // Legacy SSE support
    private var legacyPostEndpoint: URL?
    private var legacySSETask: Task<Void, Never>?
    private var legacyPending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var isStopped = false

    public init(config: MCPServerConfig, onLog: @escaping @Sendable (String) -> Void) {
        self.config = config
        self.onLog = onLog
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        self.session = URLSession(configuration: cfg)
    }

    public func start() async throws {
        let trimmed = config.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            throw MCPTransportError.invalidConfiguration("Invalid HTTP URL '\(config.url)'")
        }
        self.baseURL = url
        self.isStopped = false
        onLog("[Streamable HTTP / SSE MCP endpoint: \(url.absoluteString)]")

        // If the URL path ends with /sse, connect using legacy MCP SSE transport immediately.
        if url.path.lowercased().hasSuffix("/sse") {
            try await connectLegacySSE(sseURL: url)
        }
    }

    private func applyStandardHeaders(
        to req: inout URLRequest,
        accept: String,
        includeContentType: Bool
    ) {
        req.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        if includeContentType {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let sid = sessionID {
            req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id")
        }
        for (k, v) in config.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
    }

    public func sendRequest(
        id: Int,
        method: String,
        params: JSONValue?,
        timeoutSeconds: Double = 30
    ) async throws -> JSONValue {
        guard !isStopped, let url = baseURL else {
            throw MCPTransportError.connectionClosed("HTTP transport not started")
        }

        if let postURL = legacyPostEndpoint {
            return try await sendLegacySSERequest(
                postURL: postURL,
                id: id,
                method: method,
                params: params,
                timeoutSeconds: timeoutSeconds
            )
        }

        let rpc = JSONRPCRequest(id: id, method: method, params: params)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutSeconds
        applyStandardHeaders(
            to: &req,
            accept: "application/json, text/event-stream",
            includeContentType: true
        )
        req.httpBody = try JSONEncoder().encode(rpc)

        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw MCPTransportError.invalidResponse("Non-HTTP response")
        }

        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            self.sessionID = sid
        }

        // If server responds 405 Method Not Allowed on POST, attempt legacy SSE handshake.
        if http.statusCode == 405 && legacyPostEndpoint == nil {
            onLog("[POST returned 405, falling back to legacy SSE GET]")
            try await connectLegacySSE(sseURL: url)
            if let postURL = legacyPostEndpoint {
                return try await sendLegacySSERequest(
                    postURL: postURL,
                    id: id,
                    method: method,
                    params: params,
                    timeoutSeconds: timeoutSeconds
                )
            }
        }

        guard (200...299).contains(http.statusCode) else {
            var errBytes: [UInt8] = []
            for try await b in bytes {
                errBytes.append(b)
                if errBytes.count >= 16_384 { break }
            }
            let body = String(decoding: errBytes, as: UTF8.self)
            throw MCPTransportError.httpError(http.statusCode, body)
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("text/event-stream") {
            return try await readStreamingSSEResponse(
                bytes: bytes,
                expectedID: id,
                method: method,
                timeoutSeconds: timeoutSeconds
            )
        }

        var bodyBytes: [UInt8] = []
        for try await b in bytes {
            bodyBytes.append(b)
        }
        let data = Data(bodyBytes)
        let rpcResp = try JSONDecoder().decode(JSONRPCResponse.self, from: data)
        if let err = rpcResp.error {
            throw err
        }
        return rpcResp.result ?? .object([:])
    }

    public func sendNotification(method: String, params: JSONValue?) async throws {
        guard !isStopped, let url = legacyPostEndpoint ?? baseURL else { return }
        let rpc = JSONRPCRequest(id: nil, method: method, params: params)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        applyStandardHeaders(
            to: &req,
            accept: "application/json, text/event-stream",
            includeContentType: true
        )
        req.httpBody = try JSONEncoder().encode(rpc)
        _ = try? await session.data(for: req)
    }

    public func stop() async {
        let activeSessionID = sessionID
        let activeURL = baseURL

        isStopped = true
        legacySSETask?.cancel()
        legacySSETask = nil
        legacyPostEndpoint = nil
        sessionID = nil

        let err = MCPTransportError.connectionClosed("Disconnected")
        for (_, cont) in legacyPending {
            cont.resume(throwing: err)
        }
        legacyPending.removeAll()

        // Best-effort MCP Streamable HTTP session termination (DELETE with Mcp-Session-Id).
        if let sid = activeSessionID, let url = activeURL {
            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            req.timeoutInterval = 3
            req.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
            req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id")
            for (k, v) in config.headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            _ = try? await session.data(for: req)
        }
    }

    // MARK: - Incremental SSE Helpers

    private func readStreamingSSEResponse(
        bytes: URLSession.AsyncBytes,
        expectedID: Int,
        method: String,
        timeoutSeconds: Double
    ) async throws -> JSONValue {
        let deadline = Date().addingTimeInterval(max(1, timeoutSeconds))
        var parser = SSEByteParser()
        var lastResult: JSONValue?
        var lastError: JSONRPCError?

        func inspectFrame(_ frame: SSEFrame) throws -> JSONValue? {
            let trimmed = frame.data.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let jsonData = trimmed.data(using: .utf8),
                  let resp = try? JSONDecoder().decode(JSONRPCResponse.self, from: jsonData) else {
                return nil
            }
            if resp.intID == expectedID {
                if let err = resp.error {
                    throw err
                }
                return resp.result ?? .object([:])
            }
            if let err = resp.error {
                lastError = err
            } else if let result = resp.result {
                lastResult = result
            }
            return nil
        }

        for try await byte in bytes {
            if Task.isCancelled {
                throw CancellationError()
            }
            if Date() >= deadline {
                throw MCPTransportError.timeout("\(method) SSE stream timed out after \(Int(timeoutSeconds))s")
            }
            if let frame = parser.append(byte: byte), let matched = try inspectFrame(frame) {
                return matched
            }
        }

        if let trailing = parser.finish(), let matched = try inspectFrame(trailing) {
            return matched
        }

        if let err = lastError {
            throw err
        }
        if let result = lastResult {
            return result
        }
        throw MCPTransportError.invalidResponse("No matching JSON-RPC result in SSE stream")
    }

    private func connectLegacySSE(sseURL: URL) async throws {
        var req = URLRequest(url: sseURL)
        req.httpMethod = "GET"
        applyStandardHeaders(
            to: &req,
            accept: "text/event-stream",
            includeContentType: false
        )

        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw MCPTransportError.httpError(code, "Failed to open legacy SSE stream")
        }

        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            self.sessionID = sid
        }

        let endpointURL: URL = try await withCheckedThrowingContinuation { continuation in
            var resolved = false
            let logFn = self.onLog

            self.legacySSETask = Task { [weak self] in
                var parser = SSEByteParser()

                func handleFrame(_ frame: SSEFrame) async {
                    let payload = frame.data.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !payload.isEmpty else { return }

                    if frame.event == "endpoint" && !resolved {
                        resolved = true
                        if let resolvedURL = URL(string: payload, relativeTo: sseURL)?.absoluteURL {
                            continuation.resume(returning: resolvedURL)
                        } else {
                            continuation.resume(throwing: MCPTransportError.invalidResponse("Bad SSE endpoint: \(payload)"))
                        }
                        return
                    }

                    if let data = payload.data(using: .utf8),
                       let rpcResp = try? JSONDecoder().decode(JSONRPCResponse.self, from: data) {
                        await self?.deliverLegacyResponse(rpcResp)
                    }
                }

                do {
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        if let frame = parser.append(byte: byte) {
                            await handleFrame(frame)
                        }
                    }
                    if let trailing = parser.finish() {
                        await handleFrame(trailing)
                    }
                    if !resolved {
                        continuation.resume(throwing: MCPTransportError.connectionClosed("SSE stream closed before endpoint event"))
                    }
                } catch {
                    logFn("[SSE stream ended: \(error.localizedDescription)]")
                    if !resolved {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        self.legacyPostEndpoint = endpointURL
        onLog("[legacy SSE POST endpoint: \(endpointURL.absoluteString)]")
    }

    private func sendLegacySSERequest(
        postURL: URL,
        id: Int,
        method: String,
        params: JSONValue?,
        timeoutSeconds: Double
    ) async throws -> JSONValue {
        let rpc = JSONRPCRequest(id: id, method: method, params: params)
        var req = URLRequest(url: postURL)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutSeconds
        applyStandardHeaders(
            to: &req,
            accept: "application/json, text/event-stream",
            includeContentType: true
        )
        req.httpBody = try JSONEncoder().encode(rpc)
        let request = req
        let urlSession = self.session

        return try await withCheckedThrowingContinuation { continuation in
            legacyPending[id] = continuation
            Task { [weak self] in
                do {
                    let (data, resp) = try await urlSession.data(for: request)
                    if let http = resp as? HTTPURLResponse {
                        if !(200...299).contains(http.statusCode) {
                            let body = String(data: data, encoding: .utf8) ?? ""
                            await self?.failLegacyPending(id: id, error: MCPTransportError.httpError(http.statusCode, body))
                        } else if !data.isEmpty,
                                  let rpcResp = try? JSONDecoder().decode(JSONRPCResponse.self, from: data),
                                  rpcResp.intID == id {
                            await self?.deliverLegacyResponse(rpcResp)
                        }
                    }
                } catch {
                    await self?.failLegacyPending(id: id, error: error)
                }
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.failLegacyPending(
                    id: id,
                    error: MCPTransportError.timeout("\(method) timed out after \(Int(timeoutSeconds))s")
                )
            }
        }
    }

    private func deliverLegacyResponse(_ resp: JSONRPCResponse) {
        guard let id = resp.intID, let cont = legacyPending.removeValue(forKey: id) else { return }
        if let err = resp.error {
            cont.resume(throwing: err)
        } else {
            cont.resume(returning: resp.result ?? .object([:]))
        }
    }

    private func failLegacyPending(id: Int, error: Error) {
        if let cont = legacyPending.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }
}
