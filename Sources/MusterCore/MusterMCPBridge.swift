import Foundation
#if os(macOS)
import Network
import Security
#endif

/// Connection details for one teammate's scoped Muster MCP bridge endpoint on 127.0.0.1.
public struct MCPBridgeEndpoint: Equatable, Sendable {
    public let url: URL
    public let token: String

    public init(url: URL, token: String) {
        self.url = url
        self.token = token
    }
}

#if os(macOS)
/// Lightweight local Streamable HTTP MCP server on 127.0.0.1 that exposes Muster's crew tools
/// (handoffs, shared memory, room posts, Daytona) to local coding CLIs running in `.ownTools` mode
/// (Claude Code, Codex, OpenCode; ADR 0057). Secured with a random per-session 256-bit bearer token
/// kept in memory only.
public final class MusterMCPBridge: @unchecked Sendable {
    public typealias ToolLister = @Sendable (UUID) async -> [ToolSpec]
    public typealias ToolCaller = @Sendable (UUID, String, [String: JSONValue]) async -> (text: String, isError: Bool)

    public let port: UInt16
    public let token: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.muster.mcp-bridge")
    private let listTools: ToolLister
    private let callTool: ToolCaller
    private static let maxRequestBytes = 2 * 1024 * 1024

    private init(listener: NWListener, port: UInt16, token: String, listTools: @escaping ToolLister, callTool: @escaping ToolCaller) {
        self.listener = listener
        self.port = port
        self.token = token
        self.listTools = listTools
        self.callTool = callTool
    }

    deinit { listener.cancel() }

    public func stop() {
        listener.cancel()
    }

    /// Scoped endpoint for one teammate: the agent UUID in the path binds every MCP call to that
    /// teammate's own permissions, memories, and rooms.
    public func endpoint(for agentID: UUID) -> MCPBridgeEndpoint {
        MCPBridgeEndpoint(
            url: URL(string: "http://127.0.0.1:\(port)/mcp/\(agentID.uuidString)")!,
            token: token
        )
    }

    /// Starts listening on a free loopback-only port with a fresh random 256-bit bearer token.
    public static func start(
        listTools: @escaping ToolLister,
        callTool: @escaping ToolCaller
    ) async throws -> MusterMCPBridge {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "app.muster.mcp-bridge")
        let token = generateToken()
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.first() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case let .failed(error):
                    if resumed.first() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { _ in }
            listener.start(queue: queue)
        }
        let bridge = MusterMCPBridge(
            listener: listener, port: port, token: token, listTools: listTools, callTool: callTool
        )
        listener.newConnectionHandler = { [weak bridge] connection in
            bridge?.accept(connection)
        }
        return bridge
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for index in a.indices { diff |= a[index] ^ b[index] }
        return diff == 0
    }

    // MARK: - HTTP handling

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        readRequest(connection, buffer: Data())
    }

    private func readRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if error != nil { connection.cancel(); return }
            var combined = buffer
            if let chunk { combined.append(chunk) }
            if combined.count > Self.maxRequestBytes {
                self.sendHTTP(connection, status: "413 Payload Too Large", body: Data())
                return
            }
            if let parsed = Self.parseHTTPRequest(combined) {
                Task { await self.handle(parsed, on: connection) }
                return
            }
            if isComplete {
                self.sendHTTP(connection, status: "400 Bad Request", body: Data())
                return
            }
            self.readRequest(connection, buffer: combined)
        }
    }

    struct HTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    static func parseHTTPRequest(_ data: Data) -> HTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else { return nil }
        let headData = data[..<headerEnd.lowerBound]
        let headText = String(decoding: headData, as: UTF8.self)
        let lines = headText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        let bodyStart = headerEnd.upperBound
        let expectedLength = headers["content-length"].flatMap(Int.init) ?? 0
        guard data.count - bodyStart >= expectedLength else { return nil }
        let body = Data(data[bodyStart..<(bodyStart + expectedLength)])
        return HTTPRequest(method: String(parts[0]), path: String(parts[1]), headers: headers, body: body)
    }

    private func handle(_ request: HTTPRequest, on connection: NWConnection) async {
        // Authenticate every request against the in-memory session token.
        let auth = request.headers["authorization"] ?? ""
        let expected = "Bearer \(token)"
        guard Self.constantTimeEqual(auth, expected) else {
            sendHTTP(connection, status: "401 Unauthorized", body: Data("{\"error\":\"unauthorized\"}".utf8))
            return
        }
        guard request.method == "POST" else {
            sendHTTP(connection, status: "405 Method Not Allowed", body: Data())
            return
        }
        let cleanPath = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        let prefix = "/mcp/"
        guard cleanPath.hasPrefix(prefix),
              let agentID = UUID(uuidString: String(cleanPath.dropFirst(prefix.count)))
        else {
            sendHTTP(connection, status: "404 Not Found", body: Data())
            return
        }
        guard let payload = try? JSONDecoder().decode(JSONValue.self, from: request.body),
              case let .object(rpc) = payload,
              case let .string(method) = rpc["method"]
        else {
            sendJSONRPC(connection, id: .null, error: (-32600, "Invalid JSON-RPC request"))
            return
        }

        let id = rpc["id"]
        switch method {
        case "notifications/initialized", "notifications/cancelled":
            sendHTTP(connection, status: "202 Accepted", body: Data())
        case "initialize":
            let result: JSONValue = .object([
                "protocolVersion": .string("2024-11-05"),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("muster"), "version": .string("1.0")]),
            ])
            sendJSONRPC(connection, id: id ?? .null, result: result)
        case "ping":
            sendJSONRPC(connection, id: id ?? .null, result: .object([:]))
        case "tools/list":
            let specs = await listTools(agentID)
            let tools: [JSONValue] = specs.map { spec in
                .object([
                    "name": .string(spec.name),
                    "description": .string(spec.description),
                    "inputSchema": spec.parameters,
                ])
            }
            sendJSONRPC(connection, id: id ?? .null, result: .object(["tools": .array(tools)]))
        case "tools/call":
            guard case let .object(params) = rpc["params"],
                  case let .string(toolName) = params["name"]
            else {
                sendJSONRPC(connection, id: id ?? .null, error: (-32602, "Missing tool name"))
                return
            }
            let args: [String: JSONValue]
            if case let .object(dict) = params["arguments"] {
                args = dict
            } else {
                args = [:]
            }
            let outcome = await callTool(agentID, toolName, args)
            let result: JSONValue = .object([
                "content": .array([
                    .object(["type": .string("text"), "text": .string(outcome.text)]),
                ]),
                "isError": .bool(outcome.isError),
            ])
            sendJSONRPC(connection, id: id ?? .null, result: result)
        default:
            if id == nil {
                sendHTTP(connection, status: "202 Accepted", body: Data())
            } else {
                sendJSONRPC(connection, id: id ?? .null, error: (-32601, "Method not found: \(method)"))
            }
        }
    }

    private func sendJSONRPC(_ connection: NWConnection, id: JSONValue, result: JSONValue) {
        let envelope: JSONValue = .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
        let body = (try? JSONEncoder().encode(envelope)) ?? Data()
        sendHTTP(connection, status: "200 OK", body: body)
    }

    private func sendJSONRPC(_ connection: NWConnection, id: JSONValue, error: (Int, String)) {
        let envelope: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object(["code": .number(Double(error.0)), "message": .string(error.1)]),
        ])
        let body = (try? JSONEncoder().encode(envelope)) ?? Data()
        sendHTTP(connection, status: "200 OK", body: body)
    }

    private func sendHTTP(_ connection: NWConnection, status: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}
#endif
