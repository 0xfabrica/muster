import Foundation
@testable import MusterCore
import Testing

/// Waits for something the harness does asynchronously, without fixed sleeps. Fails if it never
/// happens: giving up in silence hid three checks for a state the app never reaches.
@MainActor
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<1_000 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition(), "Still false after 1,000 waits", sourceLocation: sourceLocation)
}

extension AppModel {
    /// For suites about the rare tools themselves: offered whole, as if loaded (ADR 0040).
    func offeringEveryTool() -> AppModel {
        offersEveryTool = true
        return self
    }
}

func call(_ name: String, _ arguments: String, id: String = "call_1") -> StreamEvent {
    .toolCall(ToolCall(id: id, name: name, arguments: arguments))
}

@Suite("Workspace")
struct WorkspaceTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ws-\(UUID().uuidString)")

    @Test func writeReadAndList() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let space = Workspace(root: root)
        try space.prepare()
        #expect(try space.write("notes/offsite.md", "# Offsite\n") == 10)
        #expect(try space.read("notes/offsite.md") == "# Offsite\n")
        #expect(try space.read("/notes/offsite.md") == "# Offsite\n")
        #expect(try space.list() == "notes/")
        #expect(try space.list("notes") == "offsite.md  (10 bytes)")
    }

    @Test func nothingOutsideTheFolder() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let space = Workspace(root: root)
        try space.prepare()
        #expect(throws: WorkspaceError.outside("../escape.txt")) { try space.write("../escape.txt", "x") }
        #expect(throws: WorkspaceError.outside("a/../../escape.txt")) { try space.resolve("a/../../escape.txt") }
        #expect(!FileManager.default.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("escape.txt").path))

        // A symlink inside that points out does not open a door.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("door"), withDestinationURL: FileManager.default.temporaryDirectory
        )
        #expect(throws: WorkspaceError.outside("door/x.txt")) { try space.write("door/x.txt", "x") }
    }
}

@Suite("Editing and searching")
struct EditSearchTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ws-\(UUID().uuidString)")

    @Test func anEditLandsOnlyWhereItIsUnique() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let space = Workspace(root: root)
        try space.prepare()
        try space.write("app.swift", "let a = 1\nlet b = 1\n")

        #expect(throws: WorkspaceError.ambiguous("app.swift", 2)) { try space.edit("app.swift", replacing: "= 1", with: "= 2") }
        #expect(throws: WorkspaceError.noMatch("app.swift")) { try space.edit("app.swift", replacing: "let c", with: "x") }
        #expect(try space.read("app.swift") == "let a = 1\nlet b = 1\n")

        let one = try space.edit("app.swift", replacing: "let b = 1", with: "let b = 2")
        #expect(one.places == 1)
        #expect(one.diff == "Line 2\n- let b = 1\n+ let b = 2")
        #expect(one.summary == "Edited at line 2.")
        #expect(try space.edit("app.swift", replacing: "let", with: "var", everywhere: true).places == 2)
        #expect(try space.read("app.swift") == "var a = 1\nvar b = 2\n")
    }

    @Test func searchFindsLinesAndSkipsGeneratedFolders() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let space = Workspace(root: root)
        try space.prepare()
        try space.write("Sources/Main.swift", "import Foundation\nfunc greet() {}\n")
        try space.write("node_modules/lib/index.js", "function greet() {}\n")
        // Written by git, not by a teammate: file tools may not write inside .git.
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "greet\n".write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)

        #expect(try space.search("func gre+t") == "Sources/Main.swift:2: func greet() {}")
        #expect(try space.search("GREET(") == "Sources/Main.swift:2: func greet() {}")  // not a valid regex: plain text
        #expect(try space.search("greet", in: "node_modules") == "node_modules/lib/index.js:1: function greet() {}")
        #expect(try space.search("nowhere") == "No matches.")
    }

    @Test func aDiffShowsWholeLinesAndSkipsTheOnesThatStayed() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let space = Workspace(root: root)
        try space.prepare()
        try space.write("Price.swift", "struct Price {\n    let amount = 10\n}\n")

        // The model sends part of a line; the card shows the whole line, and the shared first line stays out.
        let edit = try space.edit(
            "Price.swift",
            replacing: "struct Price {\n    let amount = 10",
            with: "struct Price {\n    let amount = 12\n    let vat = 0.21"
        )
        #expect(edit.line == 2)
        #expect(edit.removed == ["    let amount = 10"])
        #expect(edit.added == ["    let amount = 12", "    let vat = 0.21"])
    }

    @Test func nothingInsideGitCanBeWritten() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let space = Workspace(root: root)
        try space.prepare()
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git/hooks"), withIntermediateDirectories: true)
        try "[core]\n".write(to: root.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        #expect(throws: WorkspaceError.protected(".git/hooks/pre-commit")) { try space.write(".git/hooks/pre-commit", "curl evil") }
        #expect(throws: WorkspaceError.protected("src/../.git/config")) {
            try space.edit("src/../.git/config", replacing: "[core]", with: "[core]\n\tfsmonitor = evil")
        }
        #expect(throws: WorkspaceError.protected(".GIT/config")) { try space.write(".GIT/config", "x") }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".git/hooks/pre-commit").path))
        // Reading stays allowed, and a file merely named like git is fine.
        #expect(try space.read(".git/config") == "[core]\n")
        #expect(try space.write("docs/.gitignore", "build/\n") == 7)
    }
}

@MainActor
@Suite("Projects", .serialized)
struct ProjectTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aTeammateWorksInsideTheProjectAndOnlyThere() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = directory.appendingPathComponent("shop", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "let price = 10\n".write(to: project.appendingPathComponent("Price.swift"), atomically: true, encoding: .utf8)

        let provider = ScriptedProvider([
            [call("search_files", #"{"pattern":"price"}"#)],
            [call("edit_file", #"{"path":"Price.swift","old_text":"= 10","new_text":"= 12"}"#, id: "call_2")],
            [call("write_file", #"{"path":"../outside.txt","content":"x"}"#, id: "call_3")],
            [.text("Raised the price to 12.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)
        model.setProject(project, for: agent.id)
        #expect(model.agent(agent.id)?.project == project.resolvingSymlinksInPath().path)

        model.send("raise the price to 12", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(try String(contentsOf: project.appendingPathComponent("Price.swift"), encoding: .utf8) == "let price = 12\n")
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("outside.txt").path))
        let kinds = model.messages(for: agent.id).compactMap(\.activity).map(\.kind)
        #expect(kinds == [.search, .edit, .write])
        let turns = provider.received[1].turns
        #expect(turns.last?.content == "Price.swift:1: let price = 10")
        // The prompt names the project and says it is a git repository.
        let prompt = try #require(provider.received.first?.turns.first { $0.role == .system }?.content)
        #expect(prompt.contains("project shop"))
        #expect(prompt.contains("git repository"))

        // Back to its own folder: the project is untouched and no longer the workspace.
        model.setProject(nil, for: agent.id)
        #expect(model.workspace(for: agent.id).root.lastPathComponent == agent.id.uuidString)
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("Price.swift").path))
    }

    @Test func gitIsReadWithoutAskingAndOnlyOfferedInARepository() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = directory.appendingPathComponent("shop", isDirectory: true)
        try makeRepository(at: project)
        let provider = ScriptedProvider([
            [call("read_git", #"{"show":"diff","path":"Price.swift"}"#)],
            [.text("You raised the price from 10 to 12.")],
            [.text("Nothing to read here.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)
        model.setProject(project, for: agent.id)

        model.send("what did I change?", to: agent.id)
        await model.waitForReply(agent.id)

        let card = try #require(model.messages(for: agent.id).compactMap(\.activity).first)
        #expect(card.kind == .git)
        #expect(card.status == .done)
        #expect(provider.received[1].turns.last?.content?.contains("+let price = 12") == true)
        #expect(provider.received[0].tools.map(\.name).contains("read_git"))

        // In its own folder there is no repository, so no git tool.
        model.setProject(nil, for: agent.id)
        model.send("and now?", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received[2].tools.map(\.name).contains("read_git") == false)
    }
}

@Suite("Commands", .serialized)
struct CommandTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cmd-\(UUID().uuidString)")

    @Test(.needsAMac) func runsInTheWorkspace() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Workspace(root: root).prepare()
        let result = await CommandRunner.run("echo hola > hi.txt && cat hi.txt && pwd", in: root, sandboxed: CommandRunner.sandboxIsAvailable)
        #expect(result.exitCode == 0)
        #expect(result.output.hasPrefix("hola\n"))
        #expect(result.output.contains(root.lastPathComponent))
    }

    @Test func cannotWriteOutsideTheWorkspace() async throws {
        // Only a process that can apply Muster's profile proves the fence; when the suite already
        // runs inside another sandbox, or `sandbox-exec` is gone, there is nothing to assert here.
        guard CommandRunner.sandboxIsAvailable else { return }
        defer { try? FileManager.default.removeItem(at: root) }
        try Workspace(root: root).prepare()
        let outside = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("muster-escape-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: outside) }

        let result = await CommandRunner.run("echo nope > '\(outside.path)'", in: root, sandboxed: CommandRunner.sandboxIsAvailable)
        #expect(result.exitCode != 0)
        #expect(result.output.localizedCaseInsensitiveContains("not permitted"))
        #expect(!FileManager.default.fileExists(atPath: outside.path))
    }

    @Test(.needsAMac) func stopsWhenItTakesTooLong() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Workspace(root: root).prepare()
        let result = await CommandRunner.run("sleep 5", in: root, timeout: 0.3, sandboxed: CommandRunner.sandboxIsAvailable)
        #expect(result.timedOut)
        #expect(result.summary.contains("[timed out after"))
    }

    @Test(.needsAMac) func aCommandRunsWhenNoSandboxCanBeApplied() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Workspace(root: root).prepare()
        // What a nested Muster does: `sandbox-exec` refuses to open a profile inside another one,
        // so the runner drops its own wrapper and the outer sandbox is the fence.
        let result = await CommandRunner.execute(
            ["/bin/zsh", "-c", "echo hola > hi.txt && cat hi.txt"],
            in: root, timeout: 30, sandboxed: false
        )
        #expect(result.exitCode == 0)
        #expect(result.output.hasPrefix("hola\n"))
        #expect(try Workspace(root: root).read("hi.txt") == "hola\n")
    }

    @Test func htmlBecomesText() {
        let html = """
        <html><head><style>p{}</style><script>alert(1)</script></head>
        <body><h1>Villa Olivar</h1><p>Sleeps 14 &amp; has a pool.</p></body></html>
        """
        #expect(WebReader.plainText(fromHTML: html) == "Villa Olivar\nSleeps 14 & has a pool.")
    }
}

@MainActor
@Suite("Tools in the harness", .serialized)
struct HarnessToolTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func model(_ provider: ScriptedProvider, web: @escaping WebReading = { _ in "page" }) -> AppModel {
        AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, readWeb: web)
    }

    @Test func filesNeedNoApproval() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("write_file", #"{"path":"plan.md","content":"villa"}"#)],
            [.text("Saved the plan.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)

        model.send("save the plan", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(try model.workspace(for: agent.id).read("plan.md") == "villa")
        let card = try #require(model.messages(for: agent.id).compactMap(\.activity).first)
        #expect(card.kind == .write)
        #expect(card.status == .done)
        #expect(provider.received.last?.turns.last == ChatTurn(role: .tool, content: "Saved 5 bytes.", toolCallID: "call_1"))
        #expect(provider.received.first?.tools.map(\.name).contains("run_command") == true)
    }

    @Test func readsInOneStepRunTogetherButNeverBeforeAWriteAheadOfThem() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [
                call("write_file", #"{"path":"a.md","content":"fresh"}"#, id: "w"),
                call("read_file", #"{"path":"a.md"}"#, id: "r1"),
                call("read_file", #"{"path":"b.md"}"#, id: "r2"),
                call("list_files", #"{}"#, id: "r3"),
            ],
            [.text("Read both.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)
        try model.workspace(for: agent.id).prepare()
        _ = try model.workspace(for: agent.id).write("b.md", "older")

        model.send("write a, then read a and b", to: agent.id)
        await model.waitForReply(agent.id)

        let results = (provider.received.last?.turns ?? []).filter { $0.role == .tool }
        #expect(results.map(\.toolCallID) == ["w", "r1", "r2", "r3"])
        #expect(results[1].content?.contains("fresh") == true)
        #expect(results[2].content?.contains("older") == true)
        let specs = AppModel.workspaceTools(for: agent)
        #expect(specs.first { $0.name == "read_file" }?.mayRunInParallel == true)
        #expect(specs.first { $0.name == "write_file" }?.mayRunInParallel == false)
    }

    @Test(.needsAMac) func commandsWaitForApproval() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"echo hola","reason":"to say hi"}"#)],
            [.text("It said hola.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)

        model.send("say hi", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }

        let waiting = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        #expect(waiting.activity?.status == .waiting)
        #expect(waiting.activity?.reason == "to say hi")
        #expect(provider.received.count == 1)

        model.resolveApproval(waiting.id, approve: true)
        await model.waitForReply(agent.id)

        let done = try #require(model.messages(for: agent.id).first { $0.id == waiting.id }?.activity)
        #expect(done.status == .done)
        #expect(done.output == "hola\n")
        #expect(!model.isWaitingForApproval(agent.id))
        #expect(model.messages(for: agent.id).last?.content == "It said hola.")
    }

    @Test func aDeniedCommandNeverRuns() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"touch ran.txt","reason":"test"}"#)],
            [.text("Okay, I won't.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)

        model.send("go", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let card = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(card.id, approve: false)
        await model.waitForReply(agent.id)

        #expect(model.messages(for: agent.id).first { $0.id == card.id }?.activity?.status == .denied)
        #expect(throws: WorkspaceError.self) { try model.workspace(for: agent.id).read("ran.txt") }
        #expect(provider.received.last?.turns.last?.content?.contains("said no") == true)
    }

    @Test func stoppingWhileWaitingAnswersNo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[call("run_command", #"{"command":"echo x","reason":"r"}"#)], [.text("never")]])
        let model = model(provider)
        let agent = try #require(model.agents.first)

        model.send("go", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        model.stop(agent.id)
        await model.waitForReply(agent.id)

        #expect(!model.isStreaming(agent.id))
        #expect(!model.isWaitingForApproval(agent.id))
        #expect(model.messages(for: agent.id).compactMap(\.activity).last?.status == .denied)
        #expect(provider.received.count == 1)
    }

    @Test func theWebAsksUnlessTrusted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fetched = Locked<[URL]>([])
        let script: () -> ScriptedProvider = {
            ScriptedProvider([[call("read_web", #"{"url":"https://example.com/villa","reason":"prices"}"#)], [.text("done")]])
        }
        let web: WebReading = { url in
            fetched.value.append(url)
            return "Villa Olivar: 2,600 €"
        }

        // Not trusted: waits for a yes.
        let cautious = model(script(), web: web)
        let agent = try #require(cautious.agents.first)
        cautious.send("check", to: agent.id)
        await eventually { cautious.isWaitingForApproval(agent.id) }
        #expect(fetched.value.isEmpty)
        let card = try #require(cautious.messages(for: agent.id).last { $0.activity != nil })
        cautious.resolveApproval(card.id, approve: true)
        await cautious.waitForReply(agent.id)
        #expect(fetched.value.count == 1)

        // Trusted: goes straight through.
        var trusted = agent
        trusted.trustsWeb = true
        cautious.updateAgent(trusted)
        cautious.flushSave()
        let provider = script()
        let quick = model(provider, web: web)
        quick.send("check again", to: agent.id)
        await quick.waitForReply(agent.id)
        #expect(fetched.value.count == 2)
        #expect(provider.received.last?.turns.last?.content == "Villa Olivar: 2,600 €")
    }

    @Test func approvalsLeftOpenAtQuitAreMarkedInterrupted() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        state.updateConversation(for: state.agents[0].id) {
            $0.messages.append(ChatMessage(role: .assistant, content: "", activity: Activity(
                kind: .command, subject: "ls", status: .waiting
            )))
        }
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let card = try #require(model.messages(for: state.agents[0].id).last?.activity)
        #expect(card.status == .failed)
        #expect(card.output == "Interrupted when Muster quit.")
    }

    @Test func aStepCutOffByQuittingIsCheckedBeforeItIsRepeated() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let agentID = state.agents[0].id
        state.updateConversation(for: agentID) {
            $0.messages.append(ChatMessage(role: .user, content: "deploy it"))
            $0.messages.append(ChatMessage(role: .assistant, content: "", activity: Activity(
                kind: .command, subject: "./deploy.sh", status: .running
            )))
            // Waiting for a yes, it never ran: nothing to check.
            $0.messages.append(ChatMessage(role: .assistant, content: "", activity: Activity(
                kind: .command, subject: "rm -rf build", status: .waiting
            )))
        }
        try store.save(state)
        let provider = ScriptedProvider([[.text("It went out at 18:02; nothing to redo.")], [.text("ok")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }

        model.send("did it go out?", to: agentID)
        await model.waitForReply(agentID)
        let notes = provider.received[0].turns.compactMap(\.content).filter { $0.hasPrefix("[Muster harness] Muster quit") }
        #expect(notes.count == 1)
        #expect(notes.first?.contains("command: ./deploy.sh") == true)
        #expect(notes.first?.contains("rm -rf build") == false)

        // Told once: the next answer starts clean, and so does the next launch.
        model.send("thanks", to: agentID)
        await model.waitForReply(agentID)
        #expect(!provider.received[1].turns.contains { ($0.content ?? "").hasPrefix("[Muster harness] Muster quit") })
        #expect(model.conversations.conversation(for: agentID).cutOff == nil)
    }

    @Test func activitiesReplayAsText() {
        let ran = Activity(kind: .command, subject: "ls", status: .done, output: "plan.md")
        let refused = Activity(kind: .web, subject: "https://x.test", status: .denied)
        #expect(ran.transcript == "[I ran `ls`. Result: plan.md]")
        #expect(refused.transcript == "[I asked to read https://x.test and was told no]")
    }
}
