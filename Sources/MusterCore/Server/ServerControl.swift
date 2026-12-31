import Foundation

/// One command from the server's owner. Everything but `op` depends on it.
public struct ControlRequest: Codable, Sendable {
    public static let version = 1
    public var v = Self.version
    public var op: String
    public var teammate: String?
    public var text: String?
    /// Made by whoever sends. The same one twice is one message.
    public var id: String?
    public var card: String?
    public var approve: Bool?
    public var after: Int?
    public var limit: Int?
    public var routine: String?
    public var title: String?
    public var schedule: Schedule?
    public var enabled: Bool?
    public var dryRun: Bool?
    public var path: String?

    public init(_ op: String) { self.op = op }
}

public enum ControlAnswer: Codable, Equatable, Sendable {
    case success(JSONValue)
    case failure(String)

    private enum CodingKeys: String, CodingKey { case ok, result, error }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self = try box.decode(Bool.self, forKey: .ok)
            ? .success(box.decodeIfPresent(JSONValue.self, forKey: .result) ?? .null) : .failure(box.decode(String.self, forKey: .error))
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .success(result):
            try box.encode(true, forKey: .ok)
            try box.encode(result, forKey: .result)
        case let .failure(why):
            try box.encode(false, forKey: .ok)
            try box.encode(why, forKey: .error)
        }
    }
}

/// Where the server listens: a socket in a folder of its own that only its user can open, and that checks who
/// opened it. There is no port. Clients on other machines come later, with a protocol of their own.
final class ServerControl: @unchecked Sendable {
    static let largest = 1024 * 1024
    /// Connections at once. The rest wait their turn at the door.
    private static let most = 16

    private let lock = NSLock()
    private var fd: Int32?
    private let path: String
    private let slots = DispatchSemaphore(value: ServerControl.most)

    init(path: String, answer: @escaping @Sendable (ControlRequest) async -> ControlAnswer) throws {
        self.path = path
        let listener = try UnixSocket.listen(at: path)
        fd = listener
        let slots = slots
        Thread.detachNewThread { [weak self] in
            while true {
                slots.wait()
                let one = accept(listener, nil, nil)
                guard one >= 0 else {
                    slots.signal()
                    if self?.isOpen != true { return }
                    usleep(50_000)
                    continue
                }
                Thread.detachNewThread {
                    Self.serve(one, answer) {
                        close(one)
                        slots.signal()
                    }
                }
            }
        }
    }

    private var isOpen: Bool { lock.withLock { fd != nil } }

    func stop() {
        lock.withLock {
            guard let fd else { return }
            UnixSocket.hangUp(fd)
            close(fd)
            unlink(path)
            self.fd = nil
        }
    }

    deinit { stop() }

    private static func serve(
        _ fd: Int32, _ answer: @escaping @Sendable (ControlRequest) async -> ControlAnswer, done: @escaping @Sendable () -> Void
    ) {
        // The file's permissions say the same. This holds if somebody changes them.
        guard let user = UnixSocket.user(at: fd), user == getuid() || user == 0,
              let data = try? UnixSocket.receive(on: fd, atMost: largest, until: Date().addingTimeInterval(10)) else { return done() }
        Task.detached {
            let reply: ControlAnswer = if let request = try? JSONDecoder().decode(ControlRequest.self, from: data) {
                await answer(request)
            } else {
                .failure("That is not a command this server understands.")
            }
            let bytes = (try? JSONEncoder().encode(reply)) ?? Data()
            Thread.detachNewThread {
                try? UnixSocket.send(bytes, on: fd, until: Date().addingTimeInterval(10))
                done()
            }
        }
    }

    /// Sends one command and waits for its answer, from another process.
    public static func ask(_ request: ControlRequest, at path: String, timeout: TimeInterval = 60) throws -> ControlAnswer {
        let deadline = Date().addingTimeInterval(timeout)
        let fd: Int32
        do { fd = try UnixSocket.connect(to: path) } catch { throw ServerProblem("There is no Muster Server at \(path).") }
        defer { close(fd) }
        do {
            try UnixSocket.send(JSONEncoder().encode(request), on: fd, until: deadline)
            let data = try UnixSocket.receive(on: fd, atMost: 64 * 1024 * 1024, until: deadline)
            return try JSONDecoder().decode(ControlAnswer.self, from: data)
        } catch {
            throw ServerProblem("The server did not answer. What was asked may have been done.")
        }
    }
}

/// What the server says on its error output, a line of JSON each: what happened and to which thing, by its id.
/// Never what anyone wrote, a command, a path or a key.
public final class ServerLog: @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String] = []
    private let write: @Sendable (String) -> Void

    public init(_ write: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) {
        self.write = write
    }

    func hide(_ secret: String) { lock.withLock { if secret.count >= 6 { secrets.append(secret) } } }

    func hidden(_ text: String) -> String {
        lock.withLock { secrets }.reduce(text) { $0.replacingOccurrences(of: $1, with: "[redacted]") }
    }

    func note(_ event: String, _ fields: [String: String] = [:]) {
        let line = fields.merging(["event": event, "at": Date.now.ISO8601Format()]) { $1 }.mapValues(hidden)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(line) { write(String(decoding: data, as: UTF8.self)) }
    }
}
