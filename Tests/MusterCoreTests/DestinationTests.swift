import Foundation
@testable import MusterCore
import Testing

/// Counts what it is asked to do, and answers as the test says. Nothing behind it is real.
final class SpyExecutor: WorkspaceExecutor, @unchecked Sendable {
    struct Lost: Error, LocalizedError { var errorDescription: String? { "The connection dropped." } }

    private let lock = NSLock()
    private var asked: [WorkspaceOperation] = []
    private let answer: @Sendable (WorkspaceOperation) async throws -> WorkspaceOutcome

    init(_ answer: @escaping @Sendable (WorkspaceOperation) async throws -> WorkspaceOutcome = { _ in WorkspaceOutcome("ok") }) {
        self.answer = answer
    }

    var operations: [WorkspaceOperation] { lock.withLock { asked } }

    func perform(_ operation: WorkspaceOperation) async throws -> WorkspaceOutcome {
        lock.withLock { asked.append(operation) }
        return try await answer(operation)
    }
}

/// A teammate, `worker`, in a remote workspace, with everything it could reach on this Mac switched
/// on and counted, and a second teammate, `mate`, that works on this Mac.
@MainActor
struct RemoteScene {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let local = SpyExecutor()
    let remote: SpyExecutor
    let connector = FakeMCPClient(tools: [MCPTool(name: "send", summary: "Sends", inputSchema: .object([:]), isReadOnly: true)])
    let macApps = FakeMacApps()
    let model: AppModel
    let worker: UUID
    let mate: UUID
    let place: RemoteWorkspace

    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    init(
        _ brain: any ChatProvider = ScriptedProvider([]), remote: SpyExecutor = SpyExecutor(),
        isRemote: Bool = true, change: (inout AppState) -> Void = { _ in }
    ) throws {
        self.remote = remote
        var state = AppState.initial()
        let link = Connector(name: "Mail", transport: .http(url: URL(string: "https://mail.test/mcp")!))
        state.connectors = [link]
        state.computerUse = true
        state.macApps = MacApp.allCases
        state.agents[0].name = "Worker"
        state.agents[0].fullAccess = true
        state.agents[0].trustsWeb = true
        state.agents[0].connectors = [AgentConnector(connectorID: link.id, allowsReadOnly: true)]
        var other = state.agents[0]
        other.id = UUID()
        other.name = "Mate"
        state.agents.append(other)
        change(&state)
        let place = try state.remoteWorkspaces.first ?? RemoteWorkspace(name: "Box", root: "/srv/app")
        state.remoteWorkspaces = [place]
        if isRemote { state.agents[0].destination = .remote(place.destination) }
        self.place = place
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        try store.save(state)
        let connector = connector
        model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in brain },
            makeConnectorClient: { _, _ in connector }, macApps: macApps
        ).offeringEveryTool()
        worker = state.agents[0].id
        mate = state.agents[1].id
        // No test here means to listen: one that gets that far must not reach the real microphone.
        model.makeListener = { SyntheticPushToTalkListener() }
        connect(model)
        // Its first save is still waiting. Late, it would write over what another model on this file saved.
        model.flushSave()
    }

    /// The same doubles on another model, for what happens after a relaunch.
    func connect(_ model: AppModel) {
        let (local, remote) = (local, remote)
        model.makeLocalExecutor = { _, _ in local }
        model.remoteExecutor = { _ in remote }
    }

    func relaunch(_ brain: any ChatProvider) -> AppModel {
        let connector = connector
        let next = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in brain },
            makeConnectorClient: { _, _ in connector }, macApps: macApps
        ).offeringEveryTool()
        connect(next)
        return next
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    func cards(_ id: UUID? = nil) -> [Activity] { model.messages(for: id ?? worker).compactMap(\.activity) }
    func waitingCard(_ model: AppModel? = nil) async throws -> UUID {
        let model = model ?? self.model
        await eventually { model.pendingApproval(of: worker) != nil }
        return try #require(model.pendingApproval(of: worker)?.id)
    }

    /// Nothing on this Mac was used: no executor, connector or Mac app, and no folder was made.
    func expectMacUntouched(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(local.operations.isEmpty, sourceLocation: sourceLocation)
        #expect(connector.connects == 0 && connector.callRecords.isEmpty, sourceLocation: sourceLocation)
        #expect(macApps.asked.isEmpty && macApps.addedEvents.isEmpty && macApps.addedReminders.isEmpty, sourceLocation: sourceLocation)
        #expect(model.jobs.all.isEmpty, sourceLocation: sourceLocation)
        for folder in ["Workspaces", "Spill", "Checkpoints"] {
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(folder).path), sourceLocation: sourceLocation)
        }
    }
}

/// Every tool that runs in the workspace, with a call for it and what the executor should be asked.
private let workspaceCalls: [(name: String, arguments: String, operation: WorkspaceOperation)] = [
    ("list_files", #"{"path":"src"}"#, .list(path: "src")),
    ("find_files", #"{"pattern":"*.swift"}"#, .find(pattern: "*.swift", path: "", limit: 200)),
    ("read_file", #"{"path":"a b/ñ.txt","offset":3}"#, .read(path: "a b/ñ.txt", offset: 3, limit: 400)),
    ("write_file", #"{"path":"a.txt","content":"hi"}"#, .write(path: "a.txt", content: "hi")),
    ("edit_file", #"{"path":"a.txt","old_text":"a","new_text":"b"}"#,
     .edit(path: "a.txt", edits: [Workspace.TextEdit(old_text: "a", new_text: "b")])),
    ("search_files", #"{"pattern":"TODO","glob":"*.md"}"#,
     .search(pattern: "TODO", path: "", glob: "*.md", filesOnly: false, context: 0)),
    ("read_git", #"{"show":"diff","ref":"main"}"#, .git(.diff, path: nil, ref: "main", limit: nil)),
    ("run_command", #"{"command":"make test","reason":"check","timeout":90}"#, .command("make test", timeout: 90)),
]

@Suite("Saved destinations")
struct SavedDestinationTests {
    private func json(_ state: AppState) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
    }

    private func state(_ json: [String: Any]) throws -> AppState {
        try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// The first teammate's destination replaced by `value`, or taken out with nil.
    private func state(_ original: AppState, destination value: Any?) throws -> AppState {
        var json = try json(original)
        var agents = try #require(json["agents"] as? [[String: Any]])
        agents[0]["destination"] = value
        json["agents"] = agents
        return try state(json)
    }

    @Test func aFileFromBeforeDestinationsOpensOnThisMacWithNothingElseChanged() throws {
        var original = AppState.initial()
        original.agents[0].fullAccess = true
        original.agents[0].trustsWeb = true
        original.agents[0].project = "/tmp/project"
        let card = ChatMessage(role: .assistant, content: "", activity: Activity(kind: .command, subject: "ls", status: .waiting))
        original.conversations = [Conversation(agentID: original.agents[0].id, messages: [ChatMessage(role: .user, content: "hi"), card])]
        original.pendingApprovals = [PendingApprovalRecord(
            id: card.id, agentID: original.agents[0].id, call: ToolCall(id: "c", name: "run_command", arguments: "{}")
        )]
        var old = try json(original)
        old["remoteWorkspaces"] = nil
        old["agents"] = try #require(old["agents"] as? [[String: Any]]).map { agent in agent.filter { $0.key != "destination" } }
        old["pendingApprovals"] = try #require(old["pendingApprovals"] as? [[String: Any]]).map { $0.filter { $0.key != "destination" } }

        let opened = try state(old)
        #expect(opened.agents[0].destination == .local)
        // Dates go through JSON as they always did; everything is compared after the same trip.
        let untouched = try state(json(original))
        #expect(opened == untouched)
    }

    @Test @MainActor func aRemoteDestinationIsSavedAndReadBackWithoutSecrets() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        scene.model.flushSave()

        let saved = try #require(try scene.store.load())
        #expect(saved.agents[0].destination == .remote(RemoteDestination(workspaceID: scene.place.id, root: "/srv/app", revision: 1)))
        #expect(saved.remoteWorkspaces == [scene.place])
        let json = try json(saved)
        let destination = try #require((json["agents"] as? [[String: Any]])?[0]["destination"] as? [String: Any])
        #expect(Set(destination.keys) == ["kind", "remote"])
        let remote = try #require(destination["remote"] as? [String: Any])
        #expect(Set(remote.keys) == ["workspaceID", "root", "revision"])
        let place = try #require((json["remoteWorkspaces"] as? [[String: Any]])?.first)
        #expect(Set(place.keys) == ["id", "name", "root", "revision"])
    }

    @Test func aDestinationNobodyCanReadIsNeverThisMac() throws {
        let id = UUID().uuidString
        let damaged: [Any] = [
            NSNull(), "local", 7, [String: Any](), ["kind": "moon"], ["kind": "remote"],
            ["kind": "remote", "remote": ["workspaceID": "x", "root": "/srv", "revision": 1]],
            ["kind": "remote", "remote": ["workspaceID": id, "root": "/srv/../etc", "revision": 1]],
            ["kind": "local", "remote": ["workspaceID": id, "root": "/srv", "revision": 1]],
        ]
        for value in damaged {
            let opened = try state(AppState.initial(), destination: value)
            guard case .unreadable = opened.agents[0].destination else {
                Issue.record("\(value) became \(opened.agents[0].destination)")
                continue
            }
            // Saving it again keeps it as it was, so a newer Muster can still read its own.
            let again = try #require((try json(opened)["agents"] as? [[String: Any]])?[0]["destination"])
            #expect(try JSONSerialization.data(withJSONObject: [again], options: .sortedKeys) == JSONSerialization.data(withJSONObject: [value], options: .sortedKeys))
        }
    }

    @Test func aDamagedWorkspaceIsLeftOutAndTheRestOpens() throws {
        var original = AppState.initial()
        original.remoteWorkspaces = [try RemoteWorkspace(name: "Good", root: "/srv/good")]
        var json = try json(original)
        let good = try #require(json["remoteWorkspaces"] as? [[String: Any]])
        let climbing = good[0].merging(["name": "Climbing", "root": "/srv/../etc"]) { $1 }
        json["remoteWorkspaces"] = [["id": "nonsense"], climbing] + good
        #expect(try state(json).remoteWorkspaces.map(\.name) == ["Good"])
        json["remoteWorkspaces"] = "nonsense"
        #expect(try state(json).remoteWorkspaces.isEmpty)
    }

    @Test func aRootIsAPlainAbsolutePath() throws {
        for root in ["", "/", "srv", "~/app", "/srv/../etc", "/srv/./app", "/srv//app", "/srv/app/", "/srv/a\nb", "/srv/a\u{0}b"] {
            #expect(throws: DestinationError.badRoot(root)) { try RemoteWorkspace(name: "Box", root: root) }
        }
        #expect(try RemoteWorkspace(name: "Box", root: "/home/me/mi proyecto ñ").root == "/home/me/mi proyecto ñ")
    }
}

@MainActor
@Suite("Tools in a remote workspace", .serialized)
struct RemoteToolTests {
    /// Every name `performTool` knows, read from its source: a tool added there is in these tests
    /// without anyone remembering to add it.
    static let dispatched: Set<String> = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("Sources/MusterCore/AppModel+ToolExecution.swift")
        guard let source = try? String(contentsOf: file, encoding: .utf8),
              let start = source.range(of: "switch call.name {"),
              let end = source.range(of: "default: return .text", range: start.upperBound..<source.endIndex)
        else { return [] }
        var names: Set<String> = []
        for match in source[start.upperBound..<end.lowerBound].matches(of: /case ((?:"[a-z_]+",?\s*)+):/) {
            for name in match.1.matches(of: /"([a-z_]+)"/) { names.insert(String(name.1)) }
        }
        return names
    }()

    @Test func theDispatcherIsReadWhole() {
        #expect(Self.dispatched.count > 80)
        // Written out, so that letting one more tool act away from this Mac changes a test.
        #expect(DestinationPolicy.remoteTools == Set(workspaceCalls.map(\.name)))
        #expect(Self.dispatched.isSuperset(of: DestinationPolicy.remoteTools))
        #expect(Self.dispatched.isSuperset(of: ["read_web", "ask_teammate", "daytona_computer", "fill_card", "drive_click", "use_connector_tool"]))
    }

    /// docs/destinations.md has a row for every tool, with what the policy really decides.
    @Test func theMatrixInTheDocsIsTheOneInForce() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("docs/destinations.md"), encoding: .utf8)
        var decided: [String: String] = [:]
        for line in text.split(separator: "\n") where line.hasPrefix("| `") {
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            for name in cells[0].matches(of: /`([a-z_]+)`/) { decided[String(name.1)] = cells[2] }
        }
        #expect(Set(decided.keys) == Self.dispatched)
        for (name, decision) in decided {
            #expect((decision == "Asks, then runs there") == DestinationPolicy.remoteTools.contains(name), "\(name)")
        }
    }

    @Test(arguments: workspaceCalls.indices)
    func aWorkspaceToolRunsThereAfterAYesAndNeverHere(_ index: Int) async throws {
        let (name, arguments, operation) = workspaceCalls[index]
        let scene = try RemoteScene(ScriptedProvider([[call(name, arguments)], [.text("Done.")]]))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        // Full access and web trust are both on in the saved teammate; neither counts there.
        let card = try await scene.waitingCard()
        #expect(scene.remote.operations.isEmpty)
        scene.model.resolveApproval(card, approve: true)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.remote.operations == [operation])
        #expect(scene.cards().map(\.status) == [.done])
        scene.expectMacUntouched()
    }

    @Test(arguments: workspaceCalls.indices)
    func theSameToolOnThisMacStillRunsHere(_ index: Int) async throws {
        let (name, arguments, operation) = workspaceCalls[index]
        let scene = try RemoteScene(ScriptedProvider([[call(name, arguments)], [.text("Done.")]]), isRemote: false)
        defer { scene.cleanUp() }
        var fullAccess: [Bool] = []
        let local = scene.local
        scene.model.makeLocalExecutor = { fullAccess.append($1); return local }
        let project = scene.directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        scene.model.setProject(project, for: scene.worker)
        scene.model.send("go", to: scene.worker)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.local.operations == [operation])
        #expect(fullAccess == [true])
        #expect(scene.remote.operations.isEmpty)
    }

    @Test func aNoRunsNothingAnywhere() async throws {
        let scene = try RemoteScene(ScriptedProvider([[call("run_command", #"{"command":"rm -rf x","reason":"r"}"#)], [.text("OK.")]]))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        scene.model.resolveApproval(try await scene.waitingCard(), approve: false)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    /// Straight into the dispatcher, past the check of what was offered: the model cannot call these
    /// by naming them, and neither can a caller that says they were offered.
    @Test func everyOtherToolIsRefusedEvenWhenCalledByName() async throws {
        let scene = try RemoteScene()
        defer { scene.cleanUp() }
        let agent = try #require(scene.model.agent(scene.worker))
        let mail = ConnectorToolRef(
            connectorID: try #require(scene.model.connectors.first?.id), connectorName: "Mail", toolName: "send", isReadOnly: true
        )
        let names = Self.dispatched.subtracting(DestinationPolicy.remoteTools).sorted() + ["mail__send", "a_tool_of_next_year"]
        let arguments = #"{"path":"a","url":"https://x.test","command":"ls","teammate":"Mate","message":"m","tool":"mail__send","goal":"g","text":"t","prompt":"p","fact":"f","title":"T","body":"b","name":"n","app":"Finder","query":"q"}"#
        for name in names {
            let result = await scene.model.runTools(
                [ToolCall(id: name, name: name, arguments: arguments)], from: agent,
                scope: scene.model.answerScope(for: scene.worker), depth: 0, connectors: ["mail__send": mail],
                knownTools: Set(names), parallelReads: []
            )
            #expect(result.map(\.text) == [DestinationPolicy.refusal(name)], "\(name)")
        }
        #expect(scene.model.messages(for: scene.worker).isEmpty)
        #expect(scene.model.messages(for: scene.mate).isEmpty)
        #expect(scene.model.state.memories.isEmpty)
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func aTeammateWithAnUnreadableDestinationHasNoTools() async throws {
        let scene = try RemoteScene(isRemote: false) { $0.agents[0].destination = .unreadable(.string("moon")) }
        defer { scene.cleanUp() }
        let agent = try #require(scene.model.agent(scene.worker))
        let names = Self.dispatched
        for (name, arguments, _) in workspaceCalls {
            let result = await scene.model.runTools(
                [ToolCall(id: "c", name: name, arguments: arguments)], from: agent,
                scope: scene.model.answerScope(for: scene.worker), depth: 0, connectors: [:], knownTools: names, parallelReads: []
            )
            #expect(result[0].text.hasPrefix("Error"), "\(name)")
        }
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func onlyWhatRunsThereIsOffered() async throws {
        let brain = ScriptedProvider(text: "Hi.")
        let scene = try RemoteScene(brain)
        defer { scene.cleanUp() }
        // What it loaded while it worked on this Mac does not come with it.
        scene.model.state.updateConversation(for: scene.worker) { $0.loadedTools = ["show_table", "calendar_events"] }
        scene.model.offersEveryTool = false
        scene.model.send("hello", to: scene.worker, references: [.connector(try #require(scene.model.connectors.first?.id))])
        await scene.model.waitForReply(scene.worker)
        let request = try #require(brain.received.first)
        #expect(Set(request.tools.map(\.name)) == DestinationPolicy.remoteTools)
        // Each asks, so none may run beside another.
        #expect(request.tools.allSatisfy { !$0.mayRunInParallel })
        let command = try #require(request.tools.first { $0.name == "run_command" })
        let schema = String(decoding: try JSONEncoder().encode(command.parameters), as: UTF8.self)
        #expect(!schema.contains("background"))
        let prompt = request.turns.compactMap(\.content).joined(separator: "\n")
        #expect(prompt.contains("/srv/app"))
        for absent in ["ask_teammate", "schedule_routine", "tool_search", "full access", "read_web"] {
            #expect(!prompt.contains(absent), "\(absent)")
        }
        scene.expectMacUntouched()
    }

    @Test func aBackgroundCommandIsRefusedThere() async throws {
        let scene = try RemoteScene(ScriptedProvider([
            [call("run_command", #"{"command":"npm run dev","reason":"r","background":true}"#)], [.text("OK.")],
        ]))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.cards().isEmpty)
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func aFailureThereIsNotTriedHere() async throws {
        let brain = ScriptedProvider([[call("write_file", #"{"path":"a.txt","content":"x"}"#)], [.text("It failed.")]])
        let scene = try RemoteScene(brain, remote: SpyExecutor { _ in throw SpyExecutor.Lost() })
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        scene.model.resolveApproval(try await scene.waitingCard(), approve: true)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.remote.operations.count == 1)
        #expect(scene.cards().map(\.status) == [.failed])
        #expect(brain.received.last?.turns.last?.content == "Error: The connection dropped.")
        scene.expectMacUntouched()
    }

    @Test func aFailedCommandSaysSoOnItsCard() async throws {
        let failed = CommandResult(output: "no such target", exitCode: 2, timedOut: false)
        let scene = try RemoteScene(
            ScriptedProvider([[call("run_command", #"{"command":"make","reason":"r"}"#)], [.text("No.")]]),
            remote: SpyExecutor { _ in WorkspaceOutcome(failed) }
        )
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        scene.model.resolveApproval(try await scene.waitingCard(), approve: true)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.cards().map(\.status) == [.failed])
        #expect(scene.cards().first?.commandExitCode == 2)
        scene.expectMacUntouched()
    }

    @Test func withoutAConnectionNothingIsAskedOrRun() async throws {
        let scene = try RemoteScene(ScriptedProvider([[call("list_files", "{}")], [.text("Not connected.")]]))
        defer { scene.cleanUp() }
        scene.model.remoteExecutor = { _ in nil }
        scene.model.send("go", to: scene.worker)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.cards().isEmpty)
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func aConnectionLostWhileTheCardWaitsRunsNothing() async throws {
        let scene = try RemoteScene(ScriptedProvider([[call("list_files", "{}")], [.text("Not connected.")]]))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        scene.model.remoteExecutor = { _ in nil }
        scene.model.resolveApproval(card, approve: true)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.cards().map(\.status) == [.failed])
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func stoppingACommandThereStartsNothingHere() async throws {
        let scene = try RemoteScene(
            ScriptedProvider([[call("run_command", #"{"command":"sleep 99","reason":"r"}"#)]]),
            remote: SpyExecutor { _ in try await Task.sleep(for: .seconds(60)); return WorkspaceOutcome("late") }
        )
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        scene.model.resolveApproval(try await scene.waitingCard(), approve: true)
        await eventually { !scene.remote.operations.isEmpty }
        scene.model.stop(scene.worker)
        await eventually { !scene.model.isStreaming(scene.worker) }
        #expect(scene.remote.operations.count == 1)
        scene.expectMacUntouched()
    }

    @Test func longOutputIsNotKeptOnThisMac() async throws {
        let brain = ScriptedProvider([[call("read_file", #"{"path":"big"}"#)], [.text("Long.")]])
        let scene = try RemoteScene(brain, remote: SpyExecutor { _ in WorkspaceOutcome(String(repeating: "line\n", count: 20_000)) })
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        scene.model.resolveApproval(try await scene.waitingCard(), approve: true)
        await scene.model.waitForReply(scene.worker)
        let read = try #require(brain.received.last?.turns.last?.content)
        #expect(read.count < 20_000)
        #expect(!read.contains("read_output"))
        scene.expectMacUntouched()
    }

    @Test func aRehearsedRoutineOffersNothingThere() async throws {
        let brain = ScriptedProvider(text: "Would do.")
        let scene = try RemoteScene(brain) { state in
            state.routines = [Routine(
                agentID: state.agents[0].id, title: "Check", instructions: "Run the tests", schedule: .every(hours: 2),
                nextRun: .now, dryRun: true
            )]
        }
        defer { scene.cleanUp() }
        scene.model.runRoutineNow(try #require(scene.model.state.routines.first?.id))
        await eventually { !scene.model.isStreaming(scene.worker) && !brain.received.isEmpty }
        #expect(brain.received.first?.tools.isEmpty == true)
        scene.expectMacUntouched()
    }
}

@MainActor
@Suite("Changing where a teammate works", .serialized)
struct ChangingDestinationTests {
    private static let command = [[call("run_command", #"{"command":"make deploy","reason":"r"}"#)], [StreamEvent.text("Done.")]]

    enum Change: CaseIterable { case toThisMac, moved, removed, elsewhere }

    @Test(arguments: Change.allCases)
    func aWaitingCardDoesNotSurviveAChange(_ change: Change) async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        switch change {
        case .toThisMac: try scene.model.setDestination(nil, for: scene.worker)
        case .moved: try scene.model.moveRemoteWorkspace(scene.place.id, to: "/srv/other")
        case .removed: scene.model.removeRemoteWorkspace(scene.place.id)
        case .elsewhere: try scene.model.setDestination(try scene.model.addRemoteWorkspace(name: "B", root: "/srv/b").id, for: scene.worker)
        }
        // The yes comes anyway, late.
        scene.model.resolveApproval(card, approve: true)
        await eventually { !scene.model.isStreaming(scene.worker) }
        #expect(scene.cards().map(\.status) == [.denied])
        #expect(!scene.model.isWaitingForApproval(scene.worker))
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func aCommandWaitingHereDoesNotRunThere() async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command), isRemote: false) {
            $0.agents[0].fullAccess = false
        }
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        scene.model.resolveApproval(card, approve: true)
        await eventually { !scene.model.isStreaming(scene.worker) }
        #expect(scene.remote.operations.isEmpty)
        #expect(scene.local.operations.isEmpty)
    }

    /// Here too: the card was for the folder it was asked in.
    @Test func aCommandRunsInTheFolderItWasApprovedFor() async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command), isRemote: false) { $0.agents[0].fullAccess = false }
        defer { scene.cleanUp() }
        let asked = scene.model.workspace(for: scene.worker).root
        var folders: [URL] = []
        let local = scene.local
        scene.model.makeLocalExecutor = { space, _ in folders.append(space.root); return local }
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        let other = scene.directory.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        scene.model.setProject(other, for: scene.worker)
        scene.model.resolveApproval(card, approve: true)
        await scene.model.waitForReply(scene.worker)
        #expect(folders == [asked])
        #expect(scene.local.operations.count == 1)
    }

    @Test func aMessageThatWaitedDoesNotKeepABrokenDestinationTrying() async throws {
        let scene = try RemoteScene(isRemote: false) { $0.agents[0].destination = .unreadable(.null) }
        defer { scene.cleanUp() }
        scene.model.steering[scene.worker] = [ChatMessage(role: .user, content: "hello?")]
        scene.model.startAnswerIfIdle(for: scene.worker)
        await eventually { !scene.model.isStreaming(scene.worker) }
        scene.model.stop(scene.worker)
        #expect(scene.model.messages(for: scene.worker).filter(\.isError).count == 1)
    }

    /// Even if nothing stopped the answer: the call was made for one destination and the teammate is
    /// in another when the yes arrives.
    @Test func theDestinationIsCheckedAgainAfterTheYes() async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        scene.model.state.agents[0].destination = .local
        scene.model.resolveApproval(card, approve: true)
        await eventually { !scene.model.isStreaming(scene.worker) }
        #expect(scene.cards().map(\.status) == [.failed])
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func whatTheModelAsksForAfterAChangeIsDropped() async throws {
        let scene = try RemoteScene()
        defer { scene.cleanUp() }
        let agent = try #require(scene.model.agent(scene.worker))
        let scope = scene.model.answerScope(for: scene.worker)
        try scene.model.setDestination(nil, for: scene.worker)
        let result = await scene.model.runTools(
            [ToolCall(id: "c", name: "run_command", arguments: #"{"command":"ls","reason":"r"}"#)], from: agent,
            scope: scope, depth: 0, connectors: [:], knownTools: ["run_command"], parallelReads: []
        )
        #expect(result.map(\.text) == ["Stopped."])
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func aStaleOrMissingWorkspaceAnswersNothing() async throws {
        let brain = ScriptedProvider(text: "I should not be asked.")
        for change in [Change.moved, .removed] {
            let scene = try RemoteScene(brain)
            defer { scene.cleanUp() }
            if change == .moved { try scene.model.moveRemoteWorkspace(scene.place.id, to: "/srv/other") }
            else { scene.model.removeRemoteWorkspace(scene.place.id) }
            let problem = try #require(scene.model.destinationProblem(of: scene.worker))
            #expect(problem == (change == .moved ? .changed : .missing))
            scene.model.send("go", to: scene.worker)
            await scene.model.waitForReply(scene.worker)
            #expect(scene.model.messages(for: scene.worker).last?.content == problem.localizedDescription)
            #expect(brain.received.isEmpty)
            scene.expectMacUntouched()
        }
    }

    @Test func aBrokenDestinationStopsBeforeTheBrainAndLeavesTheOthersWorking() async throws {
        let brain = ScriptedProvider(text: "Hello.")
        let scene = try RemoteScene(brain, isRemote: false) { $0.agents[0].destination = .unreadable(.null) }
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        await scene.model.waitForReply(scene.worker)
        #expect(brain.received.isEmpty)
        scene.expectMacUntouched()
        scene.model.send("go", to: scene.mate)
        await scene.model.waitForReply(scene.mate)
        #expect(scene.model.messages(for: scene.mate).last?.content == "Hello.")
    }

    /// Words from another machine are in the conversation by then: the way back starts asking.
    @Test func freeAccessDoesNotCrossInEitherDirection() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        #expect(scene.model.agent(scene.worker)?.fullAccess == false)
        #expect(scene.model.agent(scene.worker)?.trustsWeb == false)
        scene.model.state.agents[0].fullAccess = true
        try scene.model.setDestination(nil, for: scene.worker)
        #expect(scene.model.agent(scene.worker)?.fullAccess == false)
    }

    /// The teammate editor saves a whole copy, which may be older than the destination.
    @Test func savingATeammateDoesNotMoveIt() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        var copy = try #require(scene.model.agent(scene.worker))
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        copy.name = "Renamed"
        scene.model.updateAgent(copy)
        #expect(scene.model.agent(scene.worker)?.name == "Renamed")
        #expect(scene.model.agent(scene.worker)?.destination == .remote(scene.place.destination))
    }

    @Test func jobsOnThisMacEndWhenTheTeammateLeaves() async throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let folder = scene.directory
        let job = try scene.model.jobs.start("sleep 30", in: folder, agentID: scene.worker, fenced: false)
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        await eventually { scene.model.jobs.all.first { $0.id == job.id }?.isRunning == false }
    }

    /// Not even in the same place: the connection it was approved for ended with the quit (ADR 0077).
    @Test func aYesDoesNotOutliveAQuitThere() async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        scene.model.flushSave()
        #expect(try scene.store.load()?.pendingApprovals.isEmpty == true)

        let brain = ScriptedProvider(Self.command)
        let after = scene.relaunch(brain)
        #expect(after.messages(for: scene.worker).first { $0.id == card }?.activity?.status == .failed)
        after.resolveApproval(card, approve: true)
        await eventually { !after.isStreaming(scene.worker) }
        #expect(brain.received.isEmpty)
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }

    @Test(arguments: [Destination.local, .unreadable(.null), .remote(RemoteDestination(workspaceID: UUID(), root: "/srv/app", revision: 1))])
    func aYesAfterARelaunchDoesNotCountSomewhereElse(_ other: Destination) async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command))
        defer { scene.cleanUp() }
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        scene.model.flushSave()
        var saved = try #require(try scene.store.load())
        saved.agents[0].destination = other
        try scene.store.save(saved)

        let brain = ScriptedProvider(Self.command)
        let after = scene.relaunch(brain)
        after.resolveApproval(card, approve: true)
        await eventually { !after.isStreaming(scene.worker) }
        #expect(brain.received.isEmpty)
        #expect(after.messages(for: scene.worker).first { $0.id == card }?.activity?.status == .failed)
        #expect(!after.isWaitingForApproval(scene.worker))
        #expect(scene.remote.operations.isEmpty)
        scene.expectMacUntouched()
    }
}

@MainActor
@Suite("Ways around a remote workspace", .serialized)
struct RemoteDetourTests {
    @Test func aCodingToolOnThisMacIsNotABrainThere() async throws {
        for local in [LocalBrain.claudeCode, .codex, .openCode] {
            let brain = ScriptedProvider(text: "I have my own tools.")
            let project = FileManager.default.temporaryDirectory
            let scene = try RemoteScene(brain) {
                $0.agents[0].providerID = local.providerID
                $0.agents[0].project = project.path
            }
            defer { scene.cleanUp() }
            scene.model.send("go", to: scene.worker)
            await scene.model.waitForReply(scene.worker)
            #expect(brain.received.isEmpty, "\(local)")
            #expect(scene.model.messages(for: scene.worker).last?.content == AppModel.localBrainAway)
            #expect(scene.model.mcpBridge == nil)
            scene.expectMacUntouched()
        }
    }

    @Test func aCodingToolIsNotTheBackupThereEither() throws {
        let scene = try RemoteScene {
            $0.agents[0].backupProviderID = LocalBrain.openCode.providerID
            $0.agents[1].backupProviderID = LocalBrain.openCode.providerID
        }
        defer { scene.cleanUp() }
        let (worker, mate) = (try #require(scene.model.agent(scene.worker)), try #require(scene.model.agent(scene.mate)))
        #expect(scene.model.backupBrain(for: worker) == nil)
        #expect(scene.model.backupBrain(for: mate) != nil)
    }

    @Test func aProjectOnThisMacIsNotItsProject() throws {
        let scene = try RemoteScene { $0.agents[0].project = FileManager.default.temporaryDirectory.path }
        defer { scene.cleanUp() }
        #expect(scene.model.agent(scene.worker)?.projectURL == nil)
        #expect(scene.model.localWorkspace(for: scene.worker) == nil)
        #expect(scene.model.recentFiles(of: scene.worker).isEmpty)
    }

    @Test func workDoesNotPassBetweenItAndAnotherTeammate() async throws {
        let scene = try RemoteScene(ScriptedProvider([[ask("Worker", "do it")], [.text("They cannot.")]]))
        defer { scene.cleanUp() }
        scene.model.send("ask the worker", to: scene.mate)
        await scene.model.waitForReply(scene.mate)
        #expect(scene.model.messages(for: scene.worker).isEmpty)
        #expect(scene.model.messages(for: scene.mate).allSatisfy { $0.handoff == nil })
        // Nor through the bridge a coding tool on this Mac uses.
        let bridged = await scene.model.performBridgeTool(
            callingID: scene.mate, name: "muster_ask_teammate", arguments: ["teammate": .string("Worker"), "message": .string("do it")]
        )
        #expect(bridged.isError)
        #expect(scene.model.messages(for: scene.worker).isEmpty)
    }

    @Test func theBridgeHasNothingForIt() async throws {
        let scene = try RemoteScene()
        defer { scene.cleanUp() }
        let offeredToMate = scene.model.bridgeToolSpecs(for: scene.mate).map(\.name)
        #expect(!offeredToMate.isEmpty)
        #expect(scene.model.bridgeToolSpecs(for: scene.worker).isEmpty)
        for name in offeredToMate + ["muster_desktop_look", "muster_daytona_computer", "muster_schedule_routine"] {
            let result = await scene.model.performBridgeTool(callingID: scene.worker, name: name, arguments: ["fact": .string("f")])
            #expect(result.isError, "\(name)")
        }
        #expect(await scene.model.mcpBridgeEndpoint(for: scene.worker) == nil)
        #expect(scene.model.openDesktopBridgeSession(for: scene.worker) == nil)
        #expect(scene.model.state.memories.isEmpty)
        scene.expectMacUntouched()
    }

    @Test func itDoesNotSpeakInARoom() async throws {
        let brain = ScriptedProvider(text: "Reading your project.")
        let scene = try RemoteScene(brain)
        defer { scene.cleanUp() }
        let room = scene.model.addRoom(name: "Review", memberIDs: [scene.worker], project: FileManager.default.temporaryDirectory.path)
        scene.model.post("@Worker what do you think?", to: room.id)
        await eventually { !scene.model.isBusy(room: room.id) }
        #expect(brain.received.isEmpty)
        #expect(scene.model.room(room.id)?.messages.last?.isError == true)
        scene.model.handOffRoomFixes(room.id, to: scene.worker)
        #expect(brain.received.isEmpty)
        #expect(!scene.model.isStreaming(scene.worker))
        #expect(scene.model.agent(scene.worker)?.project == nil)
        scene.expectMacUntouched()
    }

    @Test func liveDriveAndTheScreenStayWithTheMac() throws {
        let scene = try RemoteScene()
        defer { scene.cleanUp() }
        scene.model.startLive(for: scene.worker, desktopMode: nil)
        #expect(scene.model.liveSession == nil)
        scene.model.beginPushToTalk(for: scene.worker, intendedApp: nil, mode: nil)
        #expect(!scene.model.pushToTalkState.isListening)
        let worker = try #require(scene.model.agent(scene.worker))
        for mode in DesktopMode.allCases {
            scene.model.setDesktopMode(mode, for: scene.worker)
            #expect(scene.model.desktopModes[scene.worker] == nil)
            #expect(scene.model.desktopBrainIssue(for: worker, mode: mode) != nil)
        }
    }

    @Test func aLiveSessionEndsWhenItsTeammateLeavesTheMac() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        scene.model.startLive(for: scene.worker, desktopMode: nil)
        #expect(scene.model.liveSession != nil)
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        #expect(scene.model.liveSession == nil)
    }

    @Test func aFileOnThisMacIsNotSentAlong() async throws {
        let brain = ScriptedProvider(text: "Which file?")
        let scene = try RemoteScene(brain)
        defer { scene.cleanUp() }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try "the secret plan".write(to: source, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: source) }
        #expect(throws: DestinationError.localFiles) { try scene.model.importFile(source, for: scene.worker) }
        #expect(throws: DestinationError.localFiles) { try scene.model.importPastedImage(Data([1]), for: scene.worker) }

        // A reference to a file another teammate has here.
        let file = try scene.model.importFile(source, for: scene.mate)
        scene.model.send("read this", to: scene.worker, references: [file, .teammate(scene.mate)])
        await scene.model.waitForReply(scene.worker)
        let sent = try #require(brain.received.first).turns.compactMap(\.content).joined()
        #expect(!sent.contains("the secret plan"))
        #expect(!sent.contains("ask_teammate"))
        #expect(scene.model.messages(for: scene.worker).first { $0.role == .user }?.attachments == nil)
        #expect(scene.model.messages(for: scene.worker).contains { $0.isError && $0.content.contains(source.lastPathComponent) })
        #expect(scene.local.operations.isEmpty)
    }

    @Test func aRequestForACloudComputerDoesNotBuyOne() async throws {
        let brain = ScriptedProvider(text: "I cannot from here.")
        let scene = try RemoteScene(brain) { $0.agents[0].daytonaEnabled = true }
        defer { scene.cleanUp() }
        scene.model.send("Create a Daytona Linux computer", to: scene.worker)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.cards().isEmpty)
        #expect(brain.received.first?.tools.contains { $0.name == "daytona_computer" } == false)
        scene.expectMacUntouched()
    }

    /// The card is from when the teammate worked here. Its path means another file there.
    @Test func restoreDoesNotReachBackToThisMac() async throws {
        let scene = try RemoteScene(ScriptedProvider([[call("write_file", #"{"path":"a.txt","content":"new"}"#)], [.text("Done.")]]), isRemote: false)
        defer { scene.cleanUp() }
        scene.model.makeLocalExecutor = { LocalWorkspaceExecutor(space: $0, fullAccess: $1) }
        let space = try #require(scene.model.localWorkspace(for: scene.worker))
        try space.prepare()
        try space.write("a.txt", "old")
        scene.model.send("go", to: scene.worker)
        await scene.model.waitForReply(scene.worker)
        #expect(try space.read("a.txt") == "new")
        let card = try #require(scene.model.messages(for: scene.worker).first { $0.activity != nil }?.id)

        try scene.model.setDestination(scene.place.id, for: scene.worker)
        scene.model.restore(card, of: scene.worker)
        #expect(try space.read("a.txt") == "new")
        #expect(scene.model.messages(for: scene.worker).last?.isError == true)

        try scene.model.setDestination(nil, for: scene.worker)
        scene.model.restore(card, of: scene.worker)
        #expect(try space.read("a.txt") == "old")
    }

    @Test func aTeammateFromAFileWorksOnThisMac() throws {
        let scene = try RemoteScene()
        defer { scene.cleanUp() }
        let data = try scene.model.exportTeammate(scene.worker)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("srv") && !text.contains(scene.place.id.uuidString))
        #expect(try scene.model.add(try TeammateFile.decode(data), as: "Copy").agent.destination == .local)
    }
}

extension ChangingDestinationTests {
    @Test func auditRestartProject() async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command), isRemote: false) { $0.agents[0].fullAccess = false }
        defer { scene.cleanUp() }
        let asked = scene.model.workspace(for: scene.worker).root
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        scene.model.flushSave()
        let after = scene.relaunch(ScriptedProvider(Self.command))
        let other = scene.directory.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        after.setProject(other, for: scene.worker)
        var folders: [URL] = []
        let local = scene.local
        after.makeLocalExecutor = { space, _ in folders.append(space.root); return local }
        after.resolveApproval(card, approve: true)
        await eventually { !after.isStreaming(scene.worker) || after.pendingApproval(of: scene.worker) != nil }
        after.stop(scene.worker)
        scene.model.stop(scene.worker)
        let destinations = folders.map { $0.standardizedFileURL.path }
        #expect(!destinations.contains(other.standardizedFileURL.path))
        #expect(destinations.allSatisfy { $0 == asked.standardizedFileURL.path })
    }

    @Test func auditNoProvider() async throws {
        let scene = try RemoteScene()
        defer { scene.cleanUp() }
        scene.model.state.agents[0].providerID = UUID()
        scene.model.steering[scene.worker] = [ChatMessage(role:.user,content:"queued")]
        // Bound the reproduction to two iterations so the test cannot spin forever.
        for _ in 0..<2 where !(scene.model.steering[scene.worker]?.isEmpty ?? true) {
            _ = await scene.model.respond(scene.worker, depth:0)
        }
        let count = scene.model.messages(for:scene.worker).filter(\.isError).count
        #expect(count == 1)
        #expect(scene.model.steering[scene.worker]?.isEmpty ?? true)
        scene.model.stop(scene.worker)
    }
    @Test func auditStaleEditor() throws {
        let scene = try RemoteScene(isRemote:false)
        defer { scene.cleanUp() }
        var copy = try #require(scene.model.agent(scene.worker))
        try scene.model.setDestination(scene.place.id, for:scene.worker)
        copy.name = "Renamed"
        scene.model.updateAgent(copy)
        #expect(scene.model.agent(scene.worker)?.fullAccess == false)
        #expect(scene.model.agent(scene.worker)?.trustsWeb == false)
    }
}

extension ChangingDestinationTests {
    /// The same project again counts; one that is gone, or a record that never said which, does not.
    @Test(arguments: ["same", "gone", "unknown"])
    func aYesAfterARelaunchIsForTheProjectItWasAskedIn(_ case: String) async throws {
        let scene = try RemoteScene(ScriptedProvider(Self.command), isRemote: false) { $0.agents[0].fullAccess = false }
        defer { scene.cleanUp() }
        let project = scene.directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        scene.model.setProject(project, for: scene.worker)
        scene.model.send("go", to: scene.worker)
        let card = try await scene.waitingCard()
        scene.model.flushSave()
        if `case` == "gone" { try FileManager.default.removeItem(at: project) }
        if `case` == "unknown" {
            var saved = try #require(try scene.store.load())
            saved.pendingApprovals[0].folder = nil
            try scene.store.save(saved)
        }

        let after = scene.relaunch(ScriptedProvider(Self.command))
        after.resolveApproval(card, approve: true)
        await after.waitForReply(scene.worker)
        #expect(scene.local.operations.count == (`case` == "same" ? 1 : 0))
        #expect(after.messages(for: scene.worker).first { $0.id == card }?.activity?.status == (`case` == "same" ? .done : .failed))
        #expect(!after.isWaitingForApproval(scene.worker))
    }

    /// Every way `respond` ends before it asks a brain. What waited must be gone after one answer,
    /// or the loops that call it again while something waits never end.
    enum Refusal: CaseIterable {
        case noProvider, noKey, signedOut, noScreen, noFreeModel, cloudComputer, unreadable, localBrainAway
    }

    @Test(arguments: Refusal.allCases)
    func whatWaitedIsAnsweredOnceHoweverTheAnswerEnds(_ refusal: Refusal) async throws {
        let brain = ScriptedProvider([])
        let scene = try RemoteScene(brain, isRemote: refusal == .localBrainAway) { state in
            switch refusal {
            case .noProvider: state.agents[0].providerID = UUID()
            case .signedOut: state.agents[0].providerID = ChatGPTPlan.providerID
            case .noScreen: state.agents[0].model = "text-only"
            case .noFreeModel, .localBrainAway, .cloudComputer:
                state.agents[0].providerID = LocalBrain.openCode.providerID
                state.agents[0].model = LocalBrain.openCodeAutoFreeModel
                state.agents[0].daytonaEnabled = refusal == .cloudComputer
            case .unreadable: state.agents[0].destination = .unreadable(.null)
            case .noKey: break
            }
        }
        defer { scene.cleanUp() }
        let model = scene.model
        if refusal == .noKey || refusal == .cloudComputer {
            for provider in model.state.providers { model.secretCache[provider.id.uuidString] = "" }
            model.secretCache[DaytonaClient.apiKeyName] = ""
        }
        if refusal == .noScreen { model.setDesktopMode(.guide, for: scene.worker) }
        let message = ChatMessage(role: .user, content: refusal == .cloudComputer ? "Create a Daytona Linux computer" : "queued")
        model.append(message, to: scene.worker)
        model.steering[scene.worker] = [message]
        var answers = 0
        // Bounded, so a failure is a failure and not a process that never ends.
        while answers < 3, !(model.steering[scene.worker]?.isEmpty ?? true) {
            _ = await model.respond(scene.worker, depth: 0)
            answers += 1
        }
        #expect(answers == 1)
        #expect(brain.received.isEmpty)
        let replies = model.messages(for: scene.worker).filter { $0.role == .assistant }
        #expect(replies.count == 1)
        #expect(replies.first?.isError == (refusal != .cloudComputer))
    }

    /// There and back: the destination is the same as in the old copy, the permissions are not.
    @Test func anOldCopyDoesNotBringFreeAccessBackAfterAReturn() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let old = try #require(scene.model.agent(scene.worker))
        #expect(old.fullAccess && old.trustsWeb)
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        try scene.model.setDestination(nil, for: scene.worker)
        scene.model.updateAgent(old)
        #expect(scene.model.agent(scene.worker)?.fullAccess == false)
        #expect(scene.model.agent(scene.worker)?.trustsWeb == false)

        // The person turning it on again, from the teammate as it is now, still works.
        var now = try #require(scene.model.agent(scene.worker))
        now.fullAccess = true
        scene.model.updateAgent(now)
        #expect(scene.model.agent(scene.worker)?.fullAccess == true)
    }

    @Test func anOldEditorCannotRestoreABrainThatRequiresFullAccess() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let current = try #require(scene.model.agent(scene.worker))
        var locked = current
        locked.providerID = LocalBrain.claudeCode.providerID
        locked.model = "claude"
        scene.model.updateAgent(locked)
        var editor = try #require(scene.model.agent(scene.worker))
        #expect(editor.fullAccess && editor.trustsWeb)

        scene.model.selectBrain(for: scene.worker, providerID: current.providerID, model: current.model)
        editor.name = "Renamed"
        scene.model.updateAgent(editor)
        let saved = try #require(scene.model.agent(scene.worker))
        #expect(saved.name == "Renamed")
        #expect(saved.providerID == current.providerID)
        #expect(saved.model == current.model)
        #expect(!saved.fullAccess && !saved.trustsWeb)
    }

    /// Without moving at all: turned off by hand while an editor was open.
    @Test func anOldCopyMayTakeAccessAwayButNotGiveIt() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let old = try #require(scene.model.agent(scene.worker))
        var off = old
        off.fullAccess = false
        scene.model.updateAgent(off)
        scene.model.updateAgent(old)
        #expect(scene.model.agent(scene.worker)?.fullAccess == false)

        var less = old
        less.trustsWeb = false
        scene.model.updateAgent(less)
        #expect(scene.model.agent(scene.worker)?.trustsWeb == false)
    }
}
