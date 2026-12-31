import Foundation
#if os(macOS)
import Network
#endif

/// What a webhook request is answered with: an HTTP status and a short plain-text line.
public struct WebhookReply: Sendable {
    public var status: Int
    public var text: String

    public init(status: Int, text: String) {
        self.status = status
        self.text = text
    }
}

#if os(macOS)
/// A small HTTP listener on the loopback interface for routine webhooks (ADR 0069). The handler
/// gets the method, the path without its query, and the body as text. Nothing is reachable from
/// another machine, and a request body is capped at 32 KiB.
public final class WebhookServer: @unchecked Sendable {
    public static let maxRequestBytes = 32 * 1024

    public let port: UInt16
    private let listener: NWListener
    private let handler: @Sendable (_ method: String, _ path: String, _ body: String) async -> WebhookReply
    private let queue = DispatchQueue(label: "muster.webhooks")

    private init(
        listener: NWListener, port: UInt16,
        handler: @escaping @Sendable (_ method: String, _ path: String, _ body: String) async -> WebhookReply
    ) {
        self.listener = listener
        self.port = port
        self.handler = handler
    }

    deinit { listener.cancel() }

    public func stop() { listener.cancel() }

    /// Listens on `port` (0 for any free one) on 127.0.0.1 only.
    public static func start(
        port: UInt16,
        handler: @escaping @Sendable (_ method: String, _ path: String, _ body: String) async -> WebhookReply
    ) async throws -> WebhookServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "muster.webhooks")
        let bound: UInt16 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumed = Once()
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if resumed.first() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                    case let .waiting(error):
                        listener.cancel()
                        if resumed.first() { continuation.resume(throwing: error) }
                    case let .failed(error): if resumed.first() { continuation.resume(throwing: error) }
                    case .cancelled: if resumed.first() { continuation.resume(throwing: CancellationError()) }
                    default: break
                    }
                }
                listener.newConnectionHandler = { $0.cancel() }
                listener.start(queue: queue)
            }
        } onCancel: {
            listener.cancel()
        }
        let server = WebhookServer(listener: listener, port: bound, handler: handler)
        listener.newConnectionHandler = { [weak server] connection in server?.accept(connection) }
        return server
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, _ in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > 16_384 {
                    self.respond(connection, WebhookReply(status: 431, text: "Request header too large."))
                } else if isComplete {
                    connection.cancel()
                } else {
                    self.receive(connection, buffer: buffer)
                }
                return
            }
            let header = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
            let length = Self.contentLength(of: header)
            guard length <= Self.maxRequestBytes else {
                self.respond(connection, WebhookReply(status: 413, text: "Payload too large."))
                return
            }
            let bodyStart = headerEnd.upperBound
            if buffer.count - bodyStart >= length || isComplete {
                let bodyEnd = min(buffer.endIndex, bodyStart + length)
                let body = String(decoding: buffer[bodyStart..<bodyEnd], as: UTF8.self)
                let lines = header.components(separatedBy: "\r\n")
                let parts = (lines.first ?? "").split(separator: " ")
                let method = parts.count > 0 ? String(parts[0]) : ""
                let target = parts.count > 1 ? String(parts[1]) : ""
                let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                let handler = self.handler
                Task {
                    let reply = await handler(method, path, body)
                    self.respond(connection, reply)
                }
            } else if buffer.count > Self.maxRequestBytes + 32_768 {
                self.respond(connection, WebhookReply(status: 413, text: "Payload too large."))
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private static func contentLength(of header: String) -> Int {
        for line in header.components(separatedBy: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  String(parts[0]).trimmingCharacters(in: .whitespaces).lowercased() == "content-length"
            else { continue }
            return max(0, Int(String(parts[1]).trimmingCharacters(in: .whitespaces)) ?? 0)
        }
        return 0
    }

    private func respond(_ connection: NWConnection, _ reply: WebhookReply) {
        let reason: String = switch reply.status {
        case 200: "OK"
        case 202: "Accepted"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Payload Too Large"
        case 431: "Request Header Fields Too Large"
        default: reply.status == 404 ? "Not Found" : "Error"
        }
        let response = "HTTP/1.1 \(reply.status) \(reason)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(reply.text.utf8.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            + reply.text
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
#endif
