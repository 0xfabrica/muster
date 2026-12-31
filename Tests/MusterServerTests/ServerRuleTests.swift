import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import MusterCore
import Testing

@MainActor
@Suite("What a server refuses", .serialized)
struct ServerRefusalTests {
    @Test func itRunsNothingOnItself() async throws {
        let scene = try await ServerScene([[call("run_command", #"{"command":"id"}"#)], [.text("OK")]])
        defer { scene.end() }
        // As if a file or a mistake had put a teammate on the server itself, with everything allowed.
        scene.model.state.agents[0].destination = .local
        scene.model.state.agents[0].fullAccess = true
        #expect(scene.model.destinationProblem(of: scene.ada) == .nowhereHere)
        guard case .failure = await scene.send("Go") else { Issue.record("It took it"); return }
        scene.model.send("Go", to: scene.ada)
        await scene.model.waitForReply(scene.ada)
        #expect(scene.brain.requests.isEmpty)
        #expect(throws: DestinationError.nowhereHere) {
            try scene.model.executor(at: .local, in: Workspace(root: scene.base), for: scene.model.agents[0])
        }
    }

    /// Everything the engine knows on a Mac, by name. Only what acts in the workspace is offered, and
    /// naming another gets nothing done.
    @Test func onlyTheWorkspacesToolsAreThere() async throws {
        let others = ["read_web", "remember", "ask_teammate", "schedule_routine", "come_back_later", "look_at_app", "make_image", "daytona_computer",
                      "post_in_room", "draft_email", "calendar_events", "fill_login", "use_skill", "tool_search", "voice_note"]
        let scene = try await ServerScene(others.enumerated().map { [call($1, "{}", id: "c\($0)")] } + [[.text("None of them.")]])
        defer { scene.end() }
        await scene.send("Try them all")
        #expect(await scene.ended() == .done)
        #expect(Set(scene.brain.requests[0].tools) == DestinationPolicy.remoteTools.union(DestinationPolicy.serverTools))
        #expect(scene.model.messages(for: scene.ada).allSatisfy { $0.activity == nil }, "Not even a card")
        #expect(scene.workspace.operations.allSatisfy { $0 == "hello" })
    }

    @Test func onlyReadsGoWithoutACardAndOnlyWhenItsOwnerSaidSo() async throws {
        for reads in [nil, .ask, .free] as [ServerConfiguration.Teammate.Reads?] {
            let scene = try await ServerScene([
                [call("read_file", #"{"path":"a.txt"}"#)], [call("write_file", #"{"path":"new.txt","content":"x"}"#)], [.text("OK")],
            ], reads: reads)
            defer { scene.end() }
            scene.workspace["a.txt"] = "a"
            await scene.send("Go")
            if reads != .free {
                let card = try await scene.waiting()
                #expect(scene.card(card)?.kind == .read && !scene.workspace.operations.contains("read"))
                #expect(await scene.answer(card, true) == taken)
                await eventually { scene.model.pendingApproval(of: scene.ada).map { $0.id != card } == true }
            }
            let card = try await scene.waiting()
            #expect(scene.card(card)?.kind == .write && scene.workspace["new.txt"] == nil)
            #expect(await scene.answer(card, false) == taken)
            #expect(await scene.ended() == .done)
            #expect(scene.workspace["new.txt"] == nil)
        }
    }

    @Test func twoServersDoNotShareTheirData() async throws {
        let scene = try await ServerScene()
        defer { scene.end() }
        var same = scene.configuration
        same.control += "2"
        let other = MusterServer(same, log: ServerLog { _ in }, outside: .init())
        await #expect(throws: ServerProblem("Another Muster Server is already running on this data.")) { try await other.start() }
        #expect(throws: (any Error).self) { try MusterServer.restore("/nowhere", with: same) }
    }

    @Test func aStateThatIsNotItsOwnIsLeftAlone() async throws {
        let scene = try await ServerScene(starting: false)
        defer { scene.end() }
        try FileManager.default.createDirectory(at: scene.state.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mac = try JSONEncoder().encode(AppState.initial())
        for (data, why) in [
            (mac, "Mac"), (Data(#"{"server":{"schema":99}}"#.utf8), "newer"), (Data("{".utf8), "cannot be read"),
            (Data(#"{"server":{"schema":1}}"#.utf8), "cannot be read"),
        ] {
            try data.write(to: scene.state)
            do {
                try await scene.server.start()
                Issue.record("It opened: \(why)")
            } catch { #expect(error.localizedDescription.contains(why), "\(error.localizedDescription)") }
            #expect(try Data(contentsOf: scene.state) == data)
        }
    }

    @Test func aConfigurationThatMakesNoSenseIsRefused() async throws {
        let scene = try await ServerScene(starting: false)
        defer { scene.end() }
        try scene.configuration.check()
        let changes: [(String, (inout ServerConfiguration) -> Void)] = [
            ("https", { $0.provider.url = URL(string: "http://model.example.com")! }),
            ("two teammates", { $0.teammates.append(.init(id: UUID(), name: "Bo", workspace: $0.workspaces[0].id)) }),
            ("not here", { $0.teammates[0].workspace = UUID() }),
            ("same id", { $0.workspaces.append($0.workspaces[0]) }),
            ("folder", { $0.workspaces[0].root = "/a/../b" }),
            ("whole paths", { $0.data = "data" }),
            ("owner", { $0.owner = " " }),
        ]
        for (why, change) in changes {
            var wrong = scene.configuration
            change(&wrong)
            #expect(throws: (any Error).self, "\(why)") { try wrong.check() }
            do { try wrong.check() } catch { #expect(error.localizedDescription.contains(why), "\(error.localizedDescription)") }
        }
        let file = scene.base.appendingPathComponent("c.json").path
        try Data(#"{"owner":"M","data":"/d","control":"/c"}"#.utf8).write(to: URL(fileURLWithPath: file))
        #expect(throws: ServerProblem("\(file) does not say `provider`.")) { try ServerConfiguration.read(file) }
    }

    @Test func aWorkspaceInAnotherFolderIsAnotherPlace() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Build")
        let card = try await first.waiting()
        let scene = try await first.killed(starting: false) { $0.workspaces[0].root = "/elsewhere" }
        defer { scene.end() }
        try await scene.server.start()
        #expect(await scene.answer(card, true) != taken)
        #expect(scene.workspace.commands.isEmpty)
    }
}

@MainActor
@Suite("What a server keeps to itself", .serialized)
struct ServerSecretTests {
    @Test func theKeyIsNowhereButWithTheProvider() async throws {
        let scene = try await ServerScene([[call("read_file", #"{"path":"a.txt"}"#)], [command("env")], [.text("OK")]], reads: .free)
        defer { scene.end() }
        scene.workspace["a.txt"] = "a"
        await scene.send("Go")
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        #expect(await scene.ended() == .done)
        // A provider that quotes the key in its error.
        scene.brain.failure = ServerProblem("Bad key \(ServerScene.key)")
        scene.brain.add([[]])
        await scene.send("Again")
        #expect(await scene.ended() == .failed)
        _ = await scene.ask("backup") { $0.path = scene.base.appendingPathComponent("copy").path }

        let key = ServerScene.key
        #expect(!scene.workspace.requests.joined().contains(key))
        #expect(!scene.lines.all.joined().contains(key))
        for file in try FileManager.default.subpathsOfDirectory(atPath: scene.base.path) where file != "key" && file != "s" {
            guard let data = FileManager.default.contents(atPath: scene.base.appendingPathComponent(file).path) else { continue }
            #expect(!String(decoding: data, as: UTF8.self).contains(key), "\(file)")
        }
        for op in ["health", "teammates", "events"] { #expect(!"\(await scene.ask(op))".contains(key)) }
        #expect(!"\(await scene.ask("messages") { $0.teammate = "Ada" })".contains(key))
    }

    @Test func itsLogSaysWhatHappenedAndNotWhatWasSaid() async throws {
        let scene = try await ServerScene([[command("make secret-thing")], [.text("private words")]])
        defer { scene.end() }
        await scene.send("A question nobody else should read")
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        #expect(await scene.ended() == .done)
        await eventually { scene.lines.all.contains { $0.contains(#""status":"done""#) } }
        let log = scene.lines.all.joined(separator: "\n")
        #expect(log.contains(#""event":"started""#))
        for said in ["question", "secret-thing", "private words", "Marta"] { #expect(!log.contains(said)) }
        for line in scene.lines.all { #expect((try? JSONDecoder().decode([String: String].self, from: Data(line.utf8))) != nil) }
    }

    @Test func aKeyOthersCanReadIsNotUsed() async throws {
        let scene = try await ServerScene(starting: false)
        defer { scene.end() }
        let key = scene.configuration.provider.keyFile
        for mode in [0o444, 0o640, 0o604] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: key)
            await #expect(throws: (any Error).self) { try await scene.server.start() }
        }
        #expect(!FileManager.default.fileExists(atPath: scene.state.path), "It started nothing")
        #expect(throws: ServerProblem.self) { try FileSecretStore(files: [:]).setSecret("x", for: "y") }
    }

    @Test func onlyItsOwnUserCanOpenWhatItKeeps() async throws {
        let scene = try await ServerScene([[.text("Hi")]])
        defer { scene.end() }
        await scene.send("Hi")
        #expect(await scene.ended() == .done)
        func mode(_ path: String) throws -> Int { try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) }
        #expect(try mode(scene.state.path) == 0o600)
        #expect(try mode(scene.configuration.data) == 0o700)
        #expect(try mode(scene.configuration.control) & 0o077 == 0)
    }
}

@MainActor
@Suite("Copies, and putting one back", .serialized)
struct ServerCopyTests {
    /// Outside the server's folder, as a copy should be.
    private func copy(_ scene: ServerScene) async -> String {
        let path = "/tmp/mcopy-\(UUID().uuidString.prefix(8))"
        #expect(await scene.ask("backup") { $0.path = path } == .success(.string(path)))
        return path
    }

    @Test func aCopyBringsBackWhatWasSaidAndStartsNothing() async throws {
        let old = try await ServerScene([[.text("Hello.")], [command("deploy")]])
        await old.send("Hi")
        #expect(await old.ended() == .done)
        _ = await old.ask("routine-add") { ($0.teammate, $0.title, $0.text, $0.schedule) = ("Ada", "Sweep", "Look around", .every(minutes: 5)) }
        await old.send("Deploy")
        let card = try await old.waiting()
        let copy = await copy(old)
        defer { try? FileManager.default.removeItem(atPath: copy) }
        // The server it was copied from goes on, and does it.
        #expect(await old.answer(card, true) == taken)
        await eventually { old.workspace.commands == ["deploy"] }
        let oldID = try #require(old.model.rest.server?.id)

        let scene = try await old.killed(starting: false)
        defer { scene.end() }
        let before = try Data(contentsOf: scene.state)
        let kept = try #require(try MusterServer.restore(copy, with: scene.configuration))
        #expect(try Data(contentsOf: URL(fileURLWithPath: kept)) == before, "What was there is kept")
        try await scene.start()
        scene.clock.pass(3_600)
        try await Task.sleep(for: .milliseconds(150))

        #expect(scene.said.contains("Hello."))
        #expect(scene.model.rest.server?.isHeld == true && scene.model.rest.server?.id != oldID)
        #expect(await scene.answer(card, true) == already("failed"), "A card from before is not answered twice")
        #expect(scene.workspace.commands == ["deploy"])
        #expect(scene.model.rest.routines.count == 1 && scene.model.rest.routines.allSatisfy { !$0.enabled })
        #expect(scene.run?.status == .stopped)
        guard case .failure = await scene.send("Go") else { Issue.record("It is held"); return }
        guard case let .success(.object(events)) = await scene.ask("events", { $0.after = 400 }) else { Issue.record("No events"); return }
        #expect(events["gap"] == .bool(true), "Whoever followed the old one reads everything again")

        _ = await scene.ask("resume")
        scene.brain.add([[.text("Here again.")]])
        await scene.send("Hi")
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["deploy"])
    }

    @Test func aDamagedCopyChangesNothing() async throws {
        let old = try await ServerScene([[.text("Hello.")]])
        await old.send("Hi")
        #expect(await old.ended() == .done)
        let copy = await copy(old)
        defer { try? FileManager.default.removeItem(atPath: copy) }
        guard case .failure = await old.ask("backup", { $0.path = copy }) else { Issue.record("It wrote over a copy"); return }
        #expect(throws: (any Error).self, "It runs") { try MusterServer.restore(copy, with: old.configuration) }
        let scene = try await old.killed(starting: false)
        defer { scene.end() }
        let before = try Data(contentsOf: scene.state)
        let whole = try Data(contentsOf: URL(fileURLWithPath: copy))
        var bytes = whole
        bytes[bytes.count / 2] ^= 1
        for bad in [bytes, whole.prefix(whole.count / 2), Data("{}".utf8), Data()] {
            try Data(bad).write(to: URL(fileURLWithPath: copy))
            #expect(throws: (any Error).self) { try MusterServer.restore(copy, with: scene.configuration) }
            #expect(try Data(contentsOf: scene.state) == before)
        }
    }

    /// A step that had left when the copy was made. Nobody can say here how it ended.
    @Test func aCopyDoesNotPretendToKnowHowAStepEnded() async throws {
        var state = AppState(providers: [], agents: [Agent(name: "Ada", providerID: UUID(), model: "m")])
        let place = try RemoteWorkspace(name: "Box", root: "/workspace").destination
        var activity = Activity(kind: .command, subject: "pay", status: .running)
        activity.remote = RemoteStep(
            id: UUID(), destination: place, name: "Box", server: nil, fingerprint: nil, boot: nil, expiresAt: .now, subject: "pay", preview: nil, fate: .sent
        )
        state.server = ServerRecord()
        state.updateConversation(for: state.agents[0].id) { $0.messages = [ChatMessage(role: .assistant, content: "", activity: activity)] }
        let held = ServerFile.held(state, at: .now)
        let card = try #require(held.conversations[0].messages[0].activity)
        #expect(card.status == .failed && card.remote?.fate == .unknown && card.output?.contains("may have run") == true)
    }
}

@MainActor
@Suite("Routines have one place that runs them", .serialized)
struct ServerRoutineTests {
    private func add(_ scene: ServerScene, dryRun: Bool? = false) async throws -> UUID {
        guard case let .success(.object(routine)) = await scene.ask("routine-add", {
            ($0.teammate, $0.title, $0.text, $0.schedule, $0.dryRun) = ("Ada", "Sweep", "Look around", .every(minutes: 5), dryRun)
        }) else { throw ServerProblem("Not added") }
        return try #require(routine["id"]?.stringValue.flatMap(UUID.init))
    }

    @Test func itRunsWhenItIsDueAndOnceForAllThatWasMissed() async throws {
        let first = try await ServerScene([[.text("All well.")], [.text("Still well.")]])
        _ = try await add(first)
        first.clock.pass(5 * 60 + 1)
        await eventually { first.said == ["All well."] && first.run?.status == .done }
        // Down for a day: it runs once, not 288 times.
        first.clock.pass(86_400)
        let scene = try await first.killed()
        defer { scene.end() }
        await eventually { scene.said.last == "Still well." }
        #expect(await scene.ended() == .done)
        try await Task.sleep(for: .milliseconds(100))
        #expect(scene.brain.requests.count <= 3)
        #expect(scene.model.rest.server?.runs.last?.routineID != nil)
    }

    /// The same routine in a Mac's file and in a server's: each runs only its own.
    @Test func aMacAndAServerNeverBothRunIt() async throws {
        let scene = try await ServerScene([])
        defer { scene.end() }
        let id = try await add(scene)
        var routine = try #require(scene.model.rest.routines.first { $0.id == id })
        #expect(scene.model.runsHere(routine))
        routine.nextRun = .distantPast

        let folder = scene.base.appendingPathComponent("mac")
        let store = StateStore(fileURL: folder.appendingPathComponent("state.json"))
        var state = AppState(providers: scene.model.rest.providers, agents: scene.model.rest.agents)
        state.routines = [routine]
        try store.save(state)
        let mac = AppModel(host: .mac, store: store, secrets: FileSecretStore(files: [:]), makeProvider: { _, _ in Brain.Link(scene.brain) })
        #expect(mac.runDueRoutines().isEmpty)
        mac.runRoutineNow(id)
        #expect(!mac.isStreaming(scene.ada))

        // And one with no owner is a Mac's.
        scene.model.state.routines = [Routine(agentID: scene.ada, title: "Mac's", instructions: "x", schedule: .every(hours: 1), nextRun: .distantPast)]
        #expect(scene.model.runDueRoutines().isEmpty)
        #expect(mac.runsHere(scene.model.rest.routines[0]))
    }

    /// A rehearsal that is cut off goes on as a rehearsal.
    @Test func aRehearsalStaysOneAfterARestart() async throws {
        let first = try await ServerScene([[call("read_file", #"{"path":"a.txt"}"#)]])
        first.workspace["a.txt"] = "a"
        _ = try await add(first, dryRun: true)
        first.clock.pass(5 * 60 + 1)
        _ = try await first.waiting()
        #expect(Set(first.brain.requests[0].tools) == DestinationPolicy.remoteReads)
        let scene = try await first.killed()
        defer { scene.end() }
        #expect(scene.run?.dryRun == true)
        scene.brain.add([[command("rm -rf /")], [.text("I would have cleaned up.")]])
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        #expect(await scene.ended() == .done)
        #expect(Set(scene.brain.requests.last?.tools ?? []) == DestinationPolicy.remoteReads)
        #expect(scene.workspace.commands.isEmpty)
        // The next one is not a rehearsal of anything.
        scene.brain.add([[.text("Hi")]])
        await scene.send("Hi")
        #expect(await scene.ended() == .done)
        let offered = Set(try #require(scene.brain.requests.last).tools)
        #expect(offered.isSuperset(of: DestinationPolicy.remoteTools))
    }

    @Test func aCardHoldsItsTeammatesRoutinesToo() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Build")
        _ = try await first.waiting()
        _ = try await add(first)
        first.clock.pass(3_600)
        let scene = try await first.killed()
        defer { scene.end() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(scene.brain.requests.count == 1, "It waits for the card")
        #expect(scene.model.pendingApproval(of: scene.ada) != nil)
    }
}

@MainActor
@Suite("What changed, in order", .serialized)
struct JournalTests {
    @Test func aClientThatFollowsMissesNothingAndIsToldWhenItDid() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Build")
        let card = try await first.waiting()
        let seen = try #require(first.model.rest.server?.journal.events)
        #expect(seen.map(\.seq) == Array(1...seen.count))
        #expect(seen.contains { $0.kind == .card && $0.subject == card && $0.status == "waiting" })

        let scene = try await first.killed()
        defer { scene.end() }
        scene.brain.add([[.text("Built.")]])
        #expect(await scene.answer(card, true) == taken)
        #expect(await scene.ended() == .done)
        let (after, gap) = try #require(scene.model.rest.server?.journal.after(seen.last!.seq))
        #expect(!gap && after.first?.seq == seen.last!.seq + 1)
        #expect(after.map(\.seq) == Array((seen.last!.seq + 1)..<(seen.last!.seq + 1 + after.count)))
        let statuses = after.filter { $0.subject == card }.compactMap(\.status)
        #expect(statuses.last == "done" && !statuses.contains("waiting"))
        #expect(after.contains { $0.kind == .run && $0.status == "done" })
        #expect(after.contains { $0.kind == .server && $0.status == "started" })
        // It says which and how, and nothing of what was said.
        #expect(!String(decoding: try JSONEncoder().encode(seen + after), as: UTF8.self).contains("Build"))
    }

    @Test func itKeepsAsMuchAsItSaysAndTellsOfTheRest() {
        var journal = Journal()
        for number in 0..<(Journal.kept + 10) { journal.record(.message, status: "\(number)", at: .now) }
        #expect(journal.events.count == Journal.kept && journal.next == Journal.kept + 11)
        #expect(journal.after(0).gap && journal.after(5).gap)
        #expect(!journal.after(10).gap && journal.after(10).events.first?.seq == 11)
        #expect(journal.after(Journal.kept + 10).events.isEmpty && !journal.after(Journal.kept + 10).gap)
        #expect(journal.after(Journal.kept + 11).gap, "A cursor from the future is from another journal")
    }
}

@Suite("Files and sockets of the server")
struct ServerPartsTests {
    @Test func theHashIsTheOneEveryoneElseMakes() {
        func hex(_ data: Data) -> String { PortableSHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        #expect(hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        #expect(hex(Data(repeating: 0x61, count: 1_000_000)) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        // Every length around the edges of a block, the same as the system's own where there is one.
        for count in 0..<200 {
            let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7) })
            #expect(hex(data) == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
    }

    @Test func aFileIsTheOldOneOrTheNewOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a")
        try DurableFile.write(Data("one".utf8), to: file)
        // What a write that was cut off left behind is no obstacle.
        try Data("half".utf8).write(to: URL(fileURLWithPath: file.path + ".new"))
        try DurableFile.write(Data("two".utf8), to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "two")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a"])
        #expect(throws: (any Error).self) { try DurableFile.write(Data(), to: folder.appendingPathComponent("no/a")) }
    }

    @Test func aWorkspaceThatHangsUpOrSaysTooMuchIsNoAnswer() async throws {
        let path = "/tmp/msock-\(UUID().uuidString.prefix(8))"
        defer { unlink(path) }
        await #expect(throws: RemoteError.unreachable) { try await SocketTransport(path: path).exchange(Data("x".utf8), timeout: 2) }
        let listener = try UnixSocket.listen(at: path)
        defer { close(listener) }
        for (reply, expected) in [
            (Data(), RemoteError.dropped), (Data([0, 0, 0, 9, 1, 2]), .dropped), (Data([0x7f, 0xff, 0xff, 0xff]), .badAnswer),
        ] {
            Thread.detachNewThread {
                let one = accept(listener, nil, nil)
                _ = try? UnixSocket.receive(on: one, atMost: 100, until: Date().addingTimeInterval(2))
                _ = reply.withUnsafeBytes { write(one, $0.baseAddress, reply.count) }
                close(one)
            }
            await #expect(throws: expected) { try await SocketTransport(path: path).exchange(Data("x".utf8), timeout: 3) }
        }
        // It says nothing: the time runs out, and stopping does not wait for it.
        await #expect(throws: RemoteError.timedOut) { try await SocketTransport(path: path).exchange(Data("x".utf8), timeout: 0.1) }
        let asking = Task { try await SocketTransport(path: path).exchange(Data("x".utf8), timeout: 60) }
        try await Task.sleep(for: .milliseconds(50))
        asking.cancel()
        let started = Date()
        await #expect(throws: CancellationError.self) { try await asking.value }
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(throws: (any Error).self, "It does not take away what is not a socket") {
            try Data().write(to: URL(fileURLWithPath: path + "f"))
            defer { unlink(path + "f") }
            _ = try UnixSocket.listen(at: path + "f")
        }
    }
}
