import Foundation

// MARK: - What a connector offers

/// One tool an MCP server offers, as `tools/list` describes it.
public struct MCPTool: Identifiable, Equatable, Sendable {
    public var name: String
    /// A human title, when the server sends one; often nicer than the name.
    public var title: String?
    public var summary: String
    /// JSON Schema for the arguments, straight from the server.
    public var inputSchema: JSONValue
    /// From `annotations.readOnlyHint`. Absent means we cannot tell, so we ask.
    public var isReadOnly: Bool
    public var isDestructive: Bool

    public var id: String { name }

    public init(
        name: String,
        title: String? = nil,
        summary: String = "",
        inputSchema: JSONValue = .object(["type": .string("object"), "properties": .object([:])]),
        isReadOnly: Bool = false,
        isDestructive: Bool = false
    ) {
        self.name = name
        self.title = title
        self.summary = summary
        self.inputSchema = inputSchema
        self.isReadOnly = isReadOnly
        self.isDestructive = isDestructive
    }
}

/// What a `tools/call` came back with, flattened to text the model can read.
public struct MCPToolResult: Equatable, Sendable {
    public var text: String
    public var isError: Bool
    /// Pictures, videos and sounds sent as bytes, for the workspace.
    public var media: [ReceivedMedia]

    public init(text: String, isError: Bool = false, media: [ReceivedMedia] = []) {
        self.text = text
        self.isError = isError
        self.media = media
    }
}

public struct MCPServerInfo: Equatable, Sendable {
    public var name: String
    public var version: String
    public var protocolVersion: String
}

public enum MCPError: Error, Equatable, LocalizedError {
    case transport(String)
    case http(status: Int, body: String)
    case rpc(code: Int, message: String)
    case timeout(String)
    case notRunning
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case let .transport(message): return message
        case let .http(status, body):
            let detail = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return "The server answered HTTP \(status).\(detail.isEmpty ? "" : " \(detail)")"
        case let .rpc(code, message): return "The server refused: \(message) (\(code))."
        case let .timeout(message): return message
        case .notRunning: return "The connector is not running."
        case let .invalidResponse(message): return "The server sent something unexpected: \(message)"
        }
    }
}

// MARK: - Client

/// The part of `MCPClient` the harness needs, so tests can answer without a server.
public protocol MCPClientProtocol: Sendable {
    func connect(timeout: Duration) async throws
    func listTools(timeout: Duration) async throws -> [MCPTool]
    func callTool(_ name: String, arguments: JSONValue, timeout: Duration) async throws -> MCPToolResult
    func close() async
    /// Stops right away. Used when the app quits, where there is no time to await.
    nonisolated func terminate()
}

public extension MCPClientProtocol {
    func connect() async throws { try await connect(timeout: .seconds(30)) }
    func listTools() async throws -> [MCPTool] { try await listTools(timeout: .seconds(30)) }
    func callTool(_ name: String, arguments: JSONValue) async throws -> MCPToolResult {
        try await callTool(name, arguments: arguments, timeout: .seconds(120))
    }
}

/// A JSON-RPC 2.0 client for one Model Context Protocol server.
///
/// It speaks the `initialize` handshake, `tools/list` and `tools/call`, and ignores
/// everything else. Servers can send requests of their own (sampling, elicitation); Muster
/// answers "not supported", because a teammate has no way to answer them mid-turn.
public actor MCPClient: MCPClientProtocol {
    /// The revision Muster asks for. Servers that only know an older one answer with theirs,
    /// and that is what we use afterwards.
    public static let protocolVersion = "2025-06-18"
    public static let toolsLimit = 250

    private let transport: any MCPTransport
    private var nextID = 1
    private var pending: [Int: AsyncThrowingStream<JSONValue, Error>.Continuation] = [:]
    private var reader: Task<Void, Never>?
    private var didClose = false
    public private(set) var server: MCPServerInfo?

    public init(transport: any MCPTransport) {
        self.transport = transport
    }

    // MARK: Lifecycle

    public func connect(timeout: Duration = .seconds(30)) async throws {
        guard !didClose else { throw MCPError.notRunning }
        try await transport.start()
        reader = Task { [weak self] in await self?.readLoop() }

        let result = try await request("initialize", params: .object([
            "protocolVersion": .string(Self.protocolVersion),
            "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("Muster"), "version": .string("1.0")]),
        ]), timeout: timeout)
        let body = result.objectValue ?? [:]
        let version = body["protocolVersion"]?.stringValue ?? Self.protocolVersion
        let info = body["serverInfo"]?.objectValue ?? [:]
        server = MCPServerInfo(
            name: info["name"]?.stringValue ?? "MCP server",
            version: info["version"]?.stringValue ?? "",
            protocolVersion: version
        )
        // Later HTTP requests carry the revision the server agreed to.
        (transport as? HTTPTransport)?.setProtocolVersion(version)
        try await notify("notifications/initialized")
    }

    public func close() async {
        guard !didClose else { return }
        didClose = true
        reader?.cancel()
        reader = nil
        failAll(MCPError.notRunning)
        await transport.close()
    }

    /// Synchronous stop for app termination. Pending requests are abandoned with the app.
    public nonisolated func terminate() {
        transport.terminate()
    }

    // MARK: Tools

    public func listTools(timeout: Duration = .seconds(30)) async throws -> [MCPTool] {
        var tools: [MCPTool] = []
        var cursor: String?
        for _ in 0..<20 {
            let params: JSONValue = cursor.map { .object(["cursor": .string($0)]) } ?? .object([:])
            let result = try await request("tools/list", params: params, timeout: timeout)
            let parsed = Self.parseTools(result)
            tools += parsed.tools
            if tools.count >= Self.toolsLimit {
                tools = Array(tools.prefix(Self.toolsLimit))
                break
            }
            guard let next = parsed.next, !next.isEmpty else { break }
            cursor = next
        }
        return tools
    }

    public func callTool(
        _ name: String, arguments: JSONValue, timeout: Duration = .seconds(120)
    ) async throws -> MCPToolResult {
        let result = try await request("tools/call", params: .object([
            "name": .string(name),
            "arguments": arguments,
        ]), timeout: timeout)
        return Self.parseToolResult(result)
    }

    // MARK: JSON-RPC

    private func request(_ method: String, params: JSONValue, timeout: Duration) async throws -> JSONValue {
        guard !didClose else { throw MCPError.notRunning }
        let id = nextID
        nextID += 1
        let message = JSONValue.object([
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "method": .string(method),
            "params": params,
        ])
        let data = try JSONEncoder().encode(message)

        let (stream, continuation) = AsyncThrowingStream<JSONValue, Error>.makeStream()
        pending[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(id) }
        }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.expire(id, after: timeout)
        }
        defer { timer.cancel() }

        do {
            try await transport.send(data)
        } catch {
            forget(id)
            continuation.finish()
            throw error
        }

        for try await value in stream {
            return value
        }
        if Task.isCancelled { throw CancellationError() }
        throw MCPError.transport("The server closed the connection before answering.")
    }

    private func notify(_ method: String) async throws {
        guard !didClose else { throw MCPError.notRunning }
        let message = JSONValue.object([
            "jsonrpc": .string("2.0"),
            "method": .string(method),
        ])
        try await transport.send(try JSONEncoder().encode(message))
    }

    private func readLoop() async {
        do {
            for try await data in transport.incoming {
                handle(data)
            }
        } catch {
            failAll(error)
            return
        }
        failAll(MCPError.transport("The MCP server stopped."))
    }

    private func handle(_ data: Data) {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return }
        let id = envelope.id?.integerValue

        if let id, envelope.error != nil || envelope.result != nil {
            if let error = envelope.error {
                resolve(id, .failure(MCPError.rpc(code: error.code, message: error.message)))
            } else {
                resolve(id, .success(envelope.result ?? .null))
            }
            return
        }
        // A request from the server: `ping` gets the empty result the spec asks for; sampling,
        // elicitation and roots are things a teammate cannot answer mid-turn. Either way the
        // reply echoes the id exactly as it arrived, numeric or string.
        if let idValue = envelope.id, let method = envelope.method {
            let reply: JSONValue = method == "ping"
                ? .object(["jsonrpc": .string("2.0"), "id": idValue, "result": .object([:])])
                : .object([
                    "jsonrpc": .string("2.0"),
                    "id": idValue,
                    "error": .object([
                        "code": .number(-32601),
                        "message": .string("Muster does not support the \(method) request."),
                    ]),
                ])
            Task { [weak self] in
                guard let data = try? JSONEncoder().encode(reply) else { return }
                try? await self?.transport.send(data)
            }
        }
        // Notifications (no id) are ignored.
    }

    private func resolve(_ id: Int, _ result: Result<JSONValue, Error>) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        switch result {
        case let .success(value):
            continuation.yield(value)
            continuation.finish()
        case let .failure(error):
            continuation.finish(throwing: error)
        }
    }

    private func forget(_ id: Int) {
        pending.removeValue(forKey: id)
    }

    private func expire(_ id: Int, after timeout: Duration) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        let seconds = timeout.components.seconds
        let message = if seconds < 1 {
            "The server did not answer in time."
        } else if seconds == 1 {
            "The server did not answer in 1 second."
        } else {
            "The server did not answer in \(seconds) seconds."
        }
        continuation.finish(throwing: MCPError.timeout(message))
    }

    private func failAll(_ error: Error) {
        let waiters = pending
        pending.removeAll()
        for continuation in waiters.values {
            continuation.finish(throwing: error)
        }
    }

    // MARK: Parsing

    static func parseTools(_ result: JSONValue) -> (tools: [MCPTool], next: String?) {
        let body = result.objectValue ?? [:]
        let tools = (body["tools"]?.arrayValue ?? []).compactMap { item -> MCPTool? in
            guard let object = item.objectValue,
                  let name = object["name"]?.stringValue,
                  !name.trimmingCharacters(in: .whitespaces).isEmpty
            else { return nil }
            let annotations = object["annotations"]?.objectValue ?? [:]
            let schema = object["inputSchema"] ?? .object(["type": .string("object"), "properties": .object([:])])
            return MCPTool(
                name: name,
                title: object["title"]?.stringValue,
                summary: object["description"]?.stringValue ?? "",
                inputSchema: schema,
                isReadOnly: annotations["readOnlyHint"]?.boolValue == true,
                isDestructive: annotations["destructiveHint"]?.boolValue == true
            )
        }
        return (tools, body["nextCursor"]?.stringValue)
    }

    /// Only a guard: what is too long for the model is cut, and saved whole, by `ToolOutput`.
    public static let runawayLimit = 400_000

    /// Flattens the content blocks a `tools/call` returns into text.
    public static func parseToolResult(_ result: JSONValue, limit: Int = runawayLimit) -> MCPToolResult {
        let body = result.objectValue ?? [:]
        var pieces: [String] = []
        var media: [ReceivedMedia] = []
        func keep(_ encoded: JSONValue?, _ type: JSONValue?) {
            guard media.count < 8, let text = encoded?.stringValue, let data = Data(base64Encoded: text) else { return }
            media.append(ReceivedMedia(mediaType: type?.stringValue ?? "", data: data))
        }
        for item in body["content"]?.arrayValue ?? [] {
            guard let block = item.objectValue else { continue }
            switch block["type"]?.stringValue {
            case "text":
                if let text = block["text"]?.stringValue, !text.isEmpty { pieces.append(LeanJSON.compact(text) ?? text) }
            case "image":
                keep(block["data"], block["mimeType"])
                pieces.append("[image: \(block["mimeType"]?.stringValue ?? "unknown type")]")
            case "audio":
                keep(block["data"], block["mimeType"])
                pieces.append("[audio: \(block["mimeType"]?.stringValue ?? "unknown type")]")
            case "resource":
                let resource = block["resource"]?.objectValue ?? [:]
                if let text = resource["text"]?.stringValue {
                    pieces.append(LeanJSON.compact(text) ?? text)
                } else if let uri = resource["uri"]?.stringValue {
                    keep(resource["blob"], resource["mimeType"])
                    pieces.append("[resource: \(uri)]")
                }
            case "resource_link":
                if let uri = block["uri"]?.stringValue { pieces.append("[link: \(uri)]") }
            case let type?:
                pieces.append("[\(type)]")
            case nil:
                continue
            }
        }
        // Some servers only fill `structuredContent`.
        if pieces.isEmpty, let structured = body["structuredContent"] {
            pieces.append(pretty(structured))
        }
        var text = pieces.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = "(no output)" }
        // Long output keeps its start and its end; errors and totals tend to come last.
        text = Retention.headTail(text, limit: limit)
        return MCPToolResult(text: text, isError: body["isError"]?.boolValue == true, media: media)
    }

    /// Small, readable JSON for a tool result or an approval card.
    public static func pretty(_ value: JSONValue) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: pretty, encoding: .utf8)
        else { return "" }
        return text
    }

    // MARK: Wire types

    private struct Envelope: Decodable {
        let id: JSONValue?
        let method: String?
        let result: JSONValue?
        let error: ErrorPayload?
    }

    private struct ErrorPayload: Decodable {
        let code: Int
        let message: String
    }
}

// MARK: - Transport

/// How bytes reach a server: a subprocess on stdin/stdout, or an HTTP endpoint.
public protocol MCPTransport: Sendable {
    /// Messages from the server, one `Data` per JSON-RPC message.
    var incoming: AsyncThrowingStream<Data, Error> { get }
    func start() async throws
    func send(_ data: Data) async throws
    func close() async
    /// Synchronous stop, for app termination. Idempotent.
    nonisolated func terminate()
}

/// A local MCP server run as a subprocess, speaking newline-delimited JSON-RPC on stdin/stdout.
public final class StdioTransport: MCPTransport, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var command: String
        public var arguments: [String]
        public var environment: [String: String]
        public var workingDirectory: URL?

        public init(
            command: String, arguments: [String] = [],
            environment: [String: String] = [:], workingDirectory: URL? = nil
        ) {
            self.command = command
            self.arguments = arguments
            self.environment = environment
            self.workingDirectory = workingDirectory
        }
    }

    public let configuration: Configuration
    public let incoming: AsyncThrowingStream<Data, Error>

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lock = NSLock()
    private let writeLock = NSLock()
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var closed = false
    private var finished = false
    private var stderr = ""

    public init(configuration: Configuration) {
        #if !os(macOS)
        BrokenPipes.areOnlyErrors
        #endif
        self.configuration = configuration
        (incoming, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    public func start() async throws {
        let alreadyClosed = lock.withLock { closed }
        guard !alreadyClosed else { throw MCPError.notRunning }
        guard !process.isRunning else { return }

        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [configuration.command] + configuration.arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ServerPath.value()
        for (key, value) in configuration.environment { environment[key] = value }
        process.environment = environment
        process.currentDirectoryURL = configuration.workingDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let splitter = LineSplitter(continuation: continuation)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                splitter.append(data)
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self?.remember(stderr: data)
            }
        }
        process.terminationHandler = { [weak self] finished in
            self?.serverExited(code: finished.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            detachIO()
            throw MCPError.transport(
                "Could not start \(configuration.command): \(error.localizedDescription)"
            )
        }
    }

    public func send(_ data: Data) async throws {
        let isClosed = lock.withLock { closed }
        guard !isClosed, process.isRunning else { throw MCPError.notRunning }
        var line = data
        line.append(0x0A)
        do {
            // Two teammates can call the same server at once; each JSON-RPC message must
            // reach the pipe whole.
            try writeLock.withLock { try input.fileHandleForWriting.write(contentsOf: line) }
        } catch {
            throw MCPError.transport(
                "Could not talk to \(configuration.command): \(error.localizedDescription)"
            )
        }
    }

    public func close() async {
        terminate()
    }

    public nonisolated func terminate() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let wasFinished = finished
        finished = true
        lock.unlock()

        detachIO()
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            let pid = process.processIdentifier
            let running = process
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if running.isRunning { kill(pid, SIGKILL) }
            }
        }
        if !wasFinished { continuation.finish() }
    }

    private func serverExited(code: Int32) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.unlock()
        detachIO()
        let tail = detail.isEmpty ? "" : " \(String(detail.suffix(600)))"
        continuation.finish(throwing: MCPError.transport(
            "The \(configuration.command) server stopped (exit code \(code)).\(tail)"
        ))
    }

    private func detachIO() {
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
    }

    private func remember(stderr data: Data) {
        lock.lock()
        stderr += String(decoding: data, as: UTF8.self)
        if stderr.count > 4_000 { stderr = String(stderr.suffix(4_000)) }
        lock.unlock()
    }
}

/// The PATH a local server needs. A bundled app inherits almost nothing, but `npx`, `uvx`
/// and version managers put their tools in a handful of places we can find by name.
enum ServerPath {
    static func value() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var parts = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        parts += [
            "\(home)/.local/bin",
            "\(home)/.local/share/mise/shims",
            "\(home)/.asdf/shims",
            "\(home)/.volta/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        // Node version managers without shims: use whatever versions are installed.
        for root in ["\(home)/.nvm/versions/node", "\(home)/.local/share/mise/installs/node"] {
            guard let versions = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for version in versions.sorted(by: >) {
                parts.append("\(root)/\(version)/bin")
            }
        }
        var seen: Set<String> = []
        return parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }
}

/// Splits a byte stream into lines, keeping partial ones until the rest arrives.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    init(continuation: AsyncThrowingStream<Data, Error>.Continuation) {
        self.continuation = continuation
    }

    func append(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            if line.last == 0x0D { line.removeLast() }
            if !line.isEmpty { lines.append(line) }
        }
        // A server that never sends a newline cannot grow the buffer without bound.
        if buffer.count > 16 * 1024 * 1024 { buffer.removeAll() }
        lock.unlock()
        for line in lines { continuation.yield(line) }
    }
}

/// An MCP server behind Streamable HTTP: every JSON-RPC message is its own POST, answered
/// with JSON or a short server-sent-events stream.
public final class HTTPTransport: MCPTransport, @unchecked Sendable {
    public let url: URL
    public let headers: [String: String]
    public let incoming: AsyncThrowingStream<Data, Error>

    private let session: URLSession
    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var sessionID: String?
    private var protocolVersion: String?
    private var closed = false

    public init(url: URL, headers: [String: String] = [:], session: URLSession = .shared) {
        self.url = url
        self.headers = headers
        self.session = session
        (incoming, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    public func start() async throws {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw MCPError.transport("\(url.absoluteString) is not an http(s) address.")
        }
    }

    public func send(_ data: Data) async throws {
        let (isClosed, sessionID, version) = lock.withLock { (closed, self.sessionID, protocolVersion) }
        guard !isClosed else { throw MCPError.notRunning }

        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let version { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        request.httpBody = data

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MCPError.invalidResponse("not an HTTP response")
        }
        if let id = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !id.isEmpty {
            lock.withLock { self.sessionID = id }
        }
        if http.statusCode == 202 { return }

        guard (200..<300).contains(http.statusCode) else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 2_000 { break }
            }
            // A JSON-RPC error that belongs to one of our requests resolves it; anything else
            // (a 401 body with no id, say) is an HTTP problem worth showing at once.
            if let envelope = try? JSONDecoder().decode(MCPErrorEnvelope.self, from: Data(body.utf8)),
               envelope.id?.integerValue != nil,
               envelope.error != nil {
                continuation.yield(Data(body.utf8))
                return
            }
            throw MCPError.http(status: http.statusCode, body: body)
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        if contentType.contains("text/event-stream") {
            // SSE events may span multiple `data:` lines and dispatch on a blank line (or stream end).
            var eventData: [String] = []
            func flushEvent() {
                guard !eventData.isEmpty else { return }
                let payload = eventData.joined(separator: "\n")
                eventData.removeAll(keepingCapacity: true)
                if !payload.isEmpty { continuation.yield(Data(payload.utf8)) }
            }
            for try await line in bytes.lines {
                if line.isEmpty {
                    flushEvent()
                } else if line.hasPrefix("data:") {
                    var value = line.dropFirst(5)
                    if value.first == " " { value = value.dropFirst() }
                    eventData.append(String(value))
                }
            }
            flushEvent()
        } else {
            var body = Data()
            for try await line in bytes.lines {
                body.append(Data(line.utf8))
                if body.count > 4 * 1024 * 1024 { break }
            }
            if !body.isEmpty { continuation.yield(body) }
        }
    }

    public func close() async {
        let (sessionID, version, wasClosed) = lock.withLock { (self.sessionID, self.protocolVersion, closed) }
        lock.withLock { closed = true }
        guard !wasClosed else { return }
        if let sessionID {
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "DELETE"
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            if let version { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
            _ = try? await session.data(for: request)
        }
        continuation.finish()
    }

    public nonisolated func terminate() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        continuation.finish()
    }

    /// The negotiated protocol version, so later requests carry it in their header.
    public func setProtocolVersion(_ version: String) {
        lock.withLock { protocolVersion = version }
    }

    private struct MCPErrorEnvelope: Decodable {
        struct Payload: Decodable { let message: String? }
        let id: JSONValue?
        let error: Payload?
    }
}

// MARK: - JSON conveniences

extension JSONValue {
    var objectValue: [String: JSONValue]? {
        if case let .object(value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    var integerValue: Int? {
        if case let .number(value) = self { return Int(value) }
        return nil
    }
}
