import Foundation
@testable import MusterCore
import Testing

/// Nobody is connected in any of these: the server is given work and left alone.
@MainActor
@Suite("Work that outlives its client and its server", .serialized)
struct RestartTests {
    @Test func aTaskThatNeedsNobodyEndsByItself() async throws {
        let scene = try await ServerScene([[call("read_file", #"{"path":"note.txt"}"#)], [.text("It says red.")]], reads: .free)
        defer { scene.end() }
        scene.workspace["note.txt"] = "red"
        await scene.send("What does the note say?")
        #expect(await scene.ended() == .done)
        #expect(scene.said == ["It says red."])
        #expect(scene.workspace.operations.contains("read"))
        // And it is all on disk.
        let saved = try #require(try ServerFile(folder: scene.configuration.data).open())
        #expect(saved.server?.runs.last?.status == .done)
        #expect(saved.conversations.first?.messages.last?.content == "It says red.")
    }

    @Test func aCardWaitsThroughARestartAndIsTakenOnce() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Build it")
        let card = try await first.waiting()
        let scene = try await first.killed()
        #expect(scene.workspace.commands.isEmpty)
        #expect(try await scene.waiting() == card, "The same card, not another")
        #expect(scene.run?.status == .open)

        scene.brain.add([[.text("Built.")]])
        #expect(await scene.answer(card, true) == taken)
        // Again, and the other way: neither does anything.
        for approve in [true, false] { #expect(await scene.answer(card, approve) != taken) }
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["make"])
        #expect(scene.card(card)?.status == .done)
        #expect(scene.brain.requests.last?.turns.contains { $0.content?.contains("ran make") == true } == true, "It reads what came of it")

        let last = try await scene.killed()
        defer { last.end() }
        #expect(await last.answer(card, true) == already("done"))
        #expect(last.workspace.commands == ["make"])
        #expect(last.brain.requests.count == 2, "Work that ended is not picked up")
    }

    @Test func aNoAfterARestartRunsNothingAndTheWorkGoesOn() async throws {
        let first = try await ServerScene([[command("rm -rf build")], [.text("Fine, I left it.")]])
        await first.send("Clean up")
        _ = try await first.waiting()
        let scene = try await first.killed()
        defer { scene.end() }
        let card = try await scene.waiting()
        #expect(await scene.answer(card, false) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands.isEmpty)
        #expect(scene.card(card)?.status == .denied)
        #expect(await scene.answer(card, true) == already("denied"))
        #expect(scene.said == ["Fine, I left it."])
    }

    /// Killed at every point of an approved command. It runs once or not at all, never twice, and the card says
    /// what is known.
    @Test func killedWhileACommandRunsItIsAskedAboutAndNotSentAgain() async throws {
        let first = try await ServerScene([[command("deploy")], [.text("Deployed.")]])
        first.workspace.hold()
        await first.send("Deploy")
        #expect(await first.answer(try await first.waiting(), true) == taken)
        await eventually { first.workspace.commands.count == 1 }
        let scene = try await first.killed()
        defer { scene.end() }
        scene.workspace.release()
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["deploy"])
        #expect(scene.said == ["Deployed."])
        let card = try #require(scene.model.messages(for: scene.ada).compactMap(\.activity).first)
        #expect(card.status == .done && card.remote?.fate == .known)
        #expect(scene.run?.restarts == 1)
    }

    @Test func whenNobodyCanSayItStopsAndWaitsForItsOwner() async throws {
        let first = try await ServerScene([[command("pay")]])
        first.workspace.hold()
        await first.send("Pay it")
        #expect(await first.answer(try await first.waiting(), true) == taken)
        await eventually { first.workspace.commands.count == 1 }
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        // The workspace started again too, so nobody remembers.
        scene.workspace.release()
        scene.workspace.restart()
        try await scene.start()
        #expect(await scene.ended() == .blocked)
        #expect(scene.workspace.commands == ["pay"])
        #expect(scene.brain.requests.count == 1, "The model is not asked to go on by itself")
        // Its owner looks, and says.
        scene.brain.add([[.text("Understood.")]])
        await scene.send("It was paid. Go on.")
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["pay"])
    }

    /// What was in doubt in older work was looked at by its owner. It does not stop newer work.
    @Test func anOldDoubtDoesNotStopNewWork() async throws {
        var scene = try await ServerScene([[command("pay")]])
        scene.workspace.hold()
        await scene.send("Pay it")
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        await eventually { scene.workspace.commands.count == 1 }
        scene = try await scene.killed(starting: false)
        scene.workspace.release()
        scene.workspace.restart()
        try await scene.start()
        #expect(await scene.ended() == .blocked)
        scene.brain.add([[.text("Noted.")]])
        await scene.send("It was paid")
        #expect(await scene.ended() == .done)
        // New work, cut off before it did anything.
        scene.model.state.server?.runs.append(RunRecord(agentID: scene.ada, startedAt: scene.clock.now.addingTimeInterval(1)))
        try scene.model.saveNow()
        scene.brain.add([[.text("Going on.")]])
        scene = try await scene.killed()
        defer { scene.end() }
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["pay"])
    }

    /// Its owner writes while nobody knows yet how a step ended. The model is not asked before that is known.
    @Test func aMessageDoesNotGoAheadOfWhatIsBeingClearedUp() async throws {
        let first = try await ServerScene([[command("deploy")], [.text("Deployed, and noted.")]])
        first.workspace.hold()
        await first.send("Deploy")
        #expect(await first.answer(try await first.waiting(), true) == taken)
        await eventually { first.workspace.commands.count == 1 }
        first.workspace.shut(true)
        let scene = try await first.killed()
        defer { scene.end() }
        await scene.send("How is it going?")
        try await Task.sleep(for: .milliseconds(80))
        #expect(scene.brain.requests.count == 1 && scene.run?.status == .open)
        scene.workspace.release()
        scene.workspace.shut(false)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["deploy"])
        #expect(scene.brain.requests.last?.turns.contains { $0.content == "How is it going?" } == true)
    }

    @Test func aYesThatNeverLeftDidNotRunAndIsAskedAgain() async throws {
        let first = try await ServerScene([[command("make")], [command("make")], [.text("Built.")]])
        await first.send("Build it")
        let card = try await first.waiting()
        // The yes is on disk and the server dies before it sends anything.
        first.model.state.pendingApprovals = []
        first.model.updateMessage(card, in: first.ada) { $0.activity?.status = .running }
        try first.model.saveNow()
        let scene = try await first.killed()
        defer { scene.end() }
        let another = try await scene.waiting()
        #expect(another != card && scene.card(card)?.status == .failed)
        #expect(scene.workspace.commands.isEmpty)
        #expect(await scene.answer(another, true) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["make"])
    }

    @Test func whatWasAcceptedIsNotLost() async throws {
        let first = try await ServerScene([[.text("Hello.")]])
        let id = UUID()
        first.brain.failure = nil
        #expect(await first.send("Hi", id: id) == .success(.object([
            "message": .string(id.uuidString), "new": .bool(true), "teammate": .string(first.ada.uuidString),
        ])))
        // Killed the moment it said yes, before the model was asked.
        let scene = try await first.killed()
        defer { scene.end() }
        #expect(await scene.ended() == .done)
        // The client that lost the answer sends it again.
        guard case let .success(.object(again)) = await scene.send("Hi", id: id) else { Issue.record("Refused"); return }
        #expect(again["new"] == .bool(false))
        #expect(scene.model.messages(for: scene.ada).filter { $0.role == .user }.count == 1)
    }

    @Test func aMessageWhileACardWaitsJoinsTheSameWork() async throws {
        let first = try await ServerScene([[command("make")], [.text("Built, quietly.")]])
        await first.send("Build it")
        _ = try await first.waiting()
        let scene = try await first.killed()
        defer { scene.end() }
        let card = try await scene.waiting()
        await scene.send("Quietly, please")
        #expect(scene.model.pendingApproval(of: scene.ada)?.id == card, "It does not start other work over the card")
        #expect(scene.brain.requests.count == 1)
        #expect(await scene.answer(card, true) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.brain.requests.last?.turns.contains { $0.content == "Quietly, please" } == true)
        #expect(scene.model.rest.server?.runs.count == 1)
    }

    @Test func stoppedWorkIsNotPickedUp() async throws {
        let first = try await ServerScene([[command("make")]])
        await first.send("Build it")
        let card = try await first.waiting()
        _ = await first.ask("stop") { $0.teammate = "ada" }
        #expect(await first.ended() == .stopped)
        let scene = try await first.killed()
        defer { scene.end() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(scene.run?.status == .stopped && scene.model.pendingApproval(of: scene.ada) == nil)
        #expect(await scene.answer(card, true) == already("denied"))
        #expect(scene.workspace.commands.isEmpty)
    }

    /// Work that ends the server each time is not picked up for ever.
    @Test func workThatKeepsBeingCutOffStops() async throws {
        var scene = try await ServerScene([])
        scene.model.state.server?.runs = [RunRecord(agentID: scene.ada, startedAt: .now)]
        scene.model.state.server?.runs[0].restarts = RunRecord.mostRestarts
        try scene.model.saveNow()
        scene = try await scene.killed()
        defer { scene.end() }
        #expect(await scene.ended() == .blocked)
        #expect(scene.brain.requests.isEmpty)
    }

    /// The workspace starts again while a card waits. The step is still the one that was shown.
    @Test func aCardOutlivesItsWorkspacesRestart() async throws {
        let scene = try await ServerScene([[command("make")], [.text("Built.")]])
        defer { scene.end() }
        await scene.send("Build it")
        let card = try await scene.waiting()
        scene.workspace.restart()
        // It finds out when it is asked something.
        scene.model.remoteSessions[scene.workspace.id] = nil
        scene.model.remoteStatuses[scene.workspace.id] = .lost("gone")
        await eventually { scene.model.remoteStatus(of: scene.workspace.id) == .connected }
        #expect(scene.model.pendingApproval(of: scene.ada)?.id == card)
        #expect(await scene.answer(card, true) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["make"])
    }

    @Test func aYesWithNoWorkspaceIsNotSpent() async throws {
        let first = try await ServerScene([[command("make")], [.text("Built.")]])
        await first.send("Build it")
        _ = try await first.waiting()
        first.workspace.shut(true)
        let scene = try await first.killed()
        defer { scene.end() }
        let card = try await scene.waiting()
        guard case let .failure(why) = await scene.answer(card, true) else { Issue.record("It was taken"); return }
        #expect(why.contains("still waits"))
        scene.workspace.shut(false)
        await eventually { scene.model.remoteStatus(of: scene.workspace.id) == .connected }
        #expect(await scene.answer(card, true) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["make"])
    }

    @Test func aCardStopsCountingWhenItsTimeIsUp() async throws {
        let first = try await ServerScene([[command("make")]]) { $0.approvalHours = 2 }
        await first.send("Build it")
        _ = try await first.waiting()
        first.clock.pass(2 * 3_600 + 1)
        let scene = try await first.killed()
        defer { scene.end() }
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands.isEmpty)
        let card = try #require(scene.model.messages(for: scene.ada).first { $0.activity != nil })
        #expect(card.activity?.status == .failed)
        #expect(await scene.answer(card.id, true) == already("failed"))
        #expect(scene.workspace.commands.isEmpty)
    }

    /// Many clients, some yes and some no, at the same moment, over the real socket.
    @Test func onlyOneAnswerWins() async throws {
        for _ in 0..<5 {
            let scene = try await ServerScene([[command("make")], [.text("OK.")]])
            defer { scene.end() }
            await scene.send("Build it")
            let card = try await scene.waiting()
            let path = scene.configuration.control
            let answers = await withTaskGroup(of: (Bool, ControlAnswer?).self) { group in
                for number in 0..<12 {
                    group.addTask {
                        var request = ControlRequest("answer")
                        (request.card, request.approve) = (card.uuidString, number % 2 == 0)
                        let one = request
                        return (number % 2 == 0, await overTheSocket(one, path))
                    }
                }
                var all: [(Bool, ControlAnswer?)] = []
                for await one in group { all.append(one) }
                return all
            }
            let winners = answers.filter { $0.1 == taken }
            #expect(winners.count == 1)
            #expect(await scene.ended() == .done)
            #expect(scene.workspace.commands.count == (winners.first?.0 == true ? 1 : 0))
        }
    }
}
