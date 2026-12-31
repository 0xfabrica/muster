import Foundation
#if os(macOS)
import CryptoKit
#endif

/// What can go wrong between here and a remote workspace. Muster's own words: nothing the server
/// said, and no key, goes in them except `remote`, whose text is cut and cleaned.
public enum RemoteError: Error, Equatable, LocalizedError {
    case badEndpoint(String)
    case notSetUp
    case hostKeyNotTrusted
    case hostKeyChanged
    case noKey
    case refused
    case unreachable
    case timedOut
    case dropped
    case badAnswer
    case wrongWorkspace
    case notIsolated([String])
    case badLimit
    case alreadyConnecting
    case keyNotForgotten
    case remote(code: String, message: String)

    public var errorDescription: String? {
        switch self {
        case let .badEndpoint(why): why
        case .notSetUp: "This remote workspace has no server yet."
        case .hostKeyNotTrusted: "Compare the server's fingerprint and trust it before connecting."
        case .hostKeyChanged: "The server's key is not the one you trusted, so Muster did not sign in. If you replaced the server, compare its new fingerprint and trust it again."
        case .noKey: "This remote workspace has no key on this Mac. Make a new one and add it to the server."
        case .refused: "The server did not accept this workspace's key. It may have been revoked."
        case .unreachable: "The server cannot be reached."
        case .timedOut: "The server took too long to answer. What was asked may have run."
        case .dropped: "The connection dropped. What was asked may have run."
        case .badAnswer: "The server answered something Muster does not understand."
        case .wrongWorkspace: "The server answered for another workspace."
        case let .notIsolated(problems): "This workspace is not isolated, so nothing runs in it: \(problems.joined(separator: "; "))."
        case .badLimit: "A command there can run for up to 10 minutes, and nothing was sent."
        case .alreadyConnecting: "Muster is already connecting to it."
        case .keyNotForgotten: "The Keychain did not let go of this workspace's key. Muster no longer uses it. Try again to delete it."
        case let .remote(_, message): "The remote workspace said: \(message)"
        }
    }
}

extension RemoteError {
    /// Whether what was asked may have been done. The rest happen before it gets there, or are the
    /// workspace saying that it did not do it.
    var leavesDoubt: Bool {
        switch self {
        case .timedOut, .dropped, .badAnswer, .wrongWorkspace: true
        case .remote(let code, _): code == "internal"
        case .badEndpoint, .notSetUp, .hostKeyNotTrusted, .hostKeyChanged, .noKey, .refused, .unreachable, .notIsolated,
             .badLimit, .alreadyConnecting, .keyNotForgotten: false
        }
    }

    /// Whether it says the way in is not open any more, so the person has to look at it.
    var closesTheWay: Bool {
        switch self {
        case .hostKeyChanged, .noKey, .refused, .unreachable, .timedOut, .dropped, .wrongWorkspace, .badAnswer: true
        case .remote(let code, _): code == "restarted"
        default: false
        }
    }
}

/// Carries one request to a remote workspace and brings back its answer, as bytes. It knows where
/// to go from the start; a request cannot choose.
protocol RemoteTransport: Sendable {
    /// Throws when no whole answer came, and stops what was asked when the task is cancelled.
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data
}

/// What the workspace says holds it in, as its own kernel tells it. It is there to catch a workspace set
/// up wrong, not a server that lies: that server is the person's own.
struct RemoteIsolation: Decodable, Equatable, Sendable {
    var uid: Int?
    var noNewPrivileges: Bool?
    var capabilities: UInt64?
    var seccomp: Int?
    var rootReadOnly: Bool?
    var memoryMax: Int64?
    var processesMax: Int?
    var cpuMax: Double?
    var diskMax: Int64?
    var interfaces: [String]?
    var otherWritableMounts: [String]?

    /// What is missing. Something not said counts as missing.
    var problems: [String] {
        [
            (uid ?? 0) > 0 ? nil : "it runs as root",
            noNewPrivileges == true ? nil : "it can gain privileges",
            capabilities == 0 ? nil : "it has kernel capabilities",
            seccomp == 2 ? nil : "its system calls are not filtered",
            rootReadOnly == true ? nil : "its system can be changed",
            memoryMax != nil ? nil : "memory has no limit",
            processesMax != nil ? nil : "processes have no limit",
            cpuMax != nil ? nil : "the processor has no limit",
            diskMax != nil ? nil : "the disk has no limit",
            interfaces == ["lo"] ? nil : "it can reach a network",
            otherWritableMounts == [] ? nil : "it can write outside its folder",
        ].compactMap { $0 }
    }
}

/// What an answer to a step has to say for the step to count as done. It is kept with the card, so an
/// answer found out about later, or after a relaunch, is held to the same as one that came at once.
struct RemoteExpectation: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case command, write, remove, start }
    let kind: Kind
    var bytes: Int?
    var version: String?

    /// Nil for what changes nothing, which is not a step.
    init?(_ operation: RemoteConnection.Operation) {
        switch operation {
        case .command: kind = .command
        case .remove: kind = .remove
        case .start: kind = .start
        case let .write(_, content, _):
            kind = .write
            bytes = content.utf8.count
            version = RemoteConnection.version(of: content)
        case .list, .find, .search, .read, .git: return nil
        }
    }

    func isMet(by result: RemoteConnection.Result) -> Bool {
        switch kind {
        case .command:
            result.output != nil && result.cut != nil && (result.ended == "exit" ? result.exitCode != nil
                : ["timeout", "stopped"].contains(result.ended) && result.exitCode == nil)
        case .write: bytes != nil && version != nil && result.bytes == bytes && result.version == version
        case .remove: result.removed == true
        case .start: result.started == true
        }
    }
}

/// One remote workspace, spoken to in a small protocol instead of a shell: a request says which of a
/// few things to do, and `remote/workspace.py` on the other side does only those (ADR 0076). Every
/// request says which workspace and root the person set up, and the other side refuses it before doing
/// anything if it is not that one. Every answer has to be for this request, from there, and whole.
///
/// It knows nothing of teammates or approvals. `RemoteSession` is what they work through.
struct RemoteConnection: Sendable {
    /// Raised when a side has to know that the other checks something. 2: the root goes in the request.
    /// 3: the boot too, and steps are kept and can be asked about.
    static let version = 3
    /// The longest a command may run, as `MAX_SECONDS` there.
    static let maxSeconds: TimeInterval = 600
    static let maxFrame = 8 * 1024 * 1024

    let workspace: RemoteWorkspace
    let transport: any RemoteTransport

    enum Operation: Codable, Equatable, Sendable {
        case list(path: String)
        case find(pattern: String, path: String, limit: Int)
        case search(pattern: String, path: String, glob: String?, filesOnly: Bool, context: Int, limit: Int)
        case read(path: String)
        case git(Git.View, path: String?, ref: String?, limit: Int)
        /// `expect` is the version it replaces, or nil for a file that must not be there.
        case write(path: String, content: String, expect: String? = nil)
        case remove(path: String, expect: String)
        case command(String, timeout: TimeInterval)
        /// A command that goes on by itself. Its id is the step's.
        case start(String)

        /// These are steps: taken once, and asked about when their answer is lost.
        var changesSomething: Bool {
            switch self {
            case .write, .remove, .command, .start: true
            case .list, .find, .search, .read, .git: false
            }
        }
    }

    struct Entry: Decodable, Equatable, Sendable {
        let name: String
        /// `file`, `folder` or `link`.
        let kind: String
        let size: Int64

        fileprivate var isWhole: Bool {
            !["", ".", ".."].contains(name) && !name.contains("/") && ["file", "folder", "link"].contains(kind) && size >= 0
        }
    }

    struct Result: Decodable, Equatable, Sendable {
        var entries: [Entry]?
        var text: String?
        var version: String?
        var bytes: Int?
        var output: String?
        var cut: Bool?
        var exitCode: Int?
        /// `exit`, `timeout` or `stopped`.
        var ended: String?
        var lines: [String]?
        var removed: Bool?
        var started: Bool?
        fileprivate var isolation: RemoteIsolation?
        fileprivate var boot: String?

        /// Whether it says everything an answer to `operation` has to, and it adds up. One that does
        /// not is no success: something may have run, and it is not known what.
        func isWhole(for operation: Operation) -> Bool {
            switch operation {
            case .find, .search:
                cut != nil && lines != nil
            case .git:
                text != nil
            case .list:
                cut != nil && entries?.allSatisfy(\.isWhole) == true
            case .read:
                text.map { version == RemoteConnection.version(of: $0) } == true
            case .write, .remove, .command, .start:
                RemoteExpectation(operation)?.isMet(by: self) == true
            }
        }
    }

    /// How the other side names a file's content.
    static func version(of text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private struct Request: Encodable {
        let v = RemoteConnection.version
        let id: String
        let environment: String
        /// The root the person set up, for the other side to compare with its own. It chooses nothing.
        let root: String
        let op: String
        let boot: String?
        var path: String?
        var content: String?
        var command: String?
        var timeout: Double?
        var pattern: String?
        var glob: String?
        var filesOnly: Bool?
        var context: Int?
        var limit: Int?
        var show: String?
        var ref: String?
        var step: String?
        var since: Int?
        /// Which version a change is for. Left out of what is not a change, and written as null for a
        /// file that must not be there: saying nothing is not the same as saying there is none.
        var expect: String??

        private enum CodingKeys: String, CodingKey {
            case v, id, environment, root, op, boot, path, content, command, timeout, pattern, glob, filesOnly, context, limit, show, ref, step, since, expect
        }

        func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(v, forKey: .v)
            try box.encode(id, forKey: .id)
            try box.encode(environment, forKey: .environment)
            try box.encode(root, forKey: .root)
            try box.encode(op, forKey: .op)
            try box.encodeIfPresent(boot, forKey: .boot)
            try box.encodeIfPresent(path, forKey: .path)
            try box.encodeIfPresent(content, forKey: .content)
            try box.encodeIfPresent(command, forKey: .command)
            try box.encodeIfPresent(timeout, forKey: .timeout)
            try box.encodeIfPresent(pattern, forKey: .pattern)
            try box.encodeIfPresent(glob, forKey: .glob)
            try box.encodeIfPresent(filesOnly, forKey: .filesOnly)
            try box.encodeIfPresent(context, forKey: .context)
            try box.encodeIfPresent(limit, forKey: .limit)
            try box.encodeIfPresent(show, forKey: .show)
            try box.encodeIfPresent(ref, forKey: .ref)
            try box.encodeIfPresent(step, forKey: .step)
            try box.encodeIfPresent(since, forKey: .since)
            if let expect { try box.encode(expect, forKey: .expect) }
        }
    }

    private struct Problem: Decodable { let code: String; let message: String }

    /// What the workspace remembers of a step.
    private struct Memory: Decodable {
        struct Answer: Decodable { let ok: Bool; let result: Result?; let error: Problem? }
        let state: String
        let answer: Answer?
    }

    enum StepState: Equatable, Sendable {
        case running
        case never
        /// It was taken, and its answer is no longer kept.
        case forgotten
        case refused(RemoteError)
        case done(Result)
    }

    private struct Reply<Body: Decodable>: Decodable {
        let v: Int
        let id: String?
        let environment: String
        let root: String
        let ok: Bool
        let result: Body?
        let error: Problem?
    }

    /// Asks the workspace who it is and what holds it in, and returns which run of it answered. Throws
    /// unless all of it is right.
    @discardableResult
    func verify() async throws -> String {
        let (boot, problems) = try await hello()
        guard problems.isEmpty else { throw RemoteError.notIsolated(problems) }
        return boot
    }

    func hello() async throws -> (boot: String, problems: [String]) {
        let result: Result = try await send(request("hello", boot: nil), timeout: 20)
        guard let boot = result.boot, UUID(uuidString: boot) != nil else { throw RemoteError.badAnswer }
        return (boot, result.isolation?.problems ?? ["it did not say how it is held in"])
    }

    /// How a job is, and what it wrote after `since`.
    struct Job: Decodable, Equatable, Sendable {
        let state: String
        let ended: String?
        let exitCode: Int?
        let output: String
        let cursor: Int
        let cut: Bool

        var isOver: Bool { state == "ended" }
        fileprivate var isWhole: Bool {
            state == "running" ? ended == nil && exitCode == nil
                : state == "ended" && (ended == "exit" ? exitCode != nil : ["timeout", "stopped"].contains(ended) && exitCode == nil)
        }
    }

    func job(_ id: UUID, boot: String, since: Int) async throws -> Job { try await askJob("job", id, boot, since) }
    /// Ends a job. It is not a step: ending one that ended changes nothing.
    func endJob(_ id: UUID, boot: String) async throws -> Job { try await askJob("endjob", id, boot, nil) }

    private func askJob(_ op: String, _ id: UUID, _ boot: String, _ since: Int?) async throws -> Job {
        var request = self.request(op, boot: boot)
        (request.step, request.since) = (id.uuidString, since)
        let job: Job = try await send(request, timeout: 20)
        guard job.isWhole, job.cursor >= 0 else { throw RemoteError.badAnswer }
        return job
    }

    /// How step `id` went. If it never came, this calls it off.
    func status(of id: UUID, boot: String) async throws -> StepState {
        var request = self.request("status", boot: boot)
        request.step = id.uuidString
        let memory: Memory = try await send(request, timeout: 15)
        switch (memory.state, memory.answer) {
        case ("running", nil): return .running
        case ("never", nil): return .never
        case ("done", nil): return .forgotten
        case let ("done", answer?):
            if answer.ok, answer.error == nil, let result = answer.result { return .done(result) }
            guard !answer.ok, let problem = answer.error else { throw RemoteError.badAnswer }
            return .refused(Self.told(problem))
        default: throw RemoteError.badAnswer
        }
    }

    /// `boot` is what `verify` returned. Without it the workspace does nothing. `id` names a step for
    /// good: the workspace takes it once.
    func perform(_ operation: Operation, boot: String = "", id: UUID = UUID()) async throws -> Result {
        var request: Request
        var timeout: TimeInterval = 60
        func ask(_ op: String) -> Request { self.request(op, boot: boot, id: id) }
        switch operation {
        case let .list(path):
            request = ask("list")
            request.path = path
        case let .find(pattern, path, limit):
            request = ask("find")
            (request.pattern, request.path, request.limit) = (pattern, path, limit)
        case let .search(pattern, path, glob, filesOnly, context, limit):
            request = ask("search")
            (request.pattern, request.path, request.glob) = (pattern, path, glob)
            (request.filesOnly, request.context, request.limit) = (filesOnly, context, limit)
        case let .read(path):
            request = ask("read")
            request.path = path
        case let .git(view, path, ref, limit):
            request = ask("git")
            (request.show, request.path, request.ref, request.limit) = (view.rawValue, path, ref, limit)
        case let .write(path, content, expect):
            request = ask("write")
            (request.path, request.content, request.expect) = (path, content, .some(expect))
        case let .remove(path, expect):
            request = ask("remove")
            (request.path, request.expect) = (path, .some(expect))
        case let .start(line):
            request = ask("start")
            request.command = line
        case let .command(line, limit):
            guard limit.isFinite, limit > 0, limit <= Self.maxSeconds else { throw RemoteError.badLimit }
            request = ask("command")
            (request.command, request.timeout) = (line, limit)
            // The far side ends it at its limit and says so; this is for when no word comes.
            timeout = limit + 20
        }
        let result: Result = try await send(request, timeout: timeout)
        guard result.isWhole(for: operation) else { throw RemoteError.badAnswer }
        return result
    }

    private func request(_ op: String, boot: String?, id: UUID = UUID()) -> Request {
        Request(id: id.uuidString, environment: workspace.id.uuidString, root: workspace.root, op: op, boot: boot)
    }

    private static func told(_ problem: Problem) -> RemoteError {
        .remote(code: clean(problem.code, 40), message: clean(problem.message, 300))
    }

    private func send<Body: Decodable>(_ request: Request, timeout: TimeInterval) async throws -> Body {
        let data = try JSONEncoder().encode(request)
        guard data.count <= Self.maxFrame else { throw RemoteError.remote(code: "large", message: "That is too much to send at once.") }
        let answer = try await transport.exchange(data, timeout: timeout)
        guard let reply = try? JSONDecoder().decode(Reply<Body>.self, from: answer), reply.v == Self.version else {
            throw RemoteError.badAnswer
        }
        guard reply.environment == workspace.id.uuidString, reply.root == workspace.root else { throw RemoteError.wrongWorkspace }
        guard reply.id == request.id else { throw RemoteError.badAnswer }
        if let problem = reply.error, !reply.ok { throw Self.told(problem) }
        guard reply.ok, reply.error == nil, let result = reply.result else { throw RemoteError.badAnswer }
        return result
    }

    /// Text from the other machine, fit for one line of a message.
    private static func clean(_ text: String, _ limit: Int) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
        }).prefix(limit))
    }
}
