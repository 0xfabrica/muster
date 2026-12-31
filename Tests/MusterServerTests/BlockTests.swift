import Foundation
@testable import MusterCore
import Testing

/// What a server knows of a step does not depend on the conversation, and what it does not know stops its teammate
/// until its owner says.
@MainActor
@Suite("Waiting for the owner", .serialized)
struct BlockTests {
    /// Ada paid, and nobody can say whether it went through.
    private func blocked(_ rounds: [[StreamEvent]] = [], withBo: Bool = false) async throws -> ServerScene {
        let scene = try await ServerScene([[command("pay")]] + rounds, withBo: withBo)
        await scene.send("Pay")
        scene.workspace.loseNextAnswer(silent: true)
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        try #require(await scene.ended() == .blocked)
        return scene
    }

    private func routine(_ scene: ServerScene, for name: String = "Ada", minutes: Int = 5) async throws -> UUID {
        guard case let .success(.object(added)) = await scene.ask("routine-add", {
            ($0.teammate, $0.title, $0.text, $0.schedule, $0.dryRun) = (name, "Sweep", "Look around", .every(minutes: minutes), false)
        }) else { throw ServerProblem("Not added") }
        return try #require(added["id"]?.stringValue.flatMap(UUID.init))
    }

    private func status(_ scene: ServerScene, _ name: String = "Ada") async -> String? {
        guard case let .success(.array(all)) = await scene.ask("teammates") else { return nil }
        return all.compactMap { if case let .object(one) = $0 { one } else { nil } }.first { $0["name"] == .string(name) }?["status"]?.stringValue
    }

    /// Its card is no longer in the conversation when the server looks into it.
    @Test(arguments: [true, false]) func aStepCountsWithoutItsCard(_ canSay: Bool) async throws {
        let first = try await ServerScene([[command("make")], [.text("Going on.")]])
        first.workspace.hold()
        await first.send("Build")
        let card = try await first.waiting()
        #expect(await first.answer(card, true) == taken)
        await eventually { first.workspace.commands.count == 1 }
        // The conversation was cut down, in the file the next server opens.
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        var state = try scene.onDisk()
        state.updateConversation(for: scene.ada) { $0.messages.removeAll { $0.id == card } }
        try ServerFile(folder: scene.configuration.data).store.save(state)
        scene.workspace.release()
        if !canSay { scene.workspace.restart() }
        try await scene.start()
        #expect(await scene.ended() == (canSay ? .done : .blocked))
        #expect(scene.brain.requests.count == (canSay ? 2 : 1) && scene.workspace.commands == ["make"])
    }

    /// Each of them is asked about, and one that nobody can tell about is enough.
    @Test func noneOfManyIsPassedOver() async throws {
        let first = try await ServerScene([[command("make")], [.text("Going on.")]])
        await first.send("Build")
        _ = try await first.waiting()
        let session = try #require(first.model.remoteSessions[first.workspace.id])
        var sent: [SentStep] = []
        for number in 0..<12 {
            let step = SentStep(id: UUID(), agentID: first.ada, workspaceID: first.workspace.id, boot: session.boot, cardID: UUID(),
                                expects: RemoteExpectation(.command("x", timeout: 1)), call: RemoteConnection.Operation.command("n\(number)", timeout: 1).asCall(UUID()))
            // The oldest is the one that is not known: its answer is no longer kept.
            if number > 0 { _ = try await session.connection.perform(.command("n\(number)", timeout: 1), boot: session.boot, id: step.id) }
            sent.append(step)
        }
        first.workspace.forget(sent[0].id)
        first.model.state.server?.steps = sent
        first.model.state.pendingApprovals = []
        try first.model.saveNow()
        let scene = try await first.killed()
        defer { scene.end() }
        #expect(await scene.ended() == .blocked)
        #expect(scene.model.sentSteps(of: scene.ada).map(\.id) == [sent[0].id])
        #expect(scene.brain.requests.count == 1)
        // The eleven that are known were not lost on the way: they are told when its owner says to go on.
        await scene.send("Go on")
        #expect(await scene.ended() == .done)
        let told = try #require(scene.brain.requests.last).turns.filter { $0.role == .tool }.compactMap(\.content)
        #expect((1..<12).allSatisfy { number in told.contains { $0.contains("ran n\(number)\n") } } && told.count == 12)
    }

    @Test func aBlockOutlivesRestartsAndTheHistoryOfRuns() async throws {
        var scene = try await blocked()
        let id = try await routine(scene)
        // Every run it had is forgotten.
        scene.model.state.server?.runs = (0..<ServerRecord.keptRuns).map { _ in
            var run = RunRecord(agentID: UUID(), startedAt: .now)
            run.status = .done
            return run
        }
        try scene.model.saveNow()
        let due = try #require(scene.model.rest.routines.first { $0.id == id }?.nextRun)
        for _ in 0..<2 {
            scene = try await scene.killed()
            scene.clock.pass(3_600)
            try await Task.sleep(for: .milliseconds(80))
            #expect(scene.brain.requests.count == 1 && scene.workspace.commands == ["pay"])
            #expect(await status(scene) == "blocked")
            let routine = try #require(scene.model.rest.routines.first { $0.id == id })
            #expect(routine.lastRun == nil && abs(routine.nextRun.timeIntervalSince(due)) < 2, "It is still due: its schedule did not move")
        }
        scene.end()
    }

    /// Many times were missed. When its owner says to go on, one run makes up for them.
    @Test(arguments: ["send", "unblock"]) func itsOwnerLetsItGoOnAndOneRunMakesUpForAll(_ how: String) async throws {
        let scene = try await blocked(how == "send" ? [[.text("Noted.")], [.text("All well.")]] : [[.text("All well.")]])
        defer { scene.end() }
        _ = try await routine(scene)
        scene.clock.pass(86_400)
        try await Task.sleep(for: .milliseconds(80))
        #expect(scene.brain.requests.count == 1)
        if how == "send" {
            await scene.send("It was paid")
        } else {
            guard case .success = await scene.ask("unblock", { $0.teammate = "Ada" }) else { Issue.record("Refused"); return }
        }
        await eventually { scene.said.last == "All well." && scene.run?.status == .done }
        try await Task.sleep(for: .milliseconds(80))
        #expect(scene.brain.requests.count == (how == "send" ? 3 : 2))
        #expect(scene.workspace.commands == ["pay"])
        #expect(await status(scene) == "done")
        guard case .failure = await scene.ask("unblock", { $0.teammate = "Ada" }) else { Issue.record("There was nothing to lift"); return }
    }

    @Test func oneThatWasLetGoIsNotSaidToBeBlocked() async throws {
        let scene = try await blocked()
        #expect(await status(scene) == "blocked")
        _ = await scene.ask("unblock") { $0.teammate = "Ada" }
        #expect(await status(scene) == "idle" && scene.brain.requests.count == 1)
        guard case let .success(.array(all)) = await scene.ask("teammates"), case let .object(ada)? = all.first else { Issue.record("Nobody"); return }
        #expect(ada["note"] == .null)
        // And it stays so.
        let next = try await scene.killed()
        defer { next.end() }
        try await Task.sleep(for: .milliseconds(60))
        #expect(await status(next) == "idle" && next.run?.status == .blocked)
    }

    /// Nothing but its owner saying so lifts it.
    @Test func whatIsNotAWordFromItsOwnerDoesNotLiftIt() async throws {
        let scene = try await blocked()
        defer { scene.end() }
        let id = try await routine(scene)
        // A message that could not be kept was not accepted.
        try scene.breakStorage()
        for answer in [await scene.send("Go on"), await scene.ask("unblock", { $0.teammate = "Ada" })] {
            guard case .failure = answer else { Issue.record("It was taken"); return }
        }
        try scene.mendStorage()
        #expect(scene.model.block(of: scene.ada) != nil)
        // Nor stopping it, touching its routine, or its workspace coming back.
        _ = await scene.ask("stop") { $0.teammate = "Ada" }
        for enabled in [false, true] { _ = await scene.ask("routine-set") { ($0.routine, $0.enabled) = (id.uuidString, enabled) } }
        scene.workspace.restart()
        await eventually { scene.model.sentSteps(of: scene.ada).allSatisfy { $0.fate == .unknown } }
        scene.clock.pass(3_600)
        scene.model.runRoutineNow(id)
        try await Task.sleep(for: .milliseconds(80))
        #expect(scene.model.block(of: scene.ada) != nil && scene.brain.requests.count == 1)
        #expect(await status(scene) == "blocked")
    }

    @Test func theOthersGoOn() async throws {
        let scene = try await blocked([[.text("Bo is well.")]], withBo: true)
        defer { scene.end() }
        _ = try await routine(scene, for: "Ada")
        _ = try await routine(scene, for: "Bo", minutes: 10)
        await eventually { scene.model.remoteStatus(of: scene.other.id) == .connected }
        scene.clock.pass(11 * 60)
        let bo = scene.configuration.teammates[1].id
        await eventually { scene.model.messages(for: bo).last?.content == "Bo is well." }
        #expect(await status(scene) == "blocked" && scene.brain.requests.count == 2)
        #expect(scene.model.rest.routines.first { $0.agentID == scene.ada }?.lastRun == nil)
    }

    /// Its work was stopped in the middle of a step, and then nobody could say how that step ended.
    @Test func stoppedWorkCanLeaveADoubtToo() async throws {
        let scene = try await ServerScene([[command("pay")]])
        defer { scene.end() }
        _ = try await routine(scene)
        await scene.send("Pay")
        scene.workspace.hold()
        scene.workspace.loseNextAnswer(silent: true)
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        await eventually { scene.workspace.commands.count == 1 }
        scene.workspace.shut(true)
        _ = await scene.ask("stop") { $0.teammate = "Ada" }
        scene.workspace.release()
        scene.workspace.restart()
        scene.workspace.shut(false)
        await eventually("Its owner is not told") { scene.model.block(of: scene.ada) != nil }
        scene.clock.pass(3_600)
        try await Task.sleep(for: .milliseconds(80))
        #expect(scene.brain.requests.count == 1 && scene.workspace.commands == ["pay"])
    }

    /// The file of a server from before steps and blocks were kept apart.
    @Test func anOlderFileHoldsBackTheSame() async throws {
        let first = try await blocked()
        _ = try await routine(first)
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: scene.state)) as? [String: Any])
        var record = try #require(file["server"] as? [String: Any])
        record["steps"] = nil
        record["blocks"] = nil
        file["server"] = record
        try JSONSerialization.data(withJSONObject: file).write(to: scene.state)
        scene.clock.pass(3_600)
        try await scene.start()
        try await Task.sleep(for: .milliseconds(80))
        #expect(scene.model.block(of: scene.ada) != nil && scene.model.sentSteps(of: scene.ada).count == 1)
        #expect(scene.brain.requests.count == 1)
    }

    /// A copy made in the middle of a step. Saying `resume` to the server is not saying how that step went.
    @Test func aCopyMadeInTheMiddleWaitsForItsOwner() async throws {
        let old = try await ServerScene([[command("pay")]])
        await old.send("Pay")
        old.workspace.hold()
        #expect(await old.answer(try await old.waiting(), true) == taken)
        await eventually { old.workspace.commands.count == 1 }
        let copy = "/tmp/mcopy-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: copy) }
        #expect(await old.ask("backup") { $0.path = copy } == .success(.string(copy)))
        let scene = try await old.killed(starting: false)
        defer { scene.end() }
        scene.workspace.release()
        _ = try MusterServer.restore(copy, with: scene.configuration)
        try await scene.start()
        _ = await scene.ask("resume")
        try await Task.sleep(for: .milliseconds(80))
        #expect(await status(scene) == "blocked" && scene.brain.requests.count == 1)
        scene.brain.add([[.text("Understood.")]])
        await scene.send("It was paid")
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands == ["pay"])
    }
}
