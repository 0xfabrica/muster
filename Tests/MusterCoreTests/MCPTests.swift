import Foundation
import MusterCore
import Testing
#if os(macOS)
import Darwin
#endif

// MARK: - JSON helpers for the wire

/// Small readers for whatever the client put on the wire. `JSONValue`'s conveniences are
/// internal to `MusterCore`, so the tests only use its public cases.
private enum Wire {
    static func object(_ value: JSONValue) -> [String: JSONValue]? {
        if case let .object(object) = value { return object }
        return nil
    }

    static func array(_ value: JSONValue) -> [JSONValue]? {
        if case let .array(array) = value { return array }
        return nil
    }

    static func string(_ value: JSONValue?) -> String? {
        guard case let .string(string)? = value else { return nil }
        return string
    }

    static func integer(_ value: JSONValue?) -> Int? {
        guard case let .number(number)? = value else { return nil }
        return Int(number)
    }

    static func bool(_ value: JSONValue?) -> Bool? {
        guard case let .bool(flag)? = value else { return nil }
        return flag
    }

    static func reply(id: JSONValue?, result: JSONValue) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id ?? .null, "result": result])
    }

    static func errorReply(id: JSONValue?, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id ?? .null,
            "error": .object(["code": .number(Double(code)), "message": .string(message)]),
        ])
    }

    static func encode(_ value: JSONValue) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static func decode(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}

/// Waits for something an asynchronous client does, without a fixed sleep.
private func waitFor(timeout: Duration = .seconds(3), _ condition: () -> Bool) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition(), clock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

/// A transport that answers from a script instead of a server. Records every message the
/// client sent and can emit messages of its own, as a real server would.
private final class FakeMCPTransport: MCPTransport, @unchecked Sendable {
    let incoming: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    private var sent: [JSONValue] = []
    private var responder: (@Sendable (JSONValue) -> [JSONValue])?
    private var closeCount = 0
    private var terminateCount = 0

    init() {
        (incoming, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    var sentMessages: [JSONValue] { lock.withLock { sent } }
    var closes: Int { lock.withLock { closeCount } }
    var terminates: Int { lock.withLock { terminateCount } }

    func respond(_ responder: @escaping @Sendable (JSONValue) -> [JSONValue]) {
        lock.withLock { self.responder = responder }
    }

    func start() async throws {}

    func send(_ data: Data) async throws {
        guard let message = Wire.decode(data) else { return }
        let responder = lock.withLock { () -> (@Sendable (JSONValue) -> [JSONValue])? in
            sent.append(message)
            return self.responder
        }
        for reply in responder?(message) ?? [] {
            continuation.yield(Wire.encode(reply))
        }
    }

    func close() async {
        lock.withLock { closeCount += 1 }
        continuation.finish()
    }

    func terminate() {
        lock.withLock { terminateCount += 1 }
    }

    /// Pretends the server said something nobody asked for.
    func emit(_ message: JSONValue) {
        continuation.yield(Wire.encode(message))
    }
}

/// A scripted MCP server: it answers the handshake itself and hands every other request
/// to `handler`, so one test can play any server.
private final class FakeServer: @unchecked Sendable {
    var name: String
    var version: String
    var protocolVersion: String
    /// `(method, params, id)` → messages to send back. Empty means "say nothing".
    var handler: ((String, [String: JSONValue], JSONValue?) -> [JSONValue])?

    init(
        name: String = "Fake server",
        version: String = "9.9",
        protocolVersion: String = MCPClient.protocolVersion
    ) {
        self.name = name
        self.version = version
        self.protocolVersion = protocolVersion
    }

    func reply(to message: JSONValue) -> [JSONValue] {
        let body = Wire.object(message) ?? [:]
        guard let method = Wire.string(body["method"]) else { return [] }
        let id = body["id"]
        if method == "initialize" {
            return [Wire.reply(id: id, result: .object([
                "protocolVersion": .string(protocolVersion),
                "capabilities": .object([:]),
                "serverInfo": .object(["name": .string(name), "version": .string(version)]),
            ]))]
        }
        let params = body["params"].flatMap(Wire.object) ?? [:]
        return handler?(method, params, id) ?? []
    }
}

// MARK: - The client

@Suite("MCP client")
struct MCPClientTests {
    /// Connects a client to a scripted server and returns both.
    private func connect(_ server: FakeServer) async throws -> (client: MCPClient, transport: FakeMCPTransport) {
        let transport = FakeMCPTransport()
        transport.respond { server.reply(to: $0) }
        let client = MCPClient(transport: transport)
        try await client.connect(timeout: .seconds(2))
        return (client, transport)
    }

    @Test func connectPerformsTheHandshake() async throws {
        let server = FakeServer(name: "Test server", version: "1.2.3")
        let (client, transport) = try await connect(server)

        let info = await client.server
        #expect(info?.name == "Test server")
        #expect(info?.version == "1.2.3")
        #expect(info?.protocolVersion == MCPClient.protocolVersion)

        // Exactly two messages went out: initialize, then the initialized notification.
        let sent = transport.sentMessages
        #expect(sent.count == 2)

        let initialize = try #require(Wire.object(sent[0]))
        #expect(Wire.string(initialize["jsonrpc"]) == "2.0")
        #expect(Wire.string(initialize["method"]) == "initialize")
        #expect(Wire.integer(initialize["id"]) == 1)
        let params = try #require(Wire.object(initialize["params"] ?? .null))
        #expect(Wire.string(params["protocolVersion"]) == "2025-06-18")
        #expect((Wire.object(params["capabilities"] ?? .null) ?? [:]).isEmpty)
        let clientInfo = try #require(Wire.object(params["clientInfo"] ?? .null))
        #expect(Wire.string(clientInfo["name"]) == "Muster")
        #expect(!(Wire.string(clientInfo["version"]) ?? "").isEmpty)

        let initialized = try #require(Wire.object(sent[1]))
        #expect(Wire.string(initialized["method"]) == "notifications/initialized")
        #expect(initialized["id"] == nil)
        #expect(Wire.string(initialized["jsonrpc"]) == "2.0")
    }

    @Test func connectKeepsTheProtocolVersionTheServerChose() async throws {
        // A server that only knows an older revision answers with it; the client uses that.
        let server = FakeServer(protocolVersion: "2024-11-05")
        let (client, _) = try await connect(server)
        let info = await client.server
        #expect(info?.protocolVersion == "2024-11-05")
    }

    @Test func toolsListParsesAndPaginates() async throws {
        let server = FakeServer()
        let pages = Locked<[JSONValue?]>([])
        server.handler = { method, params, id in
            guard method == "tools/list" else { return [] }
            pages.value.append(params["cursor"])
            if let cursor = Wire.string(params["cursor"]) {
                #expect(cursor == "page-2")
                return [Wire.reply(id: id, result: .object([
                    "tools": .array([
                        .object([
                            "name": .string("create_issue"),
                            "description": .string("Open a new issue"),
                        ]),
                    ]),
                ]))]
            }
            return [Wire.reply(id: id, result: .object([
                "tools": .array([
                    .object([
                        "name": .string("search_issues"),
                        "title": .string("Search issues"),
                        "description": .string("Find issues matching a query"),
                        "inputSchema": .object([
                            "type": .string("object"),
                            "properties": .object(["query": .object(["type": .string("string")])]),
                        ]),
                        "annotations": .object([
                            "readOnlyHint": .bool(true),
                            "destructiveHint": .bool(false),
                        ]),
                    ]),
                    // No name: not a tool, and the client skips it instead of failing.
                    .object(["description": .string("nameless")]),
                ]),
                "nextCursor": .string("page-2"),
            ]))]
        }
        let (client, transport) = try await connect(server)

        let tools = try await client.listTools(timeout: .seconds(2))
        #expect(tools.map(\.name) == ["search_issues", "create_issue"])
        let search = try #require(tools.first)
        #expect(search.title == "Search issues")
        #expect(search.summary == "Find issues matching a query")
        #expect(search.isReadOnly)
        #expect(!search.isDestructive)
        #expect(Wire.string(Wire.object(search.inputSchema)?["type"]) == "object")
        let fallbackSchema = Wire.object(Wire.object(tools[1].inputSchema)?["properties"] ?? .null)
        #expect(fallbackSchema?.isEmpty == true)
        #expect(pages.value.count == 2)
        #expect(pages.value[0] == nil)

        // The second page went out with the cursor from the first.
        let listed = transport.sentMessages.filter {
            Wire.string(Wire.object($0)?["method"] ?? .null) == "tools/list"
        }
        #expect(listed.count == 2)
        let second = try #require(Wire.object(listed[1]))
        let secondParams = try #require(Wire.object(second["params"] ?? .null))
        #expect(Wire.string(secondParams["cursor"]) == "page-2")
    }

    @Test func toolCallSendsTheNameAndArgumentsAndReadsTextBlocks() async throws {
        let server = FakeServer()
        let seen = Locked<[(name: String, arguments: [String: JSONValue])]>([])
        server.handler = { method, params, id in
            guard method == "tools/call" else { return [] }
            let name = Wire.string(params["name"]) ?? ""
            seen.value.append((name, Wire.object(params["arguments"] ?? .null) ?? [:]))
            if name == "search_issues" {
                return [Wire.reply(id: id, result: .object([
                    "content": .array([
                        .object(["type": .string("text"), "text": .string("Issue #12: leak")]),
                        .object(["type": .string("text"), "text": .string("Issue #14: door")]),
                    ]),
                ]))]
            }
            return [Wire.reply(id: id, result: .object([
                "content": .array([.object(["type": .string("text"), "text": .string("rate limited")])]),
                "isError": .bool(true),
            ]))]
        }
        let (client, _) = try await connect(server)

        let result = try await client.callTool(
            "search_issues", arguments: .object(["query": .string("leak")]), timeout: .seconds(2)
        )
        #expect(result == MCPToolResult(text: "Issue #12: leak\nIssue #14: door", isError: false))
        #expect(seen.value.count == 1)
        #expect(seen.value[0].name == "search_issues")
        #expect(seen.value[0].arguments == ["query": .string("leak")])

        let failed = try await client.callTool("create_issue", arguments: .object([:]), timeout: .seconds(2))
        #expect(failed.isError)
        #expect(failed.text == "rate limited")
    }

    @Test func toolResultParsingCoversResourcesImagesAndStructuredContent() {
        let mixed = MCPClient.parseToolResult(.object([
            "content": .array([
                .object(["type": .string("text"), "text": .string("hello")]),
                .object(["type": .string("image"), "mimeType": .string("image/png")]),
                .object(["type": .string("audio"), "mimeType": .string("audio/mp4")]),
                .object(["type": .string("resource"), "resource": .object(["uri": .string("file:///notes.md")])]),
                .object(["type": .string("resource"), "resource": .object(["text": .string("inside")])]),
                .object(["type": .string("resource_link"), "uri": .string("https://example.test/page")]),
            ]),
        ]))
        #expect(mixed.text == """
        hello
        [image: image/png]
        [audio: audio/mp4]
        [resource: file:///notes.md]
        inside
        [link: https://example.test/page]
        """)
        #expect(!mixed.isError)

        // A server that only fills structuredContent still gives the model something.
        let structured = MCPClient.parseToolResult(.object([
            "structuredContent": .object(["count": .number(2)]),
        ]))
        #expect(structured.text.contains("\"count\""))
        #expect(structured.text.contains("2"))

        let empty = MCPClient.parseToolResult(.object(["content": .array([])]))
        #expect(empty.text == "(no output)")

        let error = MCPClient.parseToolResult(.object([
            "content": .array([.object(["type": .string("text"), "text": .string("nope")])]),
            "isError": .bool(true),
        ]))
        #expect(error.isError)

        let long = MCPClient.parseToolResult(
            .object(["content": .array([.object([
                "type": .string("text"),
                "text": .string(String(repeating: "a", count: 25) + String(repeating: "z", count: 25)),
            ])])]),
            limit: 10
        )
        #expect(long.text.hasPrefix("aaaaa"))
        #expect(long.text.hasSuffix("zzzzz"))
        #expect(long.text.contains("40 characters left out"))
    }

    @Test func aJSONRPCErrorSurfacesAsRPCError() async throws {
        let server = FakeServer()
        server.handler = { method, _, id in
            guard method == "tools/list" else { return [] }
            return [Wire.errorReply(id: id, code: -32602, message: "Bad tools/list params")]
        }
        let (client, _) = try await connect(server)

        var caught: MCPError?
        do {
            _ = try await client.listTools(timeout: .seconds(2))
        } catch let error as MCPError {
            caught = error
        }
        #expect(caught == MCPError.rpc(code: -32602, message: "Bad tools/list params"))
    }

    @Test func aRequestNobodyAnswersTimesOut() async throws {
        let server = FakeServer()  // answers the handshake, nothing else
        let (client, _) = try await connect(server)
        let clock = ContinuousClock()
        let started = clock.now

        var caught: MCPError?
        do {
            _ = try await client.callTool("search", arguments: .object([:]), timeout: .milliseconds(100))
        } catch let error as MCPError {
            caught = error
        }
        #expect(started.duration(to: clock.now) < .seconds(2))
        if case let .timeout(message)? = caught {
            // Regression: a sub-second timeout used to say "did not answer in 0 seconds".
            #expect(message == "The server did not answer in time.")
        } else {
            Issue.record("expected a timeout, got \(String(describing: caught))")
        }
    }

    @Test func aWholeSecondTimeoutCountsTheSeconds() async throws {
        let server = FakeServer()  // answers the handshake, nothing else
        let (client, _) = try await connect(server)
        let clock = ContinuousClock()
        let started = clock.now

        var caught: MCPError?
        do {
            _ = try await client.callTool("search", arguments: .object([:]), timeout: .seconds(1))
        } catch let error as MCPError {
            caught = error
        }
        #expect(started.duration(to: clock.now) < .seconds(3))
        let message = caught?.errorDescription ?? ""
        #expect(message == "The server did not answer in 1 second.")
        #expect(!message.contains("in time"))
    }

    @Test func aPingFromTheServerGetsAnEmptyResult() async throws {
        let server = FakeServer()
        let (client, transport) = try await connect(server)

        transport.emit(.object([
            "jsonrpc": .string("2.0"),
            "id": .number(31),
            "method": .string("ping"),
        ]))
        await waitFor { transport.sentMessages.count >= 3 }

        let reply = try #require(Wire.object(transport.sentMessages.last ?? .null))
        #expect(Wire.integer(reply["id"]) == 31)
        #expect(Wire.string(reply["jsonrpc"]) == "2.0")
        #expect(reply["error"] == nil)
        // The spec's answer to ping is an empty result, not a "not supported" error.
        let result = try #require(Wire.object(reply["result"] ?? .null))
        #expect(result.isEmpty)
        // The client is still usable afterwards.
        #expect(await client.server?.name == "Fake server")
    }

    @Test func aServerRequestWithAStringIDIsAnsweredWithThatSameID() async throws {
        let server = FakeServer()
        let (client, transport) = try await connect(server)

        transport.emit(.object([
            "jsonrpc": .string("2.0"),
            "id": .string("ping-1"),
            "method": .string("ping"),
        ]))
        await waitFor { transport.sentMessages.count >= 3 }

        let reply = try #require(Wire.object(transport.sentMessages.last ?? .null))
        #expect(Wire.string(reply["id"]) == "ping-1")
        #expect(reply["error"] == nil)
        #expect(Wire.object(reply["result"] ?? .null)?.isEmpty == true)
        #expect(await client.server?.name == "Fake server")
    }

    @Test func aServerRequestGetsANotSupportedAnswer() async throws {
        let server = FakeServer()
        let (client, transport) = try await connect(server)

        transport.emit(.object([
            "jsonrpc": .string("2.0"),
            "id": .number(77),
            "method": .string("sampling/createMessage"),
            "params": .object([:]),
        ]))
        await waitFor { transport.sentMessages.count >= 3 }

        let reply = try #require(Wire.object(transport.sentMessages.last ?? .null))
        #expect(Wire.integer(reply["id"]) == 77)
        #expect(Wire.string(reply["jsonrpc"]) == "2.0")
        let error = try #require(Wire.object(reply["error"] ?? .null))
        #expect(Wire.integer(error["code"]) == -32601)
        #expect(Wire.string(error["message"])?.contains("sampling/createMessage") == true)
        // The client is still usable afterwards.
        #expect(await client.server?.name == "Fake server")
    }

    @Test func closeAndTerminateEndCleanly() async throws {
        let server = FakeServer()
        let (client, transport) = try await connect(server)

        await client.close()
        #expect(transport.closes == 1)

        var caught: MCPError?
        do {
            _ = try await client.listTools(timeout: .seconds(1))
        } catch let error as MCPError {
            caught = error
        }
        #expect(caught == MCPError.notRunning)

        // terminate() is the synchronous stop used at quit: it reaches the transport at once.
        client.terminate()
        #expect(transport.terminates == 1)
    }
}

// MARK: - Stdio, end to end with a real process

/// A tiny MCP server speaking newline-delimited JSON-RPC on stdin/stdout. It writes its PID
/// to the file named by its first argument so the test can prove the process really went away.
private let pythonServerScript = #"""
import json
import os
import sys

if len(sys.argv) > 1:
    try:
        with open(sys.argv[1], "w") as handle:
            handle.write(str(os.getpid()))
    except OSError:
        pass

TOOLS = [
    {
        "name": "search_issues",
        "title": "Search issues",
        "description": "Find issues matching a query",
        "inputSchema": {
            "type": "object",
            "properties": {"query": {"type": "string"}},
            "required": ["query"],
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "create_issue",
        "description": "Open a new issue",
        "inputSchema": {"type": "object", "properties": {"title": {"type": "string"}}},
        "annotations": {"readOnlyHint": False, "destructiveHint": False},
    },
]


def send(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        message = json.loads(line)
    except ValueError:
        continue
    method = message.get("method")
    identifier = message.get("id")
    if method == "initialize":
        requested = (message.get("params") or {}).get("protocolVersion", "2025-06-18")
        send({"jsonrpc": "2.0", "id": identifier, "result": {
            "protocolVersion": requested,
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "Python test server", "version": "0.1"},
        }})
    elif method == "notifications/initialized":
        pass
    elif method == "tools/list":
        send({"jsonrpc": "2.0", "id": identifier, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        params = message.get("params") or {}
        name = params.get("name")
        arguments = params.get("arguments") or {}
        if name == "search_issues":
            text = "Found 2 issues for " + str(arguments.get("query", ""))
            send({"jsonrpc": "2.0", "id": identifier, "result": {"content": [{"type": "text", "text": text}]}})
        else:
            send({"jsonrpc": "2.0", "id": identifier, "result": {
                "content": [{"type": "text", "text": "No such tool"}],
                "isError": True,
            }})
    elif identifier is not None:
        send({"jsonrpc": "2.0", "id": identifier, "error": {
            "code": -32601,
            "message": "Unknown method " + str(method),
        }})
"""#

@Suite("MCP stdio transport", .serialized)
struct MCPStdioTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)")

    /// Writes the test server and returns its path.
    private func writeServerScript() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try pythonServerScript.write(to: script, atomically: true, encoding: .utf8)
        return script
    }

    @Test(.needsAMac) func talksToARealServerAndStopsIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = try writeServerScript()
        let pidFile = directory.appendingPathComponent("server.pid")
        let transport = StdioTransport(configuration: .init(
            command: "/usr/bin/python3", arguments: [script.path, pidFile.path]
        ))
        let client = MCPClient(transport: transport)
        defer { client.terminate() }

        try await client.connect(timeout: .seconds(5))
        let info = await client.server
        #expect(info?.name == "Python test server")
        #expect(info?.version == "0.1")
        #expect(info?.protocolVersion == "2025-06-18")

        let tools = try await client.listTools(timeout: .seconds(5))
        #expect(tools.map(\.name) == ["search_issues", "create_issue"])
        #expect(tools.first?.isReadOnly == true)

        let found = try await client.callTool(
            "search_issues", arguments: .object(["query": .string("villa")]), timeout: .seconds(5)
        )
        #expect(found.text == "Found 2 issues for villa")
        #expect(!found.isError)

        let refused = try await client.callTool("create_issue", arguments: .object([:]), timeout: .seconds(5))
        #expect(refused.isError)
        #expect(refused.text == "No such tool")

        // The server wrote its PID down when it started, so the test can prove it dies.
        await waitFor { FileManager.default.fileExists(atPath: pidFile.path) }
        let pidText = try #require(try? String(contentsOf: pidFile, encoding: .utf8))
        let pid = try #require(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))

        await client.close()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while kill(pid, 0) == 0, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(kill(pid, 0) != 0, "the server process should be gone after close()")

        var caught: MCPError?
        do {
            _ = try await client.listTools(timeout: .milliseconds(200))
        } catch let error as MCPError {
            caught = error
        }
        #expect(caught == MCPError.notRunning)
    }

    @Test func aBogusCommandFailsReadablyInsteadOfHanging() async throws {
        let missing = "/nonexistent/muster-mcp-server-\(UUID().uuidString)"
        let transport = StdioTransport(configuration: .init(command: missing, arguments: []))
        let client = MCPClient(transport: transport)
        defer { client.terminate() }
        let clock = ContinuousClock()
        let started = clock.now

        var caught: Error?
        do {
            try await client.connect(timeout: .seconds(5))
        } catch {
            caught = error
        }
        let error = try #require(caught)
        #expect(started.duration(to: clock.now) < .seconds(3))
        #expect(error is MCPError)
        #expect(!(error.localizedDescription).isEmpty)
        if let mcp = error as? MCPError, case .timeout = mcp {
            Issue.record("a missing command should fail, not time out")
        }
        // The message should name the command or explain that nothing is running.
        let description = error.localizedDescription
        #expect(description.contains(missing) || description.lowercased().contains("not running"))
    }
}

// MARK: - HTTP, answered by a URLProtocol stub

/// Hands every request to a static handler, so the transport talks to a server written in the
/// test. Install one with `install`, and always reset it in a `defer`.
final class StubURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let box = Locked<Handler?>(nil)

    static func install(_ handler: @escaping Handler) { box.value = handler }
    static func reset() { box.value = nil }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func response(
        for request: URLRequest, status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
        )!
    }

    /// `URLSession` often turns a request body into a stream before a URLProtocol sees it.
    static func bodyData(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let size = 4_096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: size)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.box.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// One request the transport made, as the test needs to see it.
private struct StubCall {
    let httpMethod: String
    let rpcMethod: String?
    let body: [String: JSONValue]
    let sessionID: String?
    let protocolVersion: String?
    let accept: String?
    let contentType: String?
    let apiKey: String?
}

@Suite("MCP HTTP transport", .serialized)
struct MCPHTTPTests {
    private static func record(_ request: URLRequest, into records: Locked<[StubCall]>) -> StubCall {
        let body = StubURLProtocol.bodyData(request)
        let json = Wire.object(Wire.decode(body) ?? .null) ?? [:]
        let call = StubCall(
            httpMethod: request.httpMethod ?? "",
            rpcMethod: Wire.string(json["method"]),
            body: json,
            sessionID: request.value(forHTTPHeaderField: "Mcp-Session-Id"),
            protocolVersion: request.value(forHTTPHeaderField: "MCP-Protocol-Version"),
            accept: request.value(forHTTPHeaderField: "Accept"),
            contentType: request.value(forHTTPHeaderField: "Content-Type"),
            apiKey: request.value(forHTTPHeaderField: "X-Api-Key")
        )
        records.value.append(call)
        return call
    }

    @Test func postsJSONAndEchoesTheSessionID() async throws {
        let records = Locked<[StubCall]>([])
        StubURLProtocol.install { request in
            let call = Self.record(request, into: records)
            if call.httpMethod == "DELETE" {
                return (StubURLProtocol.response(for: request, status: 202, headers: [:]), Data())
            }
            switch call.rpcMethod {
            case "initialize":
                let reply = Wire.reply(id: call.body["id"], result: .object([
                    "protocolVersion": .string("2025-06-18"),
                    "capabilities": .object([:]),
                    "serverInfo": .object(["name": .string("HTTP test server"), "version": .string("2.0")]),
                ]))
                return (
                    StubURLProtocol.response(for: request, headers: [
                        "Content-Type": "application/json",
                        "Mcp-Session-Id": "session-42",
                    ]),
                    Wire.encode(reply)
                )
            case "tools/list":
                let reply = Wire.reply(id: call.body["id"], result: .object([
                    "tools": .array([
                        .object([
                            "name": .string("search_issues"),
                            "description": .string("Find issues"),
                            "annotations": .object(["readOnlyHint": .bool(true)]),
                        ]),
                    ]),
                ]))
                return (StubURLProtocol.response(for: request), Wire.encode(reply))
            default:
                // notifications/initialized and anything else: accepted, no content.
                return (StubURLProtocol.response(for: request, status: 202, headers: [:]), Data())
            }
        }
        defer { StubURLProtocol.reset() }

        let transport = HTTPTransport(
            url: URL(string: "https://mcp.test/mcp")!,
            headers: ["X-Api-Key": "secret"],
            session: StubURLProtocol.session()
        )
        let client = MCPClient(transport: transport)
        try await client.connect(timeout: .seconds(5))
        let info = await client.server
        #expect(info?.name == "HTTP test server")
        let tools = try await client.listTools(timeout: .seconds(5))
        #expect(tools.map(\.name) == ["search_issues"])
        await client.close()

        let calls = records.value
        let initialize = try #require(calls.first { $0.rpcMethod == "initialize" })
        #expect(initialize.httpMethod == "POST")
        #expect(initialize.accept == "application/json, text/event-stream")
        #expect(initialize.contentType == "application/json")
        #expect(initialize.apiKey == "secret")
        #expect(initialize.sessionID == nil)
        #expect(initialize.protocolVersion == nil)
        #expect(Wire.string(initialize.body["jsonrpc"]) == "2.0")
        let params = try #require(Wire.object(initialize.body["params"] ?? .null))
        #expect(Wire.string(params["protocolVersion"]) == "2025-06-18")
        #expect((Wire.object(params["capabilities"] ?? .null) ?? [:]).isEmpty)
        #expect(Wire.string(Wire.object(params["clientInfo"] ?? .null)?["name"] ?? .null) == "Muster")

        // The negotiated session and protocol version are echoed on every later request.
        let initialized = try #require(calls.first { $0.rpcMethod == "notifications/initialized" })
        #expect(initialized.sessionID == "session-42")
        #expect(initialized.protocolVersion == "2025-06-18")
        let listed = try #require(calls.first { $0.rpcMethod == "tools/list" })
        #expect(listed.sessionID == "session-42")
        #expect(listed.protocolVersion == "2025-06-18")

        // Closing says goodbye to the session.
        let deleted = try #require(calls.first { $0.httpMethod == "DELETE" })
        #expect(deleted.sessionID == "session-42")
    }

    @Test func readsResponsesFromServerSentEvents() async throws {
        let records = Locked<[StubCall]>([])
        StubURLProtocol.install { request in
            let call = Self.record(request, into: records)
            if call.httpMethod == "DELETE" {
                return (StubURLProtocol.response(for: request, status: 202, headers: [:]), Data())
            }
            switch call.rpcMethod {
            case "initialize":
                let reply = Wire.reply(id: call.body["id"], result: .object([
                    "protocolVersion": .string("2025-06-18"),
                    "capabilities": .object([:]),
                    "serverInfo": .object(["name": .string("SSE test server"), "version": .string("1.0")]),
                ]))
                return (
                    StubURLProtocol.response(for: request, headers: [
                        "Content-Type": "application/json",
                        "Mcp-Session-Id": "sse-session",
                    ]),
                    Wire.encode(reply)
                )
            case "tools/call":
                let reply = Wire.reply(id: call.body["id"], result: .object([
                    "content": .array([
                        .object(["type": .string("text"), "text": .string("Villa Olivar: 2,600 €")]),
                        .object(["type": .string("image"), "mimeType": .string("image/png")]),
                    ]),
                ]))
                let stream = ": keep-alive\n\ndata: " + String(decoding: Wire.encode(reply), as: UTF8.self) + "\n\n"
                return (
                    StubURLProtocol.response(for: request, headers: [
                        "Content-Type": "text/event-stream; charset=utf-8",
                    ]),
                    Data(stream.utf8)
                )
            default:
                return (StubURLProtocol.response(for: request, status: 202, headers: [:]), Data())
            }
        }
        defer { StubURLProtocol.reset() }

        let transport = HTTPTransport(
            url: URL(string: "https://mcp.test/mcp")!,
            session: StubURLProtocol.session()
        )
        let client = MCPClient(transport: transport)
        try await client.connect(timeout: .seconds(5))
        let result = try await client.callTool(
            "search_issues", arguments: .object(["query": .string("villa")]), timeout: .seconds(5)
        )
        #expect(result.text == "Villa Olivar: 2,600 €\n[image: image/png]")
        #expect(!result.isError)
        await client.close()

        let calls = records.value
        let summoned = try #require(calls.first { $0.rpcMethod == "tools/call" })
        #expect(summoned.sessionID == "sse-session")
        let params = try #require(Wire.object(summoned.body["params"] ?? .null))
        #expect(Wire.string(params["name"]) == "search_issues")
        #expect(Wire.string(Wire.object(params["arguments"] ?? .null)?["query"]) == "villa")
    }

    @Test func aNon2xxBodyWithoutAnIDFailsAsHTTPAtOnce() async throws {
        StubURLProtocol.install { request in
            let body = #"{"jsonrpc":"2.0","error":{"code":401,"message":"Bad credentials"}}"#
            return (
                StubURLProtocol.response(for: request, status: 401),
                Data(body.utf8)
            )
        }
        defer { StubURLProtocol.reset() }

        let transport = HTTPTransport(
            url: URL(string: "https://mcp.test/mcp")!, session: StubURLProtocol.session()
        )
        let client = MCPClient(transport: transport)
        let clock = ContinuousClock()
        let started = clock.now
        var caught: MCPError?
        do {
            try await client.connect(timeout: .seconds(5))
        } catch let error as MCPError {
            caught = error
        }
        // Regression: this body has no id, so it belongs to no request. It used to be yielded
        // and left the handshake waiting for the timeout; now it is an HTTP error at once.
        #expect(started.duration(to: clock.now) < .seconds(2))
        if case let .http(status, body)? = caught {
            #expect(status == 401)
            #expect(body.contains("Bad credentials"))
        } else {
            Issue.record("expected an HTTP error, got \(String(describing: caught))")
        }
        if let mcp = caught, case .timeout = mcp {
            Issue.record("an id-less 401 body must not become a timeout")
        }
    }

    @Test func aNon2xxPlainBodyFailsAsHTTP() async throws {
        StubURLProtocol.install { request in
            (
                StubURLProtocol.response(for: request, status: 500, headers: ["Content-Type": "text/plain"]),
                Data("the server exploded".utf8)
            )
        }
        defer { StubURLProtocol.reset() }

        let transport = HTTPTransport(
            url: URL(string: "https://mcp.test/mcp")!, session: StubURLProtocol.session()
        )
        let client = MCPClient(transport: transport)
        var caught: MCPError?
        do {
            try await client.connect(timeout: .seconds(5))
        } catch let error as MCPError {
            caught = error
        }
        if case let .http(status, body)? = caught {
            #expect(status == 500)
            #expect(body.contains("the server exploded"))
        } else {
            Issue.record("expected an HTTP error, got \(String(describing: caught))")
        }
    }

    @Test func aNon2xxJSONRPCErrorWithTheRequestIDResolvesTheCall() async throws {
        StubURLProtocol.install { request in
            let json = Wire.object(Wire.decode(StubURLProtocol.bodyData(request)) ?? .null) ?? [:]
            let reply = Wire.errorReply(id: json["id"], code: 401, message: "Bad credentials")
            return (StubURLProtocol.response(for: request, status: 401), Wire.encode(reply))
        }
        defer { StubURLProtocol.reset() }

        let transport = HTTPTransport(
            url: URL(string: "https://mcp.test/mcp")!, session: StubURLProtocol.session()
        )
        let client = MCPClient(transport: transport)
        var caught: MCPError?
        do {
            try await client.connect(timeout: .seconds(5))
        } catch let error as MCPError {
            caught = error
        }
        // A JSON-RPC error that names our request is the server refusing it, not a broken URL.
        #expect(caught == MCPError.rpc(code: 401, message: "Bad credentials"))
    }
}

@Suite("Lean connector results")
struct LeanJSONTests {
    @Test func whatNobodyReadsGoesAndTheOrderStays() {
        let raw = #"{"total_count": 2, "items": [{"url": "https://api.github.com/x/1", "html_url": "https://github.com/x/1", "node_id": "abc", "events_url": "https://hub.test/e{/privacy}", "title": "One \"a\"", "closed_at": null, "body": "", "labels": [], "n": 1.50}, {"title": "Dos ñ"}]}"#
        #expect(LeanJSON.compact(raw) == #"{"total_count":2,"items":[{"html_url":"https://github.com/x/1","title":"One \"a\"","labels":[],"n":1.50},"# + "\n" + #"{"title":"Dos ñ"}]}"#)
    }

    @Test func textAndBrokenJSONAreLeftAlone() {
        for text in ["Two issues are open.", #"{"a": 1"#, #"{"a": 1} trailing"#, "[1, 2,]", "", "[draft] hello"] {
            #expect(LeanJSON.compact(text) == nil)
        }
    }

    @Test func aLongListKeepsEveryItemAndTheWholeIsSaved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = (1...20).map { #"{"number":\#($0),"body":"\#(String(repeating: "b", count: 3_000))"}"# }
        let raw = "[" + items.joined(separator: ",") + "]"
        let lean = try #require(LeanJSON.compact(raw))
        let spill = ToolSpill(root: folder)
        let shown = ToolOutput.bounded(lean, tool: "use_connector_tool", spill: spill)
        #expect(shown.count < ToolOutput.inlineLimit + 400)
        #expect(shown.contains(#""number":1,"#) && shown.contains(#""number":20,"#))
        // What was saved is all of it, one item a line, so the twentieth can be read alone.
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path).first)
        #expect(shown.contains(name))
        let last = try spill.read(name, offset: 20, limit: 1)
        #expect(last.contains(#""number":20"#) && last.count > 3_000 && !last.contains(#""number":19"#))
    }

    @Test func aCardNeverKeepsTheWholeOfALongResult() {
        #expect(ToolOutput.forCard("short") == "short")
        #expect(ToolOutput.forCard(String(repeating: "x", count: 90_000)).count < 13_000)
    }

    @Test func requestsAreTheSameBytesWhateverTheOrderTheyWereBuiltIn() throws {
        let one = try JSONEncoder.request.encode(JSONValue.object(["b": .number(1), "a": .object(["z": .null, "y": .bool(true)])]))
        #expect(String(decoding: one, as: UTF8.self) == #"{"a":{"y":true,"z":null},"b":1}"#)
    }

    /// Set `MUSTER_LEAN_SAMPLE` to a saved response to see what it comes down to.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MUSTER_LEAN_SAMPLE"] != nil))
    func measuresASavedResponse() throws {
        let path = try #require(ProcessInfo.processInfo.environment["MUSTER_LEAN_SAMPLE"])
        let raw = try String(contentsOfFile: path, encoding: .utf8)
        let clock = ContinuousClock()
        var lean = ""
        let took = clock.measure { lean = LeanJSON.compact(raw) ?? raw }
        let digest = LeanJSON.digest(raw, limit: ToolOutput.inlineLimit)
        print("LEAN raw \(raw.count) compact \(lean.count) digest \(digest?.count ?? -1) items \(ToolResult(digest ?? lean).rows.count) in \(took)")
        print("LEAN before: items the model saw \(ToolResult(Retention.headTail(Retention.headTail(raw, limit: 12_000), limit: 6_000)).rows.count)")
    }
}
