import Foundation
@testable import MusterCore
import Testing

func eventually(_ what: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @MainActor () async -> Bool) async {
    for _ in 0..<2_000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(what ?? "Still false after waiting", sourceLocation: sourceLocation)
}

func call(_ name: String, _ arguments: String, id: String = "call_1") -> StreamEvent {
    .toolCall(ToolCall(id: id, name: name, arguments: arguments))
}

func command(_ line: String) -> StreamEvent {
    let data = try! JSONEncoder().encode(["command": line, "reason": "because"])
    return call("run_command", String(decoding: data, as: UTF8.self))
}

/// A model that says what the test wrote, a round each time it is asked. It outlives the servers that ask it.
final class Brain: @unchecked Sendable {
    private let lock = NSLock()
    private var rounds: [[StreamEvent]]
    private var asked: [(turns: [ChatTurn], tools: [String])] = []
    var failure: Error?
    /// It is asked and does not answer.
    var isMute = false

    init(_ rounds: [[StreamEvent]]) { self.rounds = rounds }

    var requests: [(turns: [ChatTurn], tools: [String])] { lock.withLock { asked } }
    func add(_ more: [[StreamEvent]]) { lock.withLock { rounds += more } }

    fileprivate func heard(_ turns: [ChatTurn], _ tools: [ToolSpec]) { lock.withLock { asked.append((turns, tools.map(\.name))) } }

    fileprivate func next(_ turns: [ChatTurn], _ tools: [ToolSpec]) -> [StreamEvent] {
        lock.withLock {
            asked.append((turns, tools.map(\.name)))
            return rounds.isEmpty ? [.text("Nothing more.")] : rounds.removeFirst()
        }
    }

    /// One server's way to it. A server that is gone hears nothing more, as a process that was killed.
    final class Link: ChatProvider, @unchecked Sendable {
        let brain: Brain
        private let lock = NSLock()
        private var isCut = false
        init(_ brain: Brain) { self.brain = brain }
        func cut() { lock.withLock { isCut = true } }

        func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
            AsyncThrowingStream { out in
                if self.lock.withLock({ self.isCut }) { return }
                if self.brain.isMute { return self.brain.heard(turns, tools) }
                for event in self.brain.next(turns, tools) { out.yield(event) }
                out.finish(throwing: self.brain.failure)
            }
        }
    }
}

/// A workspace that lives in memory and speaks the protocol of `remote/workspace.py`: it takes a step once,
/// remembers how it went, and forgets when it starts again. It goes on while servers come and go.
final class MemoryWorkspace: @unchecked Sendable {
    let id: UUID
    let root = "/workspace"
    private let lock = NSLock()
    private var boot = UUID().uuidString
    private var files: [String: String] = [:]
    private var book: [String: [String: JSONValue]] = [:]
    private var ran: [String] = []
    private var seen: [String] = []
    private var isHolding = false
    private var isShut = false
    private var losesNext = false
    private var exitCode = 0
    private var prints: String?
    private var refuses: String?
    private var isSilent = false
    private var jobs: [String: (output: String, ended: String?)] = [:]

    init(id: UUID = UUID()) { self.id = id }

    /// Each time a command really ran.
    var commands: [String] { lock.withLock { ran } }
    /// Every request that got here, whole.
    var requests: [String] { lock.withLock { seen } }
    var operations: [String] {
        requests.compactMap { (try? JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8)))?["op"]?.stringValue }
    }
    subscript(path: String) -> String? {
        get { lock.withLock { files[path] } }
        set { lock.withLock { files[path] = newValue } }
    }

    /// How commands end from now on, and what they print.
    func end(with code: Int, printing output: String? = nil, refusing: String? = nil) { lock.withLock { (exitCode, prints, refuses) = (code, output, refusing) } }
    /// While it holds, a command runs and does not end, and a file is written and nobody hears of it.
    func hold() { lock.withLock { isHolding = true } }
    func release() { lock.withLock { isHolding = false } }
    /// It starts again: the files stay, and what it knew of its steps does not.
    func restart() { lock.withLock { (boot, book, jobs) = (UUID().uuidString, [:], [:]) } }
    /// A job writes, and ends when it is told how.
    func write(_ text: String, ending: String? = nil) {
        lock.withLock { for name in jobs.keys where jobs[name]!.ended == nil { jobs[name] = (jobs[name]!.output + text, ending) } }
    }
    /// It took this step and no longer keeps how it went.
    func forget(_ step: UUID) { lock.withLock { book[step.uuidString] = ["state": .string("done")] } }
    /// The answer to the next step is lost on its way back. With `silent`, what became of it cannot be asked either.
    func loseNextAnswer(silent: Bool = false) { lock.withLock { (losesNext, isSilent) = (true, silent) } }
    /// Nobody answers while it is shut.
    func shut(_ value: Bool) { lock.withLock { isShut = value } }

    private static let isolation: JSONValue = .object([
        "uid": .number(10_002), "noNewPrivileges": .bool(true), "capabilities": .number(0), "seccomp": .number(2),
        "rootReadOnly": .bool(true), "memoryMax": .number(536_870_912), "processesMax": .number(128), "cpuMax": .number(1),
        "diskMax": .number(268_435_456), "interfaces": .array([.string("lo")]), "otherWritableMounts": .array([]),
    ])

    fileprivate func answer(_ request: Data) async throws -> Data {
        guard case let .object(fields) = try JSONDecoder().decode(JSONValue.self, from: request) else { throw RemoteError.badAnswer }
        guard !lock.withLock({ isShut }) else { throw RemoteError.unreachable }
        lock.withLock { seen.append(String(decoding: request, as: UTF8.self)) }
        let op = fields["op"]?.stringValue ?? "", step = fields["id"]?.stringValue ?? ""
        var reply: [String: JSONValue] = [
            "v": .number(3), "id": .string(step), "environment": .string(id.uuidString), "root": .string(root),
        ]
        func refuse(_ code: String) -> [String: JSONValue] {
            ["ok": .bool(false), "error": .object(["code": .string(code), "message": .string("It said \(code).")])]
        }
        func give(_ result: [String: JSONValue]) -> [String: JSONValue] { ["ok": .bool(true), "result": .object(result)] }

        let end: [String: JSONValue]
        if op == "hello" {
            end = give(["isolation": Self.isolation, "boot": .string(lock.withLock { boot })])
        } else if fields["boot"]?.stringValue != lock.withLock({ boot }) {
            end = refuse("restarted")
        } else if op == "status" {
            if lock.withLock({ isSilent }) { throw RemoteError.unreachable }
            let name = fields["step"]?.stringValue ?? ""
            end = give(lock.withLock {
                if book[name] == nil { book[name] = ["state": .string("never")] }
                return book[name]!
            })
        } else if ["job", "endjob"].contains(op) {
            let name = fields["step"]?.stringValue ?? ""
            end = lock.withLock {
                guard var job = jobs[name] else { return refuse("missing") }
                if op == "endjob", job.ended == nil {
                    job.ended = "stopped"
                    jobs[name] = job
                }
                let since = fields["since"].flatMap { if case let .number(value) = $0 { min(Int(clamping: Int64(min(value, 1e15))), job.output.utf8.count) } else { nil } } ?? 0
                return give([
                    "state": .string(job.ended == nil ? "running" : "ended"), "ended": job.ended.map(JSONValue.string) ?? .null,
                    "exitCode": job.ended == "exit" ? .number(0) : .null, "output": .string(String(job.output.dropFirst(since))),
                    "cursor": .number(Double(job.output.utf8.count)), "cut": .bool(false),
                ])
            }
        } else if ["write", "remove", "command", "start"].contains(op) {
            let isNew = lock.withLock { () -> Bool in
                guard book[step] == nil else { return false }
                book[step] = ["state": .string("running")]
                return true
            }
            if !isNew {
                end = refuse("repeated")
            } else {
                end = await perform(op, fields, give, refuse)
                lock.withLock { if book[step] != nil { book[step] = ["state": .string("done"), "answer": .object(end)] } }
            }
        } else {
            end = read(op, fields, give, refuse)
        }
        if ["write", "remove", "command", "start"].contains(op), lock.withLock({ defer { losesNext = false }; return losesNext }) { throw RemoteError.dropped }
        reply.merge(end) { $1 }
        return try JSONEncoder().encode(JSONValue.object(reply))
    }

    private func read(
        _ op: String, _ fields: [String: JSONValue], _ give: ([String: JSONValue]) -> [String: JSONValue], _ refuse: (String) -> [String: JSONValue]
    ) -> [String: JSONValue] {
        let path = fields["path"]?.stringValue ?? ""
        switch op {
        case "read":
            guard let text = self[path] else { return refuse("missing") }
            return give(["text": .string(text), "version": .string(RemoteConnection.version(of: text))])
        case "list":
            return give(["cut": .bool(false), "entries": .array(lock.withLock { files }.keys.sorted().map {
                .object(["name": .string($0), "kind": .string("file"), "size": .number(1)])
            })])
        default: return refuse("operation")
        }
    }

    private func perform(
        _ op: String, _ fields: [String: JSONValue], _ give: ([String: JSONValue]) -> [String: JSONValue], _ refuse: (String) -> [String: JSONValue]
    ) async -> [String: JSONValue] {
        let path = fields["path"]?.stringValue ?? ""
        if op == "start" {
            lock.withLock {
                ran.append(fields["command"]?.stringValue ?? "")
                jobs[fields["id"]?.stringValue ?? ""] = ("", nil)
            }
            return give(["started": .bool(true)])
        }
        if op == "command" {
            let line = fields["command"]?.stringValue ?? ""
            lock.withLock { ran.append(line) }
            while lock.withLock({ isHolding }) { try? await Task.sleep(for: .milliseconds(2)) }
            let (code, output, refusing) = lock.withLock { (exitCode, prints, refuses) }
            if let refusing { return refuse(refusing) }
            return give(["output": .string(output ?? "ran \(line)\n"), "cut": .bool(false), "ended": .string("exit"), "exitCode": .number(Double(code))])
        }
        let now = self[path].map(RemoteConnection.version)
        guard now == fields["expect"]?.stringValue else { return refuse("changed") }
        if op == "remove" {
            self[path] = nil
            return give(["removed": .bool(true)])
        }
        let text = fields["content"]?.stringValue ?? ""
        self[path] = text
        while lock.withLock({ isHolding }) { try? await Task.sleep(for: .milliseconds(2)) }
        return give(["bytes": .number(Double(text.utf8.count)), "version": .string(RemoteConnection.version(of: text))])
    }

    /// One server's connection. Once cut, nothing comes back, whatever was done over there.
    final class Line: RemoteTransport, @unchecked Sendable {
        let workspace: MemoryWorkspace
        private let lock = NSLock()
        private var isCut = false
        init(_ workspace: MemoryWorkspace) { self.workspace = workspace }
        func cut() { lock.withLock { isCut = true } }

        func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
            if lock.withLock({ isCut }) { throw RemoteError.unreachable }
            let answer = try await workspace.answer(request)
            if lock.withLock({ isCut }) { throw RemoteError.dropped }
            return answer
        }
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0
    var now: Date { lock.withLock { Date().addingTimeInterval(offset) } }
    func pass(_ seconds: TimeInterval) { lock.withLock { offset += seconds } }
}

/// A server on a folder of its own, with a workspace and a brain that outlive it.
@MainActor
final class ServerScene {
    /// Made up again each time.
    static let key = "made-up-\(UUID().uuidString)"
    let base: URL
    let workspace: MemoryWorkspace
    /// For a second teammate, when the configuration names it.
    let other: MemoryWorkspace
    let brain: Brain
    let clock: TestClock
    var configuration: ServerConfiguration
    private(set) var server: MusterServer
    private let line: MemoryWorkspace.Line
    private let link: Brain.Link
    let lines: Lines

    /// What the server logged.
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        var all: [String] { lock.withLock { kept } }
        func add(_ line: String) { lock.withLock { kept.append(line) } }
    }

    var model: AppModel { server.model }
    var ada: UUID { configuration.teammates[0].id }
    var state: URL { base.appendingPathComponent("data/state.json") }

    init(
        _ rounds: [[StreamEvent]] = [], reads: ServerConfiguration.Teammate.Reads? = nil, starting: Bool = true, withBo: Bool = false,
        change: (inout ServerConfiguration) -> Void = { _ in }
    ) async throws {
        // Short, because a socket's path cannot be long.
        base = URL(fileURLWithPath: "/tmp/mserver-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let key = base.appendingPathComponent("key").path
        #expect(FileManager.default.createFile(atPath: key, contents: Data((Self.key + "\n").utf8), attributes: [.posixPermissions: 0o400]))
        workspace = MemoryWorkspace()
        other = MemoryWorkspace()
        brain = Brain(rounds)
        clock = TestClock()
        lines = Lines()
        configuration = ServerConfiguration(
            owner: "Marta", data: base.appendingPathComponent("data").path, control: base.appendingPathComponent("s").path,
            provider: .init(name: "Test", url: URL(string: "https://model.example.com/v1")!, model: "test-1", keyFile: key),
            workspaces: [.init(id: workspace.id, name: "Box", root: workspace.root, socket: "/nowhere")],
            teammates: [.init(id: UUID(), name: "Ada", workspace: workspace.id, reads: reads)]
        )
        change(&configuration)
        if withBo {
            configuration.workspaces.append(.init(id: other.id, name: "Other", root: other.root, socket: "/nowhere/else"))
            configuration.teammates.append(.init(id: UUID(), name: "Bo", workspace: other.id))
        }
        (line, link) = (.init(workspace), .init(brain))
        server = Self.make(configuration, line, .init(other), link, clock, lines)
        if starting { try await start() }
    }

    /// The same data after the process was killed at this moment: only what was on disk.
    private init(after old: ServerScene, _ change: (inout ServerConfiguration) -> Void) throws {
        (workspace, other, brain, clock, lines) = (old.workspace, old.other, old.brain, old.clock, old.lines)
        base = URL(fileURLWithPath: "/tmp/mserver-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: old.base.appendingPathComponent("data"), to: base.appendingPathComponent("data"))
        try FileManager.default.copyItem(at: old.base.appendingPathComponent("key"), to: base.appendingPathComponent("key"))
        configuration = old.configuration
        configuration.data = base.appendingPathComponent("data").path
        configuration.control = base.appendingPathComponent("s").path
        configuration.provider.keyFile = base.appendingPathComponent("key").path
        change(&configuration)
        (line, link) = (.init(old.workspace), .init(old.brain))
        server = Self.make(configuration, line, .init(old.other), link, old.clock, old.lines)
    }

    private static func make(
        _ configuration: ServerConfiguration, _ line: MemoryWorkspace.Line, _ second: MemoryWorkspace.Line, _ link: Brain.Link, _ clock: TestClock, _ lines: Lines
    ) -> MusterServer {
        MusterServer(configuration, log: ServerLog { lines.add($0) }, outside: .init(
            makeProvider: { _, _ in link }, reach: { $0.id == second.workspace.id ? second : line }, pause: { _ in try await Task.sleep(for: .milliseconds(1)) },
            clock: { clock.now }, tick: .milliseconds(10)
        ))
    }

    func start() async throws {
        try await server.start()
        await eventually("It did not connect") { self.workspace.isAnswering ? self.model.remoteStatus(of: self.workspace.id) == .connected : true }
    }

    /// Kills it now and starts another on what was on disk. The old one hears nothing more.
    func killed(starting: Bool = true, change: (inout ServerConfiguration) -> Void = { _ in }) async throws -> ServerScene {
        line.cut()
        link.cut()
        let next = try ServerScene(after: self, change)
        end()
        if starting { try await next.start() }
        return next
    }

    func end() {
        line.cut()
        link.cut()
        server.stop()
        try? FileManager.default.removeItem(at: base)
    }

    /// Nothing can be written while it is broken, and nothing that was there is lost.
    func breakStorage() throws {
        try model.saveNow()
        try FileManager.default.moveItem(at: state, to: base.appendingPathComponent("aside.json"))
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false)
    }

    func mendStorage() throws {
        try FileManager.default.removeItem(at: state)
        try FileManager.default.moveItem(at: base.appendingPathComponent("aside.json"), to: state)
    }

    /// What a server started now would find.
    func onDisk() throws -> AppState { try #require(try ServerFile(folder: configuration.data).open()) }

    func ask(_ op: String, _ change: (inout ControlRequest) -> Void = { _ in }) async -> ControlAnswer {
        var request = ControlRequest(op)
        change(&request)
        return await server.answer(request)
    }

    @discardableResult
    func send(_ text: String, id: UUID = UUID()) async -> ControlAnswer {
        await ask("send") { ($0.teammate, $0.text, $0.id) = ("Ada", text, id.uuidString) }
    }

    /// The card that waits.
    func waiting(sourceLocation: SourceLocation = #_sourceLocation) async throws -> UUID {
        await eventually("No card came", sourceLocation: sourceLocation) { self.model.pendingApproval(of: self.ada) != nil }
        return try #require(model.pendingApproval(of: ada)?.id, sourceLocation: sourceLocation)
    }

    func answer(_ card: UUID, _ approve: Bool) async -> ControlAnswer { await ask("answer") { ($0.card, $0.approve) = (card.uuidString, approve) } }

    var run: RunRecord? { model.rest.server?.runs.last }
    func ended(sourceLocation: SourceLocation = #_sourceLocation) async -> RunRecord.Status? {
        await eventually("The work did not end", sourceLocation: sourceLocation) { self.run?.status != .open && !self.model.isStreaming(self.ada) }
        return run?.status
    }
    var said: [String] { model.messages(for: ada).filter { $0.role == .assistant && $0.activity == nil }.map(\.content) }
    func card(_ id: UUID) -> Activity? { model.message(id, in: ada)?.activity }
}

extension MemoryWorkspace {
    var isAnswering: Bool { lock.withLock { !isShut } }
}

let taken = ControlAnswer.success(.object(["taken": .bool(true)]))
func already(_ status: String) -> ControlAnswer { .success(.object(["taken": .bool(false), "status": .string(status)])) }

/// As `muster-server` does from another process. On a thread of its own: it blocks until there is an answer.
func overTheSocket(_ request: ControlRequest, _ path: String) async -> ControlAnswer? {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: try? MusterServer.ask(request, at: path)) }
    }
}
