import Foundation
@testable import MusterCore
import Testing

/// What became of a step reaches the teammate that asked for it, whatever happened to its card and however many times
/// the server starts again before a brain has heard it.
@MainActor
@Suite("A teammate hears what became of its steps", .serialized)
struct ReportTests {
    enum Card: String, CaseIterable { case shown, gone, outOfSight }

    /// A server killed while `asked` runs, and the file it left, with its card as `card` says.
    private func killed(during asked: StreamEvent, then rounds: [[StreamEvent]] = [[.text("Received.")]], card: Card = .gone) async throws -> ServerScene {
        let first = try await ServerScene([[asked]] + rounds)
        first.workspace.hold()
        await first.send("Do it")
        let id = try await first.waiting()
        #expect(await first.answer(id, true) == taken)
        await eventually { first.workspace.operations.contains { ["command", "write", "start"].contains($0) } }
        await eventually { (try? first.onDisk().server?.steps?.isEmpty) == false || first.model.sentSteps(of: first.ada).isEmpty }
        let scene = try await first.killed(starting: false)
        try change(scene, card, of: id)
        return scene
    }

    private func change(_ scene: ServerScene, _ card: Card, of id: UUID) throws {
        var state = try scene.onDisk()
        state.updateConversation(for: scene.ada) { conversation in
            if card == .gone { conversation.messages.removeAll { $0.id == id } }
            if card == .outOfSight {
                conversation.messages += (0..<(Conversation.window * 3)).map { ChatMessage(role: .user, content: "Later \($0)") }
            }
        }
        try ServerFile(folder: scene.configuration.data).store.save(state)
    }

    /// What the last request says a tool gave back, with the call it answers.
    private func results(_ scene: ServerScene) throws -> [(call: ToolCall, text: String)] {
        let turns = try #require(scene.brain.requests.last).turns
        let calls = turns.flatMap(\.toolCalls)
        return try turns.filter { $0.role == .tool }.map { turn in
            (try #require(calls.first { $0.id == turn.toolCallID }, "A result with no call"), turn.content ?? "")
        }
    }

    @Test(arguments: Card.allCases) func itIsToldAsAToolsResult(_ card: Card) async throws {
        let scene = try await killed(during: command("make"), card: card)
        defer { scene.end() }
        scene.workspace.release()
        try await scene.start()
        #expect(await scene.ended() == .done)
        let result = try #require(try results(scene).first)
        #expect(result.call.name == "run_command" && result.call.arguments.contains("make"))
        #expect(result.text.contains("ran make") && result.text.contains("[exit code: 0]") && result.text.contains("ran once"))
        #expect(scene.workspace.commands == ["make"])
        // Told, and the work over: it is not told again.
        #expect(scene.model.reports(of: scene.ada).isEmpty)
        scene.brain.add([[.text("Hi.")]])
        await scene.send("Hi")
        #expect(await scene.ended() == .done)
        #expect(try results(scene).isEmpty)
    }

    /// It is found out, the brain is asked and does not answer, and the server is killed. Three times.
    @Test(arguments: Card.allCases) func anotherRestartBeforeItIsHeardLosesNothing(_ card: Card) async throws {
        var scene = try await killed(during: command("make"), card: card)
        scene.workspace.release()
        scene.brain.isMute = true
        for time in 1...3 {
            try await scene.start()
            await eventually { scene.brain.requests.count == 1 + time }
            #expect(try results(scene).contains { $0.text.contains("ran make") })
            #expect(scene.model.reports(of: scene.ada).first?.isDelivered == false && scene.model.sentSteps(of: scene.ada).isEmpty)
            if time == 3 { scene.brain.isMute = false }
            scene = try await scene.killed(starting: false)
        }
        defer { scene.end() }
        try await scene.start()
        #expect(await scene.ended() == .done)
        #expect(try results(scene).contains { $0.text.contains("ran make") })
        #expect(scene.workspace.commands == ["make"])
    }

    /// It was heard, the work went on to another card, and the server started again there.
    @Test func whatWasHeardStaysUntilTheWorkIsOver() async throws {
        let first = try await killed(during: command("make"), then: [[command("ship")], [.text("Shipped.")]])
        first.workspace.release()
        try await first.start()
        let ship = try await first.waiting()
        await eventually { first.model.reports(of: first.ada).first?.isDelivered == true }
        try first.model.saveNow()
        let scene = try await first.killed()
        defer { scene.end() }
        #expect(await scene.answer(ship, true) == taken)
        #expect(await scene.ended() == .done)
        #expect(try results(scene).contains { $0.text.contains("ran make") })
        #expect(scene.workspace.commands == ["make", "ship"])
    }

    /// A step whose result was told at once, whose card is out of sight when the server starts again.
    @Test func aStepThatWasNeverInDoubtIsToldToo() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Do it")
        let card = try await first.waiting()
        // The brain answers no more after the result.
        first.brain.isMute = true
        #expect(await first.answer(card, true) == taken)
        await eventually { first.brain.requests.count == 2 }
        try first.model.saveNow()
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        try change(scene, .outOfSight, of: card)
        scene.brain.isMute = false
        scene.brain.add([[.text("Received.")]])
        try await scene.start()
        #expect(await scene.ended() == .done)
        #expect(try results(scene).contains { $0.text.contains("ran make") })
        #expect(scene.workspace.commands == ["make"])
    }

    @Test func howItEndedIsSaidAsItWas() async throws {
        // It went wrong.
        var scene = try await killed(during: command("make"))
        scene.workspace.end(with: 3, printing: "no such file\n")
        scene.workspace.release()
        try await scene.start()
        #expect(await scene.ended() == .done)
        var text = try #require(try results(scene).first?.text)
        #expect(text.contains("did not end well") && text.contains("no such file") && text.contains("[exit code: 3]"))
        scene.end()
        // The workspace would not.
        scene = try await killed(during: command("make"))
        scene.workspace.end(with: 0, refusing: "busy")
        scene.workspace.release()
        try await scene.start()
        #expect(await scene.ended() == .done)
        text = try #require(try results(scene).first?.text)
        #expect(text.contains("refused it. It did not run") && text.contains("It said busy."))
        scene.end()
        // A change to a file.
        scene = try await killed(during: call("write_file", #"{"path":"new.txt","content":"hello"}"#))
        scene.workspace.release()
        try await scene.start()
        #expect(await scene.ended() == .done)
        let write = try #require(try results(scene).first)
        #expect(write.call.name == "write_file" && write.call.arguments.contains("new.txt") && !write.call.arguments.contains("hello"))
        #expect(write.text.contains("it is done") && scene.workspace["new.txt"] == "hello")
        scene.end()
    }

    /// It was sent for and never got there.
    @Test func oneThatNeverArrivedIsSaidNotToHaveRun() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Do it")
        let card = try await first.waiting()
        let step = try #require(first.model.rest.pendingApprovals.first?.step), place = try #require(first.card(card)?.remote?.destination)
        first.model.state.pendingApprovals = []
        first.model.updateMessage(card, in: first.ada) {
            $0.activity?.status = .running
            $0.activity?.remote?.fate = .sent
        }
        first.model.noteSent(step, on: card, of: first.ada, in: place, boot: first.model.remoteSessions[first.workspace.id]?.boot)
        try first.model.saveNow()
        first.brain.add([[.text("Received.")]])
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        try change(scene, .gone, of: card)
        try await scene.start()
        #expect(await scene.ended() == .done)
        #expect(try #require(try results(scene).first?.text).contains("It did not run, and it will not."))
        #expect(scene.workspace.commands.isEmpty)
    }

    @Test func itsOutputIsShortenedAndHasNoKey() async throws {
        let scene = try await killed(during: command("env"))
        defer { scene.end() }
        scene.workspace.end(with: 0, printing: "KEY=\(ServerScene.key)\n" + String(repeating: "x", count: 300_000) + "\nthe end")
        scene.workspace.release()
        scene.brain.isMute = true
        try await scene.start()
        await eventually { scene.brain.requests.count == 2 }
        let text = try #require(try results(scene).first?.text)
        #expect(text.contains("KEY=[redacted]") && text.contains("the end") && text.count < 5_000)
        try scene.model.saveNow()
        #expect(try !String(contentsOf: scene.state, encoding: .utf8).contains(ServerScene.key))
    }

    /// How it ended can be known, and nothing says what it was: its teammate cannot be told, so its owner is.
    @Test func whatCannotBeExplainedWaitsForItsOwner() async throws {
        let scene = try await killed(during: command("make"))
        defer { scene.end() }
        var state = try scene.onDisk()
        state.server?.steps?[0].call = nil
        try ServerFile(folder: scene.configuration.data).store.save(state)
        scene.workspace.release()
        try await scene.start()
        #expect(await scene.ended() == .blocked)
        #expect(scene.brain.requests.count == 1 && scene.workspace.commands == ["make"])
    }

    /// The owner's no, and a server that starts again before the brain heard it, with the card out of sight.
    @Test func aNoIsNotForgottenEither() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Do it")
        let card = try await first.waiting()
        first.brain.isMute = true
        #expect(await first.answer(card, false) == taken)
        await eventually { first.brain.requests.count == 2 }
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        try change(scene, .gone, of: card)
        scene.brain.isMute = false
        scene.brain.add([[.text("I left it.")]])
        try await scene.start()
        #expect(await scene.ended() == .done)
        #expect(try #require(try results(scene).first?.text).contains("The owner said no. It did not run."))
        #expect(scene.workspace.commands.isEmpty)
    }

    /// Work that was stopped: how its last step ended is told with the next thing it is asked, after a restart too.
    @Test(arguments: [Card.shown, .gone]) func whatEndedAfterAStopIsToldWithTheNextMessage(_ shown: Card) async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Do it")
        first.workspace.hold()
        first.workspace.loseNextAnswer()
        let card = try await first.waiting()
        #expect(await first.answer(card, true) == taken)
        await eventually { first.workspace.commands.count == 1 }
        _ = await first.ask("stop") { $0.teammate = "Ada" }
        first.workspace.release()
        await eventually { first.model.reports(of: first.ada).count == 1 }
        try first.model.saveNow()
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        try change(scene, shown, of: card)
        try await scene.start()
        #expect(scene.run?.status == .stopped && scene.brain.requests.count == 1)
        scene.brain.add([[.text("It was built.")]])
        await scene.send("Where were we?")
        #expect(await scene.ended() == .done)
        // On its card or as a result: its card is there.
        #expect(try #require(scene.brain.requests.last).turns.contains { $0.content?.contains("ran make") == true })
    }

    /// That a job ended is news that was only in memory.
    @Test func theEndOfAJobIsToldAfterARestart() async throws {
        let first = try await ServerScene([[call("run_command", #"{"command":"make all","background":true}"#)], [.text("Started.")]])
        await first.send("Do it")
        #expect(await first.answer(try await first.waiting(), true) == taken)
        #expect(await first.ended() == .done)
        await eventually { first.model.rest.server?.jobs.last?.status == .running }
        first.workspace.write("built", ending: "exit")
        await eventually { first.model.rest.server?.jobs.last?.status == .done }
        let scene = try await first.killed()
        defer { scene.end() }
        func told() -> Int { scene.brain.requests.last?.turns.filter { $0.content?.contains("finished with exit code 0") == true }.count ?? 0 }
        for expected in [1, 0] {
            scene.brain.add([[.text("Good.")]])
            await scene.send("And?")
            #expect(await scene.ended() == .done)
            #expect(told() == expected, "Once")
        }
    }
}
