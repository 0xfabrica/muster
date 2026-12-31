import Foundation
@testable import MusterCore
import Testing

/// A line that keeps its first answers until told, for connections that end late.
private final class HeldLine: RemoteTransport, @unchecked Sendable {
    let line: any RemoteTransport
    private let lock = NSLock()
    private var held = true
    private var waiting = false

    init(_ line: any RemoteTransport) { self.line = line }

    var isWaiting: Bool { lock.withLock { waiting } }
    func release() { lock.withLock { held = false } }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
        let answer = try await line.exchange(request, timeout: timeout)
        lock.withLock { waiting = true }
        while lock.withLock({ held }) { try? await Task.sleep(for: .milliseconds(1)) }
        return answer
    }
}

/// A good line, except that what became of a step is answered as the test says until it stops saying.
private final class MeddledLine: RemoteTransport, @unchecked Sendable {
    let line: any RemoteTransport
    let root: String
    private let lock = NSLock()
    private var told: [String: JSONValue]?

    init(_ line: any RemoteTransport, root: String) { (self.line, self.root) = (line, root) }

    var result: [String: JSONValue]? {
        get { lock.withLock { told } }
        set { lock.withLock { told = newValue } }
    }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
        guard let result, case let .object(fields) = try JSONDecoder().decode(JSONValue.self, from: request), fields["op"] == .string("status")
        else { return try await line.exchange(request, timeout: timeout) }
        return try FakeRemote.reply(to: fields, ["state": .string("done"), "answer": .object(["ok": .bool(true), "result": .object(result)])],
                                    changing: ["root": .string(root)])
    }
}

/// Waits for the answer to end or ask. What it asks is said no to, so a test that expected no card fails
/// instead of waiting for ever.
@MainActor
private func cardAsked(by id: UUID, in model: AppModel) async -> Activity? {
    await eventually { !model.isStreaming(id) || model.pendingApproval(of: id) != nil }
    let card = model.pendingApproval(of: id)
    if let card { model.resolveApproval(card.id, approve: false) }
    await model.waitForReply(id)
    return card?.activity
}

@MainActor
@Suite("One teammate for each remote workspace", .serialized)
struct RemoteOwnershipTests {
    private static let edit = #"{"path":"note.txt","old_text":"red","new_text":"blue"}"#

    @Test func aWorkspaceThatChangesHandsForgetsWhatWasRead() async throws {
        let work = try await WorkflowScene(ScriptedProvider([
            [call("read_file", #"{"path":"note.txt"}"#)], [.text("OK")],
            [call("edit_file", Self.edit)], [.text("OK")],
        ]))
        defer { work.cleanUp() }
        let mate = work.scene.mate
        try work.worker.write("note.txt", "red")
        work.model.send("read", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)

        #expect(throws: DestinationError.taken("Worker")) { try work.model.setDestination(work.place, for: mate) }
        try work.model.setDestination(nil, for: work.id)
        try work.model.setDestination(work.place, for: mate)
        work.model.send("edit", to: mate)
        #expect(await cardAsked(by: mate, in: work.model) == nil, "What the other read is not enough to edit")
        #expect(work.worker.text("note.txt") == "red")
        work.expectMacUntouched()
    }

    @Test func aCopyIsNowhereUntilThePersonChooses() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[call("run_command", #"{"command":"echo x > made"}"#)], [.text("OK")]]))
        defer { work.cleanUp() }
        let copy = try #require(work.model.duplicateAgent(work.id))
        #expect(work.model.agent(copy.id)?.destination == .undecided)
        #expect(!work.model.worksOnThisMac(copy.id))
        #expect(work.model.whyNothingRuns(at: .undecided, for: copy.id) == .undecided)

        work.model.send("go", to: copy.id)
        #expect(await cardAsked(by: copy.id, in: work.model) == nil)
        #expect(work.worker.text("made") == nil)
        work.expectMacUntouched()

        // Still so after a relaunch, and the original keeps its place.
        let next = work.relaunch(ScriptedProvider([]))
        #expect(next.agent(copy.id)?.destination == .undecided)
        #expect(next.destinationProblem(of: work.id) == nil)
        #expect(throws: DestinationError.taken("Worker")) { try next.setDestination(work.place, for: copy.id) }
        try next.setDestination(nil, for: copy.id)
        #expect(next.worksOnThisMac(copy.id))
    }

    @Test func twoThatShareOneFromBeforeRunNothingUntilOneLeaves() async throws {
        let scene = try RemoteScene(ScriptedProvider([[call("run_command", #"{"command":"echo x"}"#)], [.text("OK")]])) { state in
            let place = try! RemoteWorkspace(name: "Box", root: "/srv/app")
            state.remoteWorkspaces = [place]
            state.agents[1].destination = .remote(place.destination)
        }
        defer { scene.cleanUp() }
        let both = [scene.worker, scene.mate]
        for id in both { #expect(scene.model.destinationProblem(of: id) == .shared(["Worker", "Mate"])) }
        scene.model.send("go", to: scene.worker)
        #expect(await cardAsked(by: scene.worker, in: scene.model) == nil)
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
        // Neither was moved to this Mac to settle it. The person does.
        for id in both { #expect(scene.model.agent(id)?.destination == .remote(scene.place.destination)) }
        try scene.model.setDestination(nil, for: scene.mate)
        #expect(scene.model.destinationProblem(of: scene.worker) == nil)
    }
}

@MainActor
@Suite("One connection at a time", .serialized)
struct RemoteAttemptTests {
    @Test func aSecondAttemptWaitsForTheFirst() async throws {
        let work = try await WorkflowScene(ScriptedProvider([]))
        defer { work.cleanUp() }
        let held = HeldLine(work.line)
        work.model.makeRemoteTransport = { _ in held }
        let first = Task { try await work.model.connectRemoteWorkspace(work.place) }
        await eventually { held.isWaiting }
        #expect(work.model.remoteSessions[work.place] == nil, "The one before is closed while this one is not open")
        let line = work.line
        work.model.makeRemoteTransport = { _ in line }
        await #expect(throws: RemoteError.alreadyConnecting) { try await work.model.connectRemoteWorkspace(work.place) }
        #expect(work.model.remoteStatus(of: work.place) == .connecting)
        held.release()
        _ = await first.result
        #expect(work.model.remoteStatus(of: work.place) == .connected)
    }

    @Test func anAttemptGivenUpOpensNothingWhenItEndsWell() async throws {
        let work = try await WorkflowScene(ScriptedProvider([]))
        defer { work.cleanUp() }
        let line = work.line
        for again in [false, true] {
            let held = HeldLine(line)
            work.model.makeRemoteTransport = { _ in held }
            let first = Task { try await work.model.connectRemoteWorkspace(work.place) }
            await eventually { held.isWaiting }
            work.model.disconnectRemoteWorkspace(work.place)
            if again {
                work.model.makeRemoteTransport = { _ in line }
                try await work.model.connectRemoteWorkspace(work.place)
            }
            let open = work.model.remoteSessions[work.place]
            #expect((open != nil) == again)
            held.release()
            await #expect(throws: DestinationError.changed) { try await first.value }
            #expect(work.model.remoteSessions[work.place] === open)
            #expect(work.model.remoteStatus(of: work.place) == (again ? .connected : .disconnected))
        }
    }

    @Test func connectingAgainAnswersNoToWhatWaited() async throws {
        let work = try await WorkflowScene(ScriptedProvider([[call("run_command", #"{"command":"echo x >> count"}"#)], [.text("OK")]]))
        defer { work.cleanUp() }
        work.model.send("go", to: work.id)
        await eventually { work.model.pendingApproval(of: work.id) != nil }
        let card = try #require(work.model.pendingApproval(of: work.id))
        try await work.model.connectRemoteWorkspace(work.place)
        work.model.resolveApproval(card.id, approve: true)
        await work.model.waitForReply(work.id)
        #expect(work.model.pendingApproval(of: work.id) == nil)
        #expect(work.worker.text("count") == nil)
        #expect(!work.line.operations.contains("command"))
    }
}

@MainActor
@Suite("An answer that comes late", .serialized)
struct RemoteLateAnswerTests {
    nonisolated private static let text = "hello\n"
    nonisolated private static let version = RemoteConnection.version(of: text)

    /// Every way each step's answer can fall short of saying that it was done.
    nonisolated static let short: [(tool: String, arguments: String, results: [[String: JSONValue]])] = [
        ("run_command", #"{"command":"echo demo"}"#, [
            [:], ["output": .string("demo")], ["output": .string("demo"), "cut": .bool(false)],
            ["output": .string("demo"), "cut": .bool(false), "ended": .string("exit")],
            ["output": .string("demo"), "cut": .bool(false), "ended": .string("who knows"), "exitCode": .number(0)],
            ["cut": .bool(false), "ended": .string("exit"), "exitCode": .number(0)],
            ["removed": .bool(true)], ["bytes": .number(6), "version": .string(version)],
        ]),
        ("write_file", #"{"path":"new.txt","content":"hello\n"}"#, [
            [:], ["bytes": .number(6)], ["version": .string(version)], ["bytes": .number(5), "version": .string(version)],
            ["bytes": .number(6), "version": .string(RemoteConnection.version(of: "other"))], ["removed": .bool(true)],
            ["output": .string(""), "cut": .bool(false), "ended": .string("exit"), "exitCode": .number(0)],
        ]),
    ]

    @Test(arguments: short.indices) func shortOfWhatWasAskedItStaysInDoubt(_ row: Int) async throws {
        let (tool, arguments, results) = Self.short[row]
        let work = try await WorkflowScene(ScriptedProvider([[call(tool, arguments)], [.text("OK")]]))
        defer { work.cleanUp() }
        work.line.fail(.afterSending)
        work.line.isDown = true
        work.model.send("go", to: work.id)
        try await work.answer()
        await work.model.waitForReply(work.id)

        // What it has to say is on disk with the card: the same after quitting.
        let next = work.relaunch(ScriptedProvider([]))
        work.line.isDown = false
        let line = MeddledLine(work.line, root: work.worker.root)
        line.result = results[0]
        next.makeRemoteTransport = { _ in line }
        try await next.connectRemoteWorkspace(work.place)
        let card = try #require(next.messages(for: work.id).first { $0.activity?.remote?.canBeAsked == true })
        for result in results {
            line.result = result
            await next.askAboutStep(card.id, of: work.id)
            let now = try #require(next.message(card.id, in: work.id)?.activity)
            #expect(now.status == .failed && now.remote?.canBeAsked == true, "\(result)")
        }
        // The true answer settles it, and it was done once.
        line.result = nil
        await next.askAboutStep(card.id, of: work.id)
        #expect(next.message(card.id, in: work.id)?.activity?.status == .done)
        #expect(next.message(card.id, in: work.id)?.activity?.remote?.fate == .known)
        #expect(work.line.operations.count { ["command", "write"].contains($0) } == 1)
    }

    @Test func aRemovalHasToSayItRemoved() throws {
        func result(_ fields: [String: JSONValue]) throws -> RemoteConnection.Result {
            try JSONDecoder().decode(RemoteConnection.Result.self, from: JSONEncoder().encode(JSONValue.object(fields)))
        }
        let asked = try #require(RemoteExpectation(.remove(path: "a", expect: "v")))
        let kept = try JSONDecoder().decode(RemoteExpectation.self, from: JSONEncoder().encode(asked))
        #expect(kept == asked)
        #expect(try kept.isMet(by: result(["removed": .bool(true)])))
        for short: [String: JSONValue] in [[:], ["removed": .bool(false)], ["bytes": .number(0)], ["output": .string("")]] {
            #expect(try !kept.isMet(by: result(short)))
        }
        #expect(RemoteExpectation(.list(path: "")) == nil)
    }

    /// The same when the first answer is lost and the next one says nothing: not done, and not sent twice.
    @Test func anEmptyAnswerAtOnceIsNoAnswerEither() async throws {
        let work = try await WorkflowScene(ScriptedProvider([]))
        defer { work.cleanUp() }
        let real = try #require(work.model.remoteSessions[work.place])
        let root = work.worker.root
        let stub = FakeRemote {
            guard $0["op"] == .string("status") else { throw RemoteError.dropped }
            return try FakeRemote.reply(to: $0, ["state": .string("done"), "answer": .object(["ok": .bool(true), "result": .object([:])])],
                                        changing: ["root": .string(root)])
        }
        let session = RemoteSession(connection: RemoteConnection(workspace: real.connection.workspace, transport: stub), boot: real.boot, pause: { _ in })
        let step = try session.prepare(.command("echo x", timeout: 5))
        await #expect(throws: RemoteStepError.unconfirmed) { try await session.perform(step) }
        #expect(stub.requests.count { $0["op"] == .string("command") } == 1)
    }
}

@MainActor
@Suite("What a remote card says", .serialized)
struct RemoteCardTests {
    private func shown(_ operation: WorkspaceOperation, in session: RemoteSession) throws -> [String] {
        try RemoteStep.details(of: session.prepare(operation)).map { "\($0.label): \($0.value)" }
    }

    @Test func everyValueIsTheOneThatIsSent() async throws {
        let work = try await WorkflowScene(ScriptedProvider([]))
        defer { work.cleanUp() }
        let session = try #require(work.model.remoteSessions[work.place])
        let whole = "The whole workspace"
        #expect(try shown(.list(path: "src"), in: session) == ["Folder: “src”"])
        #expect(try shown(.list(path: ""), in: session) == ["Folder: \(whole)"])
        #expect(try shown(.find(pattern: "*.py", path: "src", limit: 9_999), in: session) == ["Names: “*.py”", "Folder: “src”", "At most: 1000 files"])
        #expect(try shown(.read(path: "a.txt", offset: 3, limit: 400), in: session) == ["File: “a.txt”", "Shown to it: Lines 3 to 402"])
        #expect(try shown(.search(pattern: "x", path: "docs", glob: " *.txt ", filesOnly: false, context: 99), in: session)
            == ["Pattern: “x”", "Folder: “docs”", "Only files: “*.txt”", "Brings: Each line and 5 around it", "At most: 100 lines"])
        #expect(try shown(.search(pattern: "x", path: "", glob: nil, filesOnly: true, context: 2), in: session)
            == ["Pattern: “x”", "Folder: \(whole)", "Only files: All", "Brings: The names of the files", "At most: 100 files"])
        #expect(try shown(.git(.diff, path: "src", ref: "main", limit: nil), in: session) == ["Git: diff", "Reference: “main”", "Only in: “src”"])
        #expect(try shown(.git(.log, path: nil, ref: nil, limit: 500), in: session)
            == ["Git: log", "Reference: Where it is now", "Only in: \(whole)", "At most: 100 commits"])
        #expect(try shown(.command("make", timeout: 90), in: session) == ["Ends after: 90 seconds"])
        #expect(try shown(.write(path: "new.txt", content: "a"), in: session) == ["File: “new.txt”", "Replaces: Nothing: it must not be there"])
        // What is sent is what was shown, not what was asked for.
        guard case let .search(_, _, glob, _, context, limit)? = try session.prepare(
            .search(pattern: "x", path: "docs", glob: " *.txt ", filesOnly: false, context: 99)
        ).wire else { Issue.record("Not a search"); return }
        #expect(glob == "*.txt" && context == 5 && limit == 100)
    }

    @Test func theLinesOfAReadAreNumbersOrItIsNotAsked() async throws {
        let work = try await WorkflowScene(ScriptedProvider([
            [call("read_file", #"{"path":"a.txt","offset":9223372036854775807,"limit":2}"#)], [.text("OK")],
        ]))
        defer { work.cleanUp() }
        let session = try #require(work.model.remoteSessions[work.place])
        func lines(_ offset: Int, _ limit: Int) throws -> String? {
            try shown(.read(path: "a.txt", offset: offset, limit: limit), in: session).last
        }
        #expect(try lines(1, .max) == "Shown to it: Lines 1 to \(Int.max)")
        #expect(Workspace.slice("first\nsecond", offset: 1, limit: .max) == "    1\tfirst\n    2\tsecond")
        #expect(try lines(1, 1) == "Shown to it: Lines 1 to 1")
        #expect(try lines(0, 400) == "Shown to it: Lines 1 to 400")
        #expect(try lines(.min, 1_000) == "Shown to it: Lines 1 to 1000")
        #expect(try lines(.max, 1) == "Shown to it: Lines \(Int.max) to \(Int.max)")
        #expect(try lines(.max - 999, 1_000) == "Shown to it: Lines \(Int.max - 999) to \(Int.max)")
        for (offset, limit) in [(Int.max, 2), (.max - 998, 1_000), (2, .max), (.max, .max)] {
            #expect(throws: RemoteStepError.badRange) { try lines(offset, limit) }
        }
        // From a teammate: no card, nothing sent, and it is told why.
        work.model.send("read", to: work.id)
        #expect(await cardAsked(by: work.id, in: work.model) == nil)
        #expect(!work.line.operations.contains("read"))
    }

    /// What the card names is what is looked for, whichever way the teammate wrote it.
    @Test(arguments: [
        ("*.txt", "“*.txt”", ["a.txt", "b.txt"]), (" *.txt ", "“*.txt”", ["a.txt", "b.txt"]), ("\n\t*.txt\u{A0}", "“*.txt”", ["a.txt", "b.txt"]),
        ("a b*", "“a b*”", ["a b.md"]), ("", "All", ["a b.md", "a.txt", "b.txt"]), ("   ", "All", ["a b.md", "a.txt", "b.txt"]),
    ])
    func findLooksForWhatItsCardNames(_ pattern: String, _ name: String, _ found: [String]) async throws {
        let work = try await WorkflowScene(ScriptedProvider([]))
        defer { work.cleanUp() }
        for path in ["a.txt", "b.txt", "a b.md"] { try work.worker.write(path, "x") }
        let session = try #require(work.model.remoteSessions[work.place])
        let step = try session.prepare(.find(pattern: pattern, path: "", limit: 200))
        #expect(RemoteStep.details(of: step).first?.value == name)
        #expect(RemoteStep.subject(of: step.operation) == (name == "All" ? "All files" : name))
        #expect(try await session.perform(step).text.split(separator: "\n").map(String.init) == found)
        // A search's filter is told and used the same way.
        let search = try session.prepare(.search(pattern: "x", path: "", glob: pattern, filesOnly: true, context: 0))
        #expect(RemoteStep.details(of: search).first { $0.label == "Only files" }?.value == name)
        #expect(try await session.perform(search).text.split(separator: "\n").map(String.init) == found)
    }

    @Test func noNamePassesForMustersWordsOrForAnotherLine() async throws {
        let work = try await WorkflowScene(ScriptedProvider([]))
        defer { work.cleanUp() }
        let session = try #require(work.model.remoteSessions[work.place])
        #expect(try shown(.list(path: "The whole workspace"), in: session) == ["Folder: “The whole workspace”"])
        #expect(try shown(.list(path: "/"), in: session) == ["Folder: “/”"], "The workspace refuses it, so it is not the whole one")
        #expect(try shown(.list(path: "docs\nFolder: safe"), in: session) == ["Folder: “docs⟨U+A⟩Folder: safe”"])
        #expect(try shown(.search(pattern: "a\u{202E}b", path: "", glob: "All", filesOnly: false, context: 0), in: session)
            .starts(with: ["Pattern: “a⟨U+202E⟩b”", "Folder: The whole workspace", "Only files: “All”"]))
    }

    /// The card is about what will be done, whatever reason comes with it, and that is what is done.
    @Test func aSearchStaysInTheScopeItsCardShows() async throws {
        let work = try await WorkflowScene(ScriptedProvider([
            [call("search_files", #"{"pattern":"hello","path":"docs","glob":"*.txt","reason":"looks in src"}"#)], [.text("OK")],
        ]))
        defer { work.cleanUp() }
        for path in ["docs/in.txt", "docs/out.md", "src/out.txt"] { try work.worker.write(path, "hello from \(path)\n") }
        work.model.send("search", to: work.id)
        let details = try #require(try await work.answer().remote?.details).map(\.value)
        #expect(details.contains("“docs”") && details.contains("“*.txt”") && !details.contains { $0.contains("src") })
        await work.model.waitForReply(work.id)
        let output = try #require(work.cards().last?.output)
        #expect(output.contains("in.txt") && !output.contains("out."))
    }
}

@Suite("Changes that look like none")
struct FaithfulDiffTests {
    /// Pieces that look like something else: line ends, our own marks, letters in one piece or two, nothing.
    private static let pieces = [
        "a", "\n", "\r", "⟨no line end⟩", "\\ No line end", "é", "e\u{301}", "\u{301}", "\u{200B}", "⟨U+200B⟩", "\u{212B}", "\u{C5}", "+", "@@",
    ]

    @Test func noTwoFilesAreTakenForTheSame() {
        var files = [""] + Self.pieces
        for one in Self.pieces { for other in Self.pieces.prefix(8) { files.append(one + other) } }
        // By bytes: Swift would take some of these for the same.
        var seen: Set<Data> = []
        files = files.filter { seen.insert(Data($0.utf8)).inserted }
        var wrong: [String] = []
        for old in files {
            var diffs: [Data: String] = [:]
            for new in files {
                let diff = UnifiedDiff.make(from: old, to: new)
                if diff.isEmpty != (Data(old.utf8) == Data(new.utf8)) { wrong.append("\(old.debugDescription) → \(new.debugDescription)") }
                if let other = diffs.updateValue(new, forKey: Data(diff.utf8)) {
                    wrong.append("\(old.debugDescription) → \(new.debugDescription) or \(other.debugDescription)")
                }
            }
        }
        #expect(files.count > 100)
        #expect(wrong.isEmpty, "\(wrong.count): \(wrong.prefix(4))")
    }

    @Test func theEndOfTheLastLineIsNotPartOfItsText() throws {
        let (bare, marked) = ("one", "one⟨no line end⟩\n")
        #expect(UnifiedDiff.make(from: bare, to: marked) == "@@ -1,1 +1,1 @@\n-one\n\\ No line end\n+one⟨U+27E8⟩no line end⟩")
        #expect(UnifiedDiff.make(from: marked, to: bare) == "@@ -1,1 +1,1 @@\n-one⟨U+27E8⟩no line end⟩\n+one\n\\ No line end")
        #expect(try RemoteSession.restoring("a", to: bare, from: marked).preview == UnifiedDiff.make(from: marked, to: bare))
    }

    @Test func anEmptyFileIsNotNoFile() throws {
        #expect(try RemoteSession.restoring("a", to: nil, from: "").preview == "(removes a file with nothing in it)")
        #expect(throws: RemoteStepError.cannotBeShown) { try RemoteSession.restoring("a", to: "same", from: "same") }
    }
}
