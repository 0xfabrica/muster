import Foundation
@testable import MusterCore
import Testing

/// The server stays on in all of these. What it does not know, cannot write down or was told to stop holds just as it
/// does after a restart.
@MainActor
@Suite("What a server that stays on does not know", .serialized)
struct LiveDoubtTests {
    @Test func anAnswerThatWasLostIsAskedForAndTheWorkGoesOn() async throws {
        let scene = try await ServerScene([[command("make")], [.text("Built.")]])
        defer { scene.end() }
        await scene.send("Build")
        let card = try await scene.waiting()
        scene.workspace.loseNextAnswer()
        #expect(await scene.answer(card, true) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["make"] && scene.said == ["Built."])
        #expect(scene.card(card)?.status == .done && scene.card(card)?.remote?.fate == .known)
        #expect(scene.run?.restarts == 0, "Nothing started again")
    }

    /// What a brain asked for in the same breath is not done either.
    @Test func nothingElseIsDoneOverAStepInDoubt() async throws {
        let scene = try await ServerScene([
            [command("pay"), call("run_command", #"{"command":"ship"}"#, id: "call_2")], [.text("Paid and shipped.")],
        ])
        defer { scene.end() }
        await scene.send("Pay and ship")
        scene.workspace.loseNextAnswer(silent: true)
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        #expect(await scene.ended() == .blocked)
        #expect(scene.workspace.commands == ["pay"] && scene.brain.requests.count == 1)
        #expect(scene.model.messages(for: scene.ada).filter { $0.activity != nil }.count == 1, "No card for the second")
        #expect(try scene.onDisk().server?.runs.last?.status == .blocked)
        // Its owner says how it was, and only then it goes on.
        await scene.send("It was paid")
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["pay"])
    }

    @Test func aYesFromBeforeARestartHoldsToTheSame() async throws {
        for silent in [true, false] {
            let first = try await ServerScene([[command("pay")], [.text("Paid.")]])
            await first.send("Pay")
            _ = try await first.waiting()
            let scene = try await first.killed()
            defer { scene.end() }
            let card = try await scene.waiting()
            scene.workspace.loseNextAnswer(silent: silent)
            #expect(await scene.answer(card, true) == taken)
            #expect(await scene.ended() == (silent ? .blocked : .done))
            #expect(scene.workspace.commands == ["pay"])
            #expect(scene.brain.requests.count == (silent ? 1 : 2))
            #expect(scene.card(card)?.remote?.canBeAsked == silent)
        }
    }

    /// What its owner writes meanwhile waits too, and is read when it goes on.
    @Test func aMessageDuringTheDoubtWaits() async throws {
        let scene = try await ServerScene([[command("make")], [.text("Built, quietly.")]])
        defer { scene.end() }
        await scene.send("Build")
        let card = try await scene.waiting()
        scene.workspace.loseNextAnswer()
        scene.workspace.hold()
        #expect(await scene.answer(card, true) == taken)
        await eventually { scene.workspace.commands.count == 1 }
        await scene.send("Quietly")
        scene.workspace.release()
        #expect(await scene.ended() == .done)
        #expect(scene.brain.requests.count == 2)
        #expect(scene.brain.requests.last?.turns.contains { $0.content == "Quietly" } == true)
    }

    @Test func aStopWhileItIsBeingLookedIntoStays() async throws {
        let scene = try await ServerScene([[command("make")], [.text("Built.")]])
        defer { scene.end() }
        await scene.send("Build")
        scene.workspace.loseNextAnswer(silent: true)
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        await eventually { scene.workspace.commands.count == 1 }
        _ = await scene.ask("stop") { $0.teammate = "Ada" }
        #expect(await scene.ended() == .stopped)
        try await Task.sleep(for: .milliseconds(150))
        #expect(scene.run?.status == .stopped && scene.brain.requests.count == 1)
    }

    @Test func aWorkspaceThatStartedAgainIsNoticedWithNothingToDo() async throws {
        let scene = try await ServerScene()
        defer { scene.end() }
        let session = try #require(scene.model.remoteSessions[scene.workspace.id])
        scene.workspace.restart()
        await eventually { scene.model.remoteSessions[scene.workspace.id].map { $0.boot != session.boot } == true }
        scene.workspace.shut(true)
        await eventually { scene.model.remoteStatus(of: scene.workspace.id) != .connected }
        guard case let .success(.object(health)) = await scene.ask("health") else { Issue.record("No health"); return }
        #expect(health["ok"] == .bool(true) && health["ready"] == .bool(false))
    }
}

@MainActor
@Suite("What cannot be written down did not happen", .serialized)
struct StorageFailureTests {
    private func isRefused(_ answer: ControlAnswer) -> Bool { if case .failure = answer { true } else { false } }

    /// Idle, working, and waiting on a card: the three ways a message can come in.
    @Test(arguments: ["idle", "working", "waiting"]) func aRefusedMessageIsNowhereAndCanBeSentAgain(_ when: String) async throws {
        let scene = try await ServerScene(when == "idle" ? [[.text("Read.")]] : [[command("make")], [.text("Read.")]])
        defer { scene.end() }
        var card: UUID?
        if when != "idle" {
            await scene.send("Build")
            card = try await scene.waiting()
            if when == "working" {
                scene.workspace.hold()
                #expect(await scene.answer(card!, true) == taken)
                await eventually { scene.workspace.commands.count == 1 }
            }
        }
        let id = UUID(), events = scene.model.rest.server?.journal.events, runs = scene.model.rest.server?.runs
        try scene.breakStorage()
        #expect(isRefused(await scene.send("Note this", id: id)))
        #expect(scene.model.message(id, in: scene.ada) == nil && scene.model.steering[scene.ada] == nil)
        #expect(scene.model.rest.server?.journal.events == events && scene.model.rest.server?.runs == runs)
        // Past the time a save that was put off would take.
        try await Task.sleep(for: .milliseconds(350))
        try scene.mendStorage()
        #expect(scene.brain.requests.count == (when == "idle" ? 0 : 1))
        try scene.model.saveNow()
        #expect(try !scene.onDisk().conversations.contains { $0.messages.contains { $0.id == id } })

        // The same one again, twice: it comes in once.
        guard case let .success(.object(first)) = await scene.send("Note this", id: id),
              case let .success(.object(second)) = await scene.send("Note this", id: id) else { Issue.record("Refused"); return }
        #expect(first["new"] == .bool(true) && second["new"] == .bool(false))
        scene.workspace.release()
        if when == "waiting" { #expect(await scene.answer(card!, false) == taken) }
        #expect(await scene.ended() == .done)
        let read = try #require(scene.brain.requests.last).turns.filter { $0.content == "Note this" }
        #expect(read.count == 1)
        #expect(try scene.onDisk().conversations[0].messages.filter { $0.id == id }.count == 1)
    }

    /// The owner said yes and it could not be kept: it is neither a yes nor a no, before and after a restart.
    @Test func anAnswerThatCannotBeKeptIsNotAnAnswer() async throws {
        var scene = try await ServerScene([[command("make")], [.text("Built.")]])
        await scene.send("Build")
        let card = try await scene.waiting()
        for restarted in [false, true] {
            if restarted { scene = try await scene.killed() }
            try scene.breakStorage()
            for approve in [true, false] { #expect(isRefused(await scene.answer(card, approve))) }
            #expect(scene.card(card)?.status == .waiting && scene.model.pendingApproval(of: scene.ada)?.id == card)
            try scene.mendStorage()
            #expect(scene.workspace.commands.isEmpty)
        }
        defer { scene.end() }
        #expect(await scene.answer(card, true) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["make"])
    }

    @Test func aRoutineThatCannotBeKeptIsNotThere() async throws {
        let scene = try await ServerScene()
        defer { scene.end() }
        func add() async -> ControlAnswer {
            await scene.ask("routine-add") { ($0.teammate, $0.title, $0.text, $0.schedule, $0.dryRun) = ("Ada", "Sweep", "Look", .every(minutes: 5), false) }
        }
        try scene.breakStorage()
        #expect(isRefused(await add()) && scene.model.rest.routines.isEmpty)
        try scene.mendStorage()
        #expect(!isRefused(await add()))
        let id = scene.model.rest.routines[0].id.uuidString
        try scene.breakStorage()
        #expect(isRefused(await scene.ask("routine-set") { ($0.routine, $0.enabled) = (id, false) }))
        #expect(isRefused(await scene.ask("routine-remove") { $0.routine = id }))
        #expect(scene.model.rest.routines.first?.enabled == true)
        try scene.mendStorage()
    }

    /// Stopping is not put off because the disk is full. Its owner is told that it may come back.
    @Test func aStopStopsAllTheSame() async throws {
        let scene = try await ServerScene([[command("make")]])
        defer { scene.end() }
        await scene.send("Build")
        let card = try await scene.waiting()
        try scene.breakStorage()
        guard case let .failure(why) = await scene.ask("stop", { $0.teammate = "Ada" }) else { Issue.record("It said nothing"); return }
        #expect(why.contains("was stopped") && why.contains("restart"))
        #expect(scene.card(card)?.status == .denied && scene.run?.status == .stopped)
        try scene.mendStorage()
        await eventually { (try? scene.onDisk().server?.runs.last?.status) == .stopped }
        #expect(scene.workspace.commands.isEmpty)
    }
}
