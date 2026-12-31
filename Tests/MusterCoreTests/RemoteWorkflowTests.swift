import Foundation
@testable import MusterCore
import Testing

/// The real `remote/workspace.py`, run here over a folder of its own, that says it is held in. What it
/// changes and runs is real; only the containers and SSH are missing, and those are the lab's.
final class LocalWorker: @unchecked Sendable {
    let folder: String
    let root: String
    let id: UUID
    private var process: Process?
    private var socket: String { folder + "/s" }

    init(id: UUID) throws {
        self.id = id
        folder = "/tmp/mwork-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder + "/w", withIntermediateDirectories: true)
        root = try #require(realpath(folder + "/w", nil).map { path in defer { free(path) }; return String(cString: path) })
        let remote = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("remote").path
        try """
        import sys
        sys.path.insert(0, '\(remote)')
        import workspace as W
        facts = {"uid": 10002, "noNewPrivileges": True, "capabilities": 0, "seccomp": 2, "rootReadOnly": True, "memoryMax": 1,
                 "processesMax": 1, "cpuMax": 1.0, "diskMax": 1, "interfaces": ["lo"], "otherWritableMounts": []}
        space = W.Workspace('\(root)', '\(id.uuidString)', facts, True)
        class Handler(W.socketserver.BaseRequestHandler):
            def handle(self): W.handle(space, self.request)
        W.Server('\(socket)', Handler).serve_forever()
        """.write(toFile: folder + "/serve.py", atomically: true, encoding: .utf8)
        try start()
    }

    func start() throws {
        try? FileManager.default.removeItem(atPath: socket)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-B", folder + "/serve.py"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        self.process = process
        for _ in 0..<2_000 where !FileManager.default.fileExists(atPath: socket) { usleep(5_000) }
    }

    func stop() {
        guard let process, process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
        while process.isRunning { usleep(1_000) }
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(atPath: folder)
    }

    func text(_ path: String) -> String? { try? String(contentsOfFile: root + "/" + path, encoding: .utf8) }
    func write(_ path: String, _ text: String) throws {
        let file = URL(fileURLWithPath: root + "/" + path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: false, encoding: .utf8)
    }

    /// One request over its socket, as the gateway's relay would pass it.
    func exchange(_ request: Data, hangingUp: @escaping @Sendable () -> Bool = { false }) async throws -> Data {
        let path = socket
        return try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(with: Swift.Result {
                    let line = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
                    defer { close(line) }
                    var on: Int32 = 1
                    setsockopt(line, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                    var address = sockaddr_un()
                    address.sun_family = sa_family_t(AF_UNIX)
                    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix(103)) }
                    let joined = withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(line, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
                    }
                    guard joined == 0 else { throw RemoteError.unreachable }
                    var size = UInt32(request.count).bigEndian
                    let all = Data(bytes: &size, count: 4) + request
                    var sent = 0
                    while sent < all.count {
                        let count = all.withUnsafeBytes { Darwin.write(line, $0.baseAddress! + sent, all.count - sent) }
                        guard count > 0 else { throw RemoteError.dropped }
                        sent += count
                    }
                    func exactly(_ count: Int) throws -> Data {
                        var data = Data()
                        while data.count < count {
                            var poll = pollfd(fd: line, events: Int16(POLLIN), revents: 0)
                            if Darwin.poll(&poll, 1, 10) == 0 {
                                if hangingUp() { throw CancellationError() }
                                continue
                            }
                            var piece = [UInt8](repeating: 0, count: min(65_536, count - data.count))
                            let got = Darwin.read(line, &piece, piece.count)
                            guard got > 0 else { throw RemoteError.dropped }
                            data += piece.prefix(got)
                        }
                        return data
                    }
                    let length = try exactly(4).reduce(0) { $0 << 8 | Int($1) }
                    return try exactly(length)
                })
            }
        }
    }
}

/// A line to the worker that fails when the test says, before or after a step gets through.
final class FaultyLine: RemoteTransport, @unchecked Sendable {
    enum Fault { case beforeSending, afterSending, unreachable }

    let worker: LocalWorker
    private let lock = NSLock()
    private var faults: [Fault] = []
    private var down = false
    private var seen: [String] = []

    init(_ worker: LocalWorker) { self.worker = worker }

    /// What happens to the next steps, one each. Questions about steps are not steps.
    func fail(_ faults: Fault...) { lock.withLock { self.faults = faults } }
    /// From now on nothing gets through, questions included, once the next step has.
    var isDown: Bool {
        get { lock.withLock { down } }
        set { lock.withLock { down = newValue } }
    }
    /// The operations that reached the line, in order.
    var operations: [String] { lock.withLock { seen } }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
        let fields = try JSONSerialization.jsonObject(with: request) as? [String: Any]
        let operation = fields?["op"] as? String ?? ""
        let isStep = ["write", "remove", "command"].contains(operation)
        let fault: Fault? = lock.withLock {
            seen.append(operation)
            return isStep && !faults.isEmpty ? faults.removeFirst() : nil
        }
        if isDown, fault == nil { throw RemoteError.unreachable }
        switch fault {
        case .beforeSending: throw RemoteError.dropped
        case .unreachable: throw RemoteError.unreachable
        case .afterSending:
            _ = try await worker.exchange(request)
            throw RemoteError.dropped
        case nil:
            let stop = StopFlag()
            return try await withTaskCancellationHandler {
                try await worker.exchange(request) { stop.isSet }
            } onCancel: { stop.set() }
        }
    }

    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}

/// `worker` works in a connected remote workspace; everything on this Mac is counted.
@MainActor
struct WorkflowScene {
    let scene: RemoteScene
    let worker: LocalWorker
    let line: FaultyLine
    let clock = TestClock()
    let model: AppModel
    var id: UUID { scene.worker }
    var place: UUID { scene.place.id }

    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var offset: TimeInterval = 0
        var now: Date { lock.withLock { Date().addingTimeInterval(offset) } }
        func pass(_ seconds: TimeInterval) { lock.withLock { offset += seconds } }
    }

    init(_ brain: any ChatProvider) async throws {
        let id = UUID()
        let worker = try LocalWorker(id: id)
        let place = try RemoteWorkspace(id: id, name: "Box", root: worker.root)
        scene = try RemoteScene(brain, isRemote: false) { $0.remoteWorkspaces = [place] }
        self.worker = worker
        line = FaultyLine(worker)
        model = Self.model(on: scene, brain, line, clock)
        let endpoint = try RemoteEndpoint(host: "box.example.com", port: 2222, user: "muster")
        try model.setRemoteEndpoint(endpoint, for: id)
        try model.trustRemoteHostKey(try #require(RemoteHostKey(line: RemoteKeyPair(comment: "h").publicLine)), at: endpoint, for: id)
        try model.setDestination(id, for: scene.worker)
        try await model.connectRemoteWorkspace(id)
    }

    private static func model(on scene: RemoteScene, _ brain: any ChatProvider, _ line: FaultyLine, _ clock: TestClock) -> AppModel {
        let (connector, local) = (scene.connector, scene.local)
        let model = AppModel.offline(
            store: scene.store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in brain }, clock: { clock.now },
            makeConnectorClient: { _, _ in connector }, pause: { _ in }, macApps: scene.macApps
        ).offeringEveryTool()
        model.makeLocalExecutor = { _, _ in local }
        model.makeRemoteTransport = { _ in line }
        return model
    }

    func relaunch(_ brain: any ChatProvider) -> AppModel {
        model.flushSave()
        return Self.model(on: scene, brain, line, clock)
    }

    func cards(_ model: AppModel? = nil) -> [Activity] { (model ?? self.model).messages(for: id).compactMap(\.activity) }

    /// The card that waits, and its yes or no.
    @discardableResult
    func answer(_ approve: Bool = true, _ model: AppModel? = nil) async throws -> Activity {
        let model = model ?? self.model
        await eventually { model.pendingApproval(of: id) != nil }
        let pending = try #require(model.pendingApproval(of: id))
        model.resolveApproval(pending.id, approve: approve)
        return pending.activity
    }

    /// Nothing ran here, nothing was asked of this Mac, and its witness file is as it was.
    func expectMacUntouched(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(scene.local.operations.isEmpty, sourceLocation: sourceLocation)
        #expect(scene.connector.connects == 0, sourceLocation: sourceLocation)
        #expect(model.jobs.all.isEmpty, sourceLocation: sourceLocation)
        #expect(!FileManager.default.fileExists(atPath: scene.directory.appendingPathComponent("Workspaces").path), sourceLocation: sourceLocation)
    }

    func cleanUp() {
        model.stop(id)
        worker.stop()
        scene.cleanUp()
    }
}

private func command(_ line: String, id: String = "c") -> StreamEvent {
    let data = try! JSONEncoder().encode(["command": line, "reason": "because"])
    return call("run_command", String(decoding: data, as: UTF8.self), id: id)
}

/// Leaves one line for each time it runs.
private let counted = "echo x >> count; echo ran"

@MainActor
@Suite("Working in a remote workspace", .serialized)
struct RemoteWorkflowTests {
    /// The issue's demonstration, whole: read, change it once approved, run the tests, look at the
    /// diff, put it back. A copy of the project on this Mac stays as it was.
    @Test func readEditTestDiffRestore() async throws {
        let brain = ScriptedProvider([
            [call("read_file", #"{"path":"mi código/suma ñ.py"}"#)],
            [call("edit_file", #"{"path":"mi código/suma ñ.py","old_text":"a - b","new_text":"a + b"}"#)],
            [command("python3 -c \"import runpy; assert runpy.run_path('mi código/suma ñ.py')['suma'](2, 3) == 5; print('1 passed')\"")],
            [call("read_git", #"{"show":"diff"}"#)],
            [.text("Fixed and tested.")],
        ])
        let work = try await WorkflowScene(brain)
        defer { work.cleanUp() }
        let source = "def suma(a, b):\n    return a - b\n"
        try work.worker.write("mi código/suma ñ.py", source)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/bin/sh")
        git.arguments = ["-c", "cd '\(work.worker.root)' && git init -q -b main . && git add . && git -c user.name=n -c user.email=e@e commit -qm first"]
        try git.run()
        git.waitUntilExit()
        let witness = work.scene.directory.appendingPathComponent("witness.py")
        try source.write(to: witness, atomically: true, encoding: .utf8)

        work.model.send("fix the sum", to: work.id)
        #expect(try await work.answer().kind == .read)
        let edit = try await work.answer()
        #expect(edit.remote?.preview == "@@ -1,2 +1,2 @@\n def suma(a, b):\n-    return a - b\n+    return a + b")
        #expect(edit.remote?.name == "Box")
        #expect(edit.remote?.destination.root == work.worker.root)
        #expect(edit.remote?.server == "box.example.com:2222")
        #expect(edit.remote?.fingerprint?.hasPrefix("SHA256:") == true)
        #expect(work.worker.text("mi código/suma ñ.py") == source)
        #expect(try await work.answer().kind == .command)
        #expect(try await work.answer().kind == .git)
        await work.model.waitForReply(work.id)

        #expect(work.worker.text("mi código/suma ñ.py") == "def suma(a, b):\n    return a + b\n")
        #expect(work.cards().map(\.status) == [.done, .done, .done, .done])
        #expect(work.cards().allSatisfy { $0.remote?.fate == .known })
        #expect(work.cards()[2].output == "1 passed\n")
        #expect(brain.received.last?.turns.last?.content?.contains("+    return a + b") == true)

        // Back as it was, once more approved and in the same place.
        let card = try #require(work.model.messages(for: work.id).first { $0.activity?.kind == .edit }?.id)
        #expect(work.model.restorable[work.id]?.contains(card) == true)
        work.model.restore(card, of: work.id)
        let restore = try await work.answer()
        #expect(restore.remote?.preview?.contains("+    return a - b") == true)
        await eventually { work.worker.text("mi código/suma ñ.py") == source }
        await eventually { work.cards().last?.status == .done }
        #expect(try String(contentsOf: witness, encoding: .utf8) == source)
        work.expectMacUntouched()
    }

    @Test func aNoRunsNothing() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("OK.")]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        try await work.answer(false)
        await work.model.waitForReply(work.id)
        #expect(work.worker.text("count") == nil)
        #expect(!work.line.operations.contains("command"))
        #expect(work.cards().map(\.status) == [.denied])
        work.expectMacUntouched()
    }

    @Test func twoYesesAreOneRun() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("Done.")]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        await eventually { work.model.pendingApproval(of: work.id) != nil }
        let card = try #require(work.model.pendingApproval(of: work.id)?.id)
        for _ in 0..<3 { work.model.resolveApproval(card, approve: true) }
        await work.model.waitForReply(work.id)
        work.model.resolveApproval(card, approve: true)
        #expect(work.worker.text("count") == "x\n")
        #expect(work.line.operations.filter { $0 == "command" }.count == 1)
        work.expectMacUntouched()
    }

    enum Change: CaseIterable { case server, hostKey, rotated, revoked, moved, disconnected, reconnectedToAnother }

    @Test(arguments: Change.allCases)
    func aYesAfterAChangeRunsNothing(_ change: Change) async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("OK.")]]))
        defer { work.cleanUp() }
        let model = work.model
        model.send("go", to: work.id)
        await eventually { model.pendingApproval(of: work.id) != nil }
        let card = try #require(model.pendingApproval(of: work.id)?.id)
        let endpoint = try #require(model.remoteWorkspaces[0].endpoint)
        switch change {
        case .server: try model.setRemoteEndpoint(RemoteEndpoint(host: "other.example.com", port: 22, user: "muster"), for: work.place)
        case .hostKey: try model.trustRemoteHostKey(#require(RemoteHostKey(line: RemoteKeyPair(comment: "h").publicLine)), at: endpoint, for: work.place)
        case .rotated: try model.rotateRemoteKey(for: work.place)
        case .revoked: try model.revokeRemoteKey(for: work.place)
        case .moved: try model.moveRemoteWorkspace(work.place, to: "/srv/other")
        case .disconnected: model.disconnectRemoteWorkspace(work.place)
        case .reconnectedToAnother:
            // The same settings, and another run of the workspace behind them.
            work.worker.stop()
            try work.worker.start()
            try await model.connectRemoteWorkspace(work.place)
        }
        model.resolveApproval(card, approve: true)
        await eventually { !model.isStreaming(work.id) }
        #expect(work.worker.text("count") == nil)
        #expect(!work.line.operations.contains("command"))
        #expect([.denied, .failed].contains(work.cards()[0].status))
        work.expectMacUntouched()
    }

    // MARK: The connection lost

    @Test func lostBeforeItWasSentItDidNotRunAndNeverWill() async throws {
        let brain = ScriptedProvider([[command(counted)], [.text("It did not run.")]])
        let work = try await WorkflowScene(brain)
        defer { work.cleanUp() }
        work.line.fail(.beforeSending)
        work.model.send("go", to: work.id)
        let step = try #require(try await work.answer().remote)
        await work.model.waitForReply(work.id)
        #expect(work.worker.text("count") == nil)
        #expect(work.line.operations == ["hello", "command", "status"])
        #expect(work.cards()[0].status == .failed)
        #expect(work.cards()[0].remote?.fate == .known)
        #expect(brain.received.last?.turns.last?.content == "Error: \(RemoteStepError.neverRan.localizedDescription)")

        // The request was only slow, and gets there now.
        let session = try #require(work.model.remoteSessions[work.place])
        await #expect(throws: RemoteError.remote(code: "repeated", message: "It was called off before it came.")) {
            try await session.connection.perform(.command(counted, timeout: 5), boot: session.boot, id: step.id)
        }
        #expect(work.worker.text("count") == nil)
        work.expectMacUntouched()
    }

    @Test func lostAfterItWasSentItsAnswerIsAskedForAndItRanOnce() async throws {
        let brain = ScriptedProvider([[command(counted)], [.text("It ran.")]])
        let work = try await WorkflowScene(brain)
        defer { work.cleanUp() }
        work.line.fail(.afterSending)
        work.model.send("go", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)
        #expect(work.worker.text("count") == "x\n")
        #expect(work.line.operations == ["hello", "command", "status"])
        #expect(work.cards()[0].status == .done)
        #expect(work.cards()[0].output == "ran\n")
        #expect(brain.received.last?.turns.last?.content == "ran\n\n[exit code: 0]")
        work.expectMacUntouched()
    }

    /// Nobody can be asked. It is said, not repeated, and the first thing after connecting is to ask.
    @Test func lostWithNobodyToAskItIsLeftInDoubtUntilThereIs() async throws {
        let brain = ScriptedProvider([[command(counted)], [.text("I do not know.")], [command("echo next")], [.text("Went on.")]])
        let work = try await WorkflowScene(brain)
        defer { work.cleanUp() }
        work.line.fail(.afterSending)
        work.line.isDown = true
        work.model.send("go", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)
        #expect(work.worker.text("count") == "x\n")
        #expect(work.cards()[0].status == .failed)
        #expect(work.cards()[0].remote?.canBeAsked == true)
        #expect(brain.received.last?.turns.last?.content?.contains("Do not ask for the same step again") == true)
        guard case .lost = work.model.remoteStatus(of: work.place) else { Issue.record("Still connected"); return }
        #expect(work.line.operations.filter { $0 == "command" }.count == 1)

        work.line.isDown = false
        try await work.model.connectRemoteWorkspace(work.place)
        #expect(work.cards()[0].status == .done)
        #expect(work.cards()[0].remote?.fate == .known)
        #expect(work.cards()[0].output == "ran\n")
        work.model.send("go on", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)
        // The teammate is told, and nothing ran twice.
        #expect(brain.received.contains { $0.turns.contains { $0.content?.contains("ran") == true && $0.content?.hasPrefix("[Muster harness]") == true } })
        #expect(work.worker.text("count") == "x\n")
        work.expectMacUntouched()
    }

    @Test func aWorkspaceThatStartedAgainCannotSayAndNothingIsRepeated() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("I do not know.")]]))
        defer { work.cleanUp() }
        work.line.fail(.afterSending)
        work.line.isDown = true
        work.model.send("go", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)
        work.worker.stop()
        try work.worker.start()
        work.line.isDown = false
        try await work.model.connectRemoteWorkspace(work.place)
        #expect(work.cards()[0].status == .failed)
        #expect(work.cards()[0].remote?.fate == .unknown)
        #expect(work.cards()[0].output == RemoteStepError.unknown.localizedDescription)
        #expect(work.worker.text("count") == "x\n")
        #expect(work.line.operations.filter { $0 == "command" }.count == 1)
        work.expectMacUntouched()
    }

    @Test func aServerThatCannotBeReachedClosesTheWayUntilThePersonConnects() async throws {
        let work = try await WorkflowScene(ScriptedProvider([
            [command(counted)], [.text("No.")], [command(counted)], [.text("Not connected.")],
        ]))
        defer { work.cleanUp() }
        work.line.fail(.unreachable)
        work.model.send("go", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)
        #expect(work.model.remoteStatus(of: work.place) == .lost(RemoteError.unreachable.localizedDescription))
        work.model.send("again", to: work.id)
        await work.model.waitForReply(work.id)
        // Not even a card: nothing could run.
        #expect(work.cards().count == 1)
        #expect(work.worker.text("count") == nil)
        work.expectMacUntouched()
    }

    // MARK: Quitting

    @Test func aStepSentBeforeAQuitIsAskedAboutAndNotSentAgain() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("?")]]))
        defer { work.cleanUp() }
        work.line.fail(.afterSending)
        work.line.isDown = true
        work.model.send("go", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)
        let brain = ScriptedProvider([[.text("Hello.")]])
        let after = work.relaunch(brain)
        #expect(after.remoteStatus(of: work.place) == .disconnected)
        #expect(work.cards(after)[0].remote?.canBeAsked == true)
        work.line.isDown = false
        try await after.connectRemoteWorkspace(work.place)
        #expect(work.cards(after)[0].status == .done)
        #expect(work.worker.text("count") == "x\n")
        #expect(work.line.operations.filter { $0 == "command" }.count == 1)
        work.expectMacUntouched()
    }

    @Test func aCardThatWaitedThroughAQuitHasToBeAskedAgain() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        await eventually { work.model.pendingApproval(of: work.id) != nil }
        let card = try #require(work.model.pendingApproval(of: work.id)?.id)
        let after = work.relaunch(ScriptedProvider([[command(counted)], [.text("?")]]))
        #expect(!after.isWaitingForApproval(work.id))
        #expect(work.cards(after)[0].status == .failed)
        #expect(work.cards(after)[0].output == "Not run: Muster quit while this waited. Ask for it again.")
        try await after.connectRemoteWorkspace(work.place)
        after.resolveApproval(card, approve: true)
        #expect(!after.isStreaming(work.id))
        #expect(work.worker.text("count") == nil)
        #expect(!work.line.operations.contains("command"))
        work.expectMacUntouched()
    }

    // MARK: Stopping

    @Test func stoppingIsNotSaidUntilTheWorkspaceSaysIt() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command("echo x >> count; sleep 20; echo late >> count")]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        try await work.answer()
        await eventually { work.worker.text("count") == "x\n" }
        work.line.isDown = true
        work.model.stop(work.id)
        await eventually { work.cards()[0].status == .failed }
        #expect(work.cards()[0].output == AppModel.askedToStop)
        #expect(work.cards()[0].remote?.canBeAsked == true)
        work.line.isDown = false
        let card = try #require(work.model.messages(for: work.id).first { $0.activity != nil }?.id)
        for _ in 0..<200 where work.cards()[0].remote?.canBeAsked == true {
            await work.model.askAboutStep(card, of: work.id)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(work.cards()[0].output?.hasSuffix("(stopped)") == true)
        #expect(work.worker.text("count") == "x\n")
        work.expectMacUntouched()
    }

    // MARK: The yes

    @Test func aYesThatComesTooLateRunsNothing() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("Late.")]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        await eventually { work.model.pendingApproval(of: work.id) != nil }
        work.clock.pass(601)
        try await work.answer()
        await work.model.waitForReply(work.id)
        #expect(work.cards()[0].status == .failed)
        #expect(work.cards()[0].output?.contains("too late") == true)
        #expect(!work.line.operations.contains("command"))
        work.expectMacUntouched()
    }

    @Test func aCardNobodyAnswersEndsByItself() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("Nobody.")]]))
        defer { work.cleanUp() }
        work.model.remoteApprovalLifetime = 0.1
        work.model.send("go", to: work.id)
        await work.model.waitForReply(work.id)
        #expect(work.cards()[0].status == .failed)
        #expect(work.cards()[0].output == "Nobody answered in time, so it did not run.")
        #expect(!work.line.operations.contains("command"))
        work.expectMacUntouched()
    }

    @Test func onlyTheCardItselfSaysYes() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("Done.")]]))
        defer { work.cleanUp() }
        var reviewed: [UUID] = []
        work.model.onReview = { reviewed.append($0) }
        work.model.selectedAgentID = work.scene.mate
        work.model.send("go", to: work.id)
        await eventually { work.model.pendingApproval(of: work.id) != nil }
        #expect(work.model.pendingApproval(in: work.id)?.approveLabel == "Review")
        // The shortcut, the island and the menu bar.
        work.model.resolvePendingApproval(in: work.id, approve: true)
        #expect(work.model.selectedAgentID == work.id)
        #expect(reviewed == [work.id])
        #expect(work.model.pendingApproval(of: work.id) != nil)
        #expect(!work.line.operations.contains("command"))
        // A no is fine from anywhere.
        work.model.resolvePendingApproval(in: work.id, approve: false)
        await work.model.waitForReply(work.id)
        #expect(work.cards().map(\.status) == [.denied])
    }

    /// What a card shows is what will be, with whatever tries not to be seen written out.
    @Test func nothingIsHiddenFromTheCard() async throws {
        let line = "echo safe \u{202E}# rm -rf /\u{202C}\u{200B}\u{A0}\u{1B}[8m"
        let work = try await WorkflowScene(ScriptedProvider([
            [command(line)], [call("write_file", "{\"path\":\"a\u{200D}.txt\",\"content\":\"one\u{2066}two\\n\"}")], [.text("OK.")],
        ]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        let first = try await work.answer(false)
        #expect(first.remote?.subject == "echo safe ⟨U+202E⟩# rm -rf /⟨U+202C⟩⟨U+200B⟩⟨U+A0⟩⟨U+1B⟩[8m")
        let second = try await work.answer(false)
        #expect(second.remote?.subject == "a⟨U+200D⟩.txt")
        #expect(second.remote?.preview == "@@ -0,0 +1,1 @@\n+one⟨U+2066⟩two")
        await work.model.waitForReply(work.id)
        work.expectMacUntouched()
    }

    // MARK: Changing files

    @Test func aFileIsReadBeforeItIsChangedAndChangedOnlyAsItWasRead() async throws {
        let edit = call("edit_file", #"{"path":"./a.txt","old_text":"one","new_text":"two"}"#)
        let brain = ScriptedProvider([
            [edit], [call("write_file", #"{"path":"a.txt","content":"all"}"#)],
            [call("read_file", #"{"path":"a.txt"}"#)], [edit], [call("read_file", #"{"path":"a.txt"}"#)], [edit], [.text("Done.")],
        ])
        let work = try await WorkflowScene(brain)
        defer { work.cleanUp() }
        try work.worker.write("a.txt", "one\n")
        work.model.send("go", to: work.id)
        // Never read: the edit does not even get a card, and the write says it is for a new file.
        let write = try await work.answer()
        #expect(write.kind == .write)
        #expect(write.remote?.preview?.hasPrefix("@@ -0,0 ") == true)
        #expect(try await work.answer().kind == .read)
        // It changes while the person looks at the diff.
        await eventually { work.model.pendingApproval(of: work.id)?.activity.kind == .edit }
        try work.worker.write("a.txt", "one more\n")
        try await work.answer()
        #expect(try await work.answer().kind == .read)
        #expect(work.worker.text("a.txt") == "one more\n")
        #expect(try await work.answer().remote?.preview == "@@ -1,1 +1,1 @@\n-one more\n+two more")
        await work.model.waitForReply(work.id)
        #expect(work.worker.text("a.txt") == "two more\n")
        #expect(work.cards().map(\.status) == [.failed, .done, .failed, .done, .done])
        let said = brain.received.compactMap { $0.turns.last?.content }
        #expect(said.contains("Error: \(RemoteStepError.readFirst("./a.txt").localizedDescription)"))
        #expect(said.contains { $0.contains("There is already a file there") })
        #expect(said.contains { $0.contains("changed since it was read") })
        work.expectMacUntouched()
    }

    @Test func aChangeTooLongToShowIsNotAsked() async throws {
        let long = String(repeating: "a line of it\\n", count: 8_000)
        let work = try await WorkflowScene(ScriptedProvider([[call("write_file", "{\"path\":\"big\",\"content\":\"\(long)\"}")], [.text("Smaller, then.")]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        await work.model.waitForReply(work.id)
        #expect(work.cards().isEmpty)
        #expect(work.worker.text("big") == nil)
    }

    @Test func aRestoreIsOnlyOfWhatTheStepLeft() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[call("write_file", #"{"path":"new.txt","content":"hi\n"}"#)], [.text("Done.")]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)
        let card = try #require(work.model.messages(for: work.id).first { $0.activity != nil }?.id)
        // Changed since: approved, and still refused there.
        try work.worker.write("new.txt", "theirs\n")
        work.model.restore(card, of: work.id)
        try await work.answer()
        await eventually { work.cards().last?.status == .failed }
        #expect(work.worker.text("new.txt") == "theirs\n")
        // As it was left: there was no file before, so there is none after.
        try work.worker.write("new.txt", "hi\n")
        await eventually { work.model.remoteRestores[work.id] == nil }
        work.model.restore(card, of: work.id)
        #expect(try await work.answer().remote?.preview == "@@ -1,1 +0,0 @@\n-hi")
        await eventually { work.cards().last?.status == .done }
        #expect(work.worker.text("new.txt") == nil)
        // Denied, or pointed somewhere else: nothing.
        await eventually { work.model.remoteRestores[work.id] == nil }
        try work.model.setDestination(nil, for: work.id)
        work.model.restore(card, of: work.id)
        await eventually { work.model.messages(for: work.id).last?.isError == true }
        work.expectMacUntouched()
    }

    @Test func aTeammateInAWorkspaceNobodyConnectedRunsNothing() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[command(counted)], [.text("Not connected.")]]))
        defer { work.cleanUp() }
        work.model.disconnectRemoteWorkspace(work.place)
        try await work.model.checkRemoteWorkspace(work.place)
        #expect(work.model.remoteStatus(of: work.place) == .disconnected)
        work.model.send("go", to: work.id)
        await work.model.waitForReply(work.id)
        #expect(work.cards().isEmpty)
        #expect(work.line.operations == ["hello", "hello"])
        work.expectMacUntouched()
    }
}

@Suite("Diffs on a card")
struct UnifiedDiffTests {
    /// Rebuilds the new text from the old one and the diff: if it can, the diff left nothing out.
    private func apply(_ diff: String, to old: String) -> String {
        var out: [Substring] = [], from = old.isEmpty ? [] : old.split(separator: "\n", omittingEmptySubsequences: false)
        if from.last?.isEmpty == true { from.removeLast() }
        var row = 0
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if let start = line.firstMatch(of: #/^@@ -(\d+),(\d+) /#) {
                let first = Int(start.1)! - (Int(start.2)! == 0 ? 0 : 1)
                out += from[row..<first]
                row = first
            } else if line.hasPrefix("+") {
                out.append(line.dropFirst())
            } else {
                #expect(from[row] == line.dropFirst())
                if line.hasPrefix(" ") { out.append(from[row]) }
                row += 1
            }
        }
        out += from[row...]
        return out.isEmpty ? "" : out.joined(separator: "\n") + "\n"
    }

    /// Every pair of files of up to four lines out of two, and then longer ones, always the same.
    @Test func nothingIsLeftOut() {
        var small = [""]
        for length in 1...4 {
            for bits in 0..<(1 << length) { small.append((0..<length).map { bits >> $0 & 1 == 0 ? "a\n" : "b\n" }.joined()) }
        }
        var wrong: [String] = []
        func check(_ old: String, _ new: String) {
            let diff = UnifiedDiff.make(from: old, to: new)
            // No diff is what two equal files have, and only they.
            if diff.isEmpty ? old != new : (old == new || apply(diff, to: old) != new) { wrong.append("\(old.debugDescription) → \(new.debugDescription)") }
        }
        for old in small { for new in small { check(old, new) } }
        var seed: UInt64 = 19
        func next(_ below: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % below
        }
        for _ in 0..<2_000 {
            let old = (0..<next(40)).map { _ in "\(next(7))\n" }
            // Half of them a few changes to the first, as an edit is; half of them anything.
            var new = next(2) == 0 ? old : (0..<next(40)).map { _ in "\(next(7))\n" }
            for _ in 0..<next(4) where !new.isEmpty { new[next(new.count)] = "\(next(7))\n" }
            check(old.joined(), new.joined())
        }
        #expect(wrong.isEmpty, "\(wrong.count): \(wrong.prefix(3))")
    }

    @Test func theLastLinesEndIsAChangeToo() {
        #expect(UnifiedDiff.make(from: "a\n", to: "a") == "@@ -1,1 +1,1 @@\n-a\n+a\n\\ No line end")
        #expect(UnifiedDiff.make(from: "a\n", to: "a\n") == "")
        #expect(UnifiedDiff.make(from: "a\r\n", to: "a\n").contains("-a⟨U+D⟩"))
    }
}
