import Foundation
#if os(macOS)
import Network

/// A one-shot web server on 127.0.0.1 that catches the browser coming back from a sign-in
/// (RFC 8252). It answers the first request to /callback with a short page and stops.
public final class LoopbackReceiver: @unchecked Sendable {
    public let redirect: URL
    private let callbackPath: String
    private let listener: NWListener
    private let lock = NSLock()
    private var settled: Result<URL, Error>?
    private var waiter: CheckedContinuation<URL, Error>?

    private init(listener: NWListener, port: UInt16, path: String) {
        self.listener = listener
        callbackPath = path
        // An empty path is the root, which desktop sign-in (Google) expects: http://127.0.0.1:port
        let suffix = path.isEmpty ? "" : path
        redirect = URL(string: "http://127.0.0.1:\(port)\(suffix)")!
    }

    deinit { listener.cancel() }

    /// Listens on a free port on the loopback interface only.
    /// `path` is the callback the browser must hit, for example `/callback`.
    public static func start(path: String = "/callback") async throws -> LoopbackReceiver {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "muster.loopback")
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
        let receiver = LoopbackReceiver(listener: listener, port: port, path: path)
        listener.newConnectionHandler = { [weak receiver] connection in
            receiver?.handle(connection, on: queue)
        }
        return receiver
    }

    /// The URL the browser came back to. Stops listening once it has it.
    public func waitForCallback(timeout: TimeInterval = 300) async throws -> URL {
        defer { listener.cancel() }
        return try await withThrowingTaskGroup(of: URL.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        self.lock.lock()
                        if let settled = self.settled {
                            self.lock.unlock()
                            continuation.resume(with: settled)
                        } else {
                            self.waiter = continuation
                            self.lock.unlock()
                        }
                    }
                } onCancel: {
                    self.finish(.failure(CancellationError()))
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw OAuthError.timedOut
            }
            defer { group.cancelAll() }
            do {
                return try await group.next()!
            } catch {
                // Release the waiting half so the group can finish.
                self.finish(.failure(error))
                throw error
            }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let waiter = self.waiter
        self.waiter = nil
        if settled == nil { settled = result }
        lock.unlock()
        waiter?.resume(with: result)
    }

    private func handle(_ connection: NWConnection, on queue: DispatchQueue) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return connection.cancel() }
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            let target = request.split(separator: " ", maxSplits: 2).dropFirst().first.map(String.init) ?? ""
            let isCallback = self.callbackPath.isEmpty
                ? (target == "/" || target.hasPrefix("/?"))
                : target.hasPrefix(self.callbackPath)
            let page = isCallback
                ? "<!doctype html><meta charset=utf-8><title>Muster</title><body style=\"font:15px -apple-system;padding:48px\"><b>Connected.</b><p>You can close this tab and go back to Muster.</p>"
                : "<!doctype html><title>Muster</title>Not here."
            let status = isCallback ? "200 OK" : "404 Not Found"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if isCallback, let url = URL(string: "http://127.0.0.1" + target) {
                self.finish(.success(url))
            }
        }
    }
}
#endif

/// True the first time it is asked, false after.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}
