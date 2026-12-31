import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Jobs that go on without the server", .serialized)
struct ServerJobTests {
    private let start = call("run_command", #"{"command":"make all","background":true,"reason":"It takes long"}"#)

    private func job(_ scene: ServerScene) throws -> ServerJob { try #require(scene.model.rest.server?.jobs.last) }

    private func finishedJob(in scene: ServerScene, told: Bool = false) -> ServerJob {
        var job = ServerJob(id: UUID(), agentID: scene.ada, workspaceID: scene.workspace.id,
                            boot: "b", command: "make all", startedAt: .now)
        job.status = .done
        job.exitCode = 7
        job.endedAt = .now
        job.wasTold = told
        return job
    }

    @Test func recoveredStartAndJobEndingAreBothReported() async throws {
        let scene = try await ServerScene([[.text("Checked.")]])
        defer { scene.end() }
        let job = finishedJob(in: scene)
        scene.model.state.server?.jobs = [job]
        let tool = ToolCall(id: "start", name: "run_command", arguments: #"{"command":"make all","background":true}"#)
        scene.model.report(StepEnding(.done, "Started " + job.name), step: job.id, card: UUID(),
                           call: tool, of: scene.ada, recovered: true)
        await scene.send("Status?")
        #expect(await scene.ended() == .done)
        let turns = try #require(scene.brain.requests.last?.turns)
        #expect(turns.contains { $0.role == .tool && $0.content?.contains("Started " + job.name) == true })
        #expect(turns.contains { $0.content?.contains("finished with exit code 7") == true })
        #expect(scene.model.rest.server?.jobs.first?.wasTold == true)
    }

    @Test func aLatePollCannotReopenAFinishedJob() async throws {
        let scene = try await ServerScene([])
        defer { scene.end() }
        let finished = finishedJob(in: scene)
        scene.model.state.server?.jobs = [finished]
        var starting = finished
        starting.status = .starting
        scene.model.take(.init(state: "running", ended: nil, exitCode: nil, output: "", cursor: 0, cut: false), for: starting)
        #expect(scene.model.serverJobs(of: scene.ada) == [finished])
    }

    @Test func pendingEndingsLimitNewBackgroundWork() async throws {
        let scene = try await ServerScene([])
        defer { scene.end() }
        let agent = try #require(scene.model.agent(scene.ada))
        scene.model.state.server?.jobs = (0..<AppModel.mostEndedJobs).map { _ in finishedJob(in: scene) }
        let tool = ToolCall(id: "start", name: "run_command", arguments: #"{"command":"make all","background":true}"#)
        let answer = await scene.model.useWorkspace(tool, as: agent, at: agent.destination)
        #expect(answer.contains("job endings are pending"))
        #expect(scene.model.rest.pendingApprovals.isEmpty)
    }

    @Test func pruningHistoryKeepsPendingEndings() async throws {
        let scene = try await ServerScene([[start]])
        defer { scene.end() }
        await scene.send("Build")
        _ = try await scene.waiting()
        let step = try #require(scene.model.rest.pendingApprovals.first?.step)
        let place = try #require(scene.model.agent(scene.ada)?.destination.remote)
        let pending = finishedJob(in: scene)
        let history = (0...AppModel.mostEndedJobs).map { _ in finishedJob(in: scene, told: true) }
        scene.model.state.server?.jobs = [pending] + history
        scene.model.noteJob(step, of: scene.ada, in: place, boot: "b")
        let kept = scene.model.serverJobs(of: scene.ada)
        #expect(kept.contains { $0.id == pending.id })
        #expect(!kept.contains { $0.id == history[0].id })
        #expect(kept.last?.id == step.id)
    }

    @Test func aJobAsksGoesOnAndItsEndIsTold() async throws {
        let scene = try await ServerScene([[start], [.text("Started.")]])
        defer { scene.end() }
        await scene.send("Build it all")
        let card = try await scene.waiting()
        #expect(scene.card(card)?.remote?.details?.map(\.value).contains("2 hours") == true)
        #expect(scene.workspace.commands.isEmpty && scene.model.rest.server?.jobs.isEmpty == true)
        #expect(await scene.answer(card, true) == taken)
        #expect(await scene.ended() == .done)
        await eventually { scene.model.rest.server?.jobs.last?.status == .running }
        scene.workspace.write("all built", ending: "exit")
        await eventually { scene.model.rest.server?.jobs.last?.status == .done }
        #expect(try job(scene).exitCode == 0)
        let asked = scene.brain.requests.count
        try await Task.sleep(for: .milliseconds(60))
        #expect(scene.brain.requests.count == asked, "Nobody is asked anything because it ended")
        scene.brain.add([[call("job_output", #"{"job_id":"\#(try job(scene).name)"}"#)], [.text("It is built.")]])
        await scene.send("How did it go?")
        #expect(await scene.ended() == .done)
        let turns = try #require(scene.brain.requests.last?.turns)
        #expect(turns.contains { $0.content?.contains("finished with exit code 0") == true })
        #expect(turns.contains { $0.role == .tool && $0.content?.contains("all built") == true })
    }

    @Test func aNoStartsNothing() async throws {
        let scene = try await ServerScene([[start], [.text("OK.")]])
        defer { scene.end() }
        await scene.send("Build it all")
        #expect(await scene.answer(try await scene.waiting(), false) == taken)
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands.isEmpty && scene.model.rest.server?.jobs.isEmpty == true)
    }

    /// The server is killed and started again while it runs, twice.
    @Test func theServerFindsItAgainAndDoesNotStartAnother() async throws {
        var scene = try await ServerScene([[start], [.text("Started.")]])
        await scene.send("Build it all")
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        #expect(await scene.ended() == .done)
        await eventually { scene.model.rest.server?.jobs.last?.status == .running }
        for _ in 0..<2 {
            scene = try await scene.killed()
            scene.workspace.write("more ")
            try await Task.sleep(for: .milliseconds(40))
            #expect(try job(scene).status == .running)
        }
        defer { scene.end() }
        scene.workspace.write("end", ending: "exit")
        await eventually { scene.model.rest.server?.jobs.last?.status == .done }
        #expect(scene.workspace.commands == ["make all"])
    }

    /// Killed after it was sent and before anyone said that it had started.
    @Test func oneThatWasBeingStartedIsLookedForAndNotSentAgain() async throws {
        let first = try await ServerScene([[start], [.text("It is going.")]])
        await first.send("Build it all")
        let card = try await first.waiting()
        // As the disk is at that moment: the yes given, the step sent.
        let record = try #require(first.model.rest.pendingApprovals.first)
        let step = try #require(record.step), place = try #require(first.card(card)?.remote?.destination)
        first.model.state.pendingApprovals = []
        first.model.updateMessage(card, in: first.ada) {
            $0.activity?.status = .running
            $0.activity?.remote?.fate = .sent
        }
        let session = try #require(first.model.remoteSessions[first.workspace.id])
        first.model.noteJob(step, of: first.ada, in: place, boot: session.boot)
        try first.model.saveNow()
        _ = try await session.connection.perform(.start("make all"), boot: session.boot, id: step.id)

        let scene = try await first.killed()
        defer { scene.end() }
        #expect(await scene.ended() == .done)
        await eventually { scene.model.rest.server?.jobs.last?.status == .running }
        #expect(scene.workspace.commands == ["make all"] && scene.card(card)?.status == .done)
    }

    @Test func whenItsWorkspaceStartsAgainItIsLostAndNotRepeated() async throws {
        let first = try await ServerScene([[start], [.text("Started.")]])
        await first.send("Build it all")
        #expect(await first.answer(try await first.waiting(), true) == taken)
        #expect(await first.ended() == .done)
        let scene = try await first.killed(starting: false)
        defer { scene.end() }
        scene.workspace.restart()
        try await scene.start()
        await eventually { scene.model.rest.server?.jobs.last?.status == .lost }
        #expect(scene.workspace.commands == ["make all"])
        #expect(try job(scene).line(at: .now).contains("may not have finished"))
    }

    @Test func itsTeammateOrItsOwnerCanEndIt() async throws {
        for byOwner in [true, false] {
            let scene = try await ServerScene([[start], [.text("Started.")]])
            defer { scene.end() }
            await scene.send("Build it all")
            #expect(await scene.answer(try await scene.waiting(), true) == taken)
            #expect(await scene.ended() == .done)
            if byOwner {
                _ = await scene.ask("stop") { $0.teammate = "Ada" }
            } else {
                scene.brain.add([[call("job_kill", #"{"job_id":"\#(try job(scene).name)"}"#)], [.text("Stopped.")]])
                await scene.send("Stop it")
                #expect(await scene.ended() == .done)
            }
            await eventually { scene.model.rest.server?.jobs.last?.status == .stopped }
            #expect(try job(scene).stoppedBy == (byOwner ? "stopped by Marta" : "stopped by Ada"))
        }
    }

    private func going(_ rounds: [[StreamEvent]] = []) async throws -> ServerScene {
        let scene = try await ServerScene([[start], [.text("Started.")]] + rounds)
        await scene.send("Build it all")
        #expect(await scene.answer(try await scene.waiting(), true) == taken)
        #expect(await scene.ended() == .done)
        await eventually { scene.model.rest.server?.jobs.last?.status == .running }
        return scene
    }

    /// Stop while the workspace is not there, and the server starts again before it is.
    @Test func aStopIsKeptUntilTheWorkspaceSaysSo() async throws {
        let first = try await going()
        first.workspace.shut(true)
        _ = await first.ask("stop") { $0.teammate = "Ada" }
        try await Task.sleep(for: .milliseconds(60))
        #expect(try job(first).isStopping && job(first).status == .running, "Asked for, and not said to be done")
        #expect(try job(first).line(at: .now).contains("not confirmed"))
        let scene = try await first.killed()
        defer { scene.end() }
        #expect(try job(scene).isStopping)
        scene.workspace.shut(false)
        await eventually { scene.model.rest.server?.jobs.last?.status == .stopped }
        #expect(try job(scene).stoppedBy == "stopped by Marta" && !job(scene).isStopping)
        #expect(scene.workspace.commands == ["make all"])
    }

    @Test func oneThatEndedBeforeTheStopGotThereEndedByItself() async throws {
        let scene = try await going()
        defer { scene.end() }
        scene.workspace.shut(true)
        _ = await scene.ask("stop") { $0.teammate = "Ada" }
        scene.workspace.write("built", ending: "exit")
        scene.workspace.shut(false)
        await eventually { scene.model.rest.server?.jobs.last?.isGoing == false }
        #expect(try job(scene).status == .done && job(scene).exitCode == 0)
        #expect(try job(scene).line(at: .now).contains("finished with exit code 0"))
    }

    @Test func itsTeammateCanStopItDuringAnOutageToo() async throws {
        let scene = try await going()
        defer { scene.end() }
        scene.brain.add([[call("job_kill", #"{"job_id":"\#(try job(scene).name)"}"#)], [.text("Asked.")]])
        scene.workspace.shut(true)
        await scene.send("Stop it")
        #expect(await scene.ended() == .done)
        #expect(scene.brain.requests.last?.turns.last { $0.role == .tool }?.content?.contains("as soon as it can be") == true)
        scene.workspace.shut(false)
        await eventually { scene.model.rest.server?.jobs.last?.status == .stopped }
    }

    /// Not there for a while is not the same as having started again.
    @Test func anOutageDoesNotLoseIt() async throws {
        let scene = try await going()
        defer { scene.end() }
        for _ in 0..<3 {
            scene.workspace.shut(true)
            await eventually { scene.model.remoteStatus(of: scene.workspace.id) != .connected }
            #expect(try job(scene).status == .running)
            scene.workspace.shut(false)
            await eventually { scene.model.remoteStatus(of: scene.workspace.id) == .connected }
        }
        scene.workspace.write("built", ending: "exit")
        await eventually { scene.model.rest.server?.jobs.last?.status == .done }
        #expect(scene.workspace.commands == ["make all"])
    }

    @Test func thereAreOnlySoMany() async throws {
        let scene = try await ServerScene(Array(repeating: [start], count: 4) + [[.text("Enough.")]])
        defer { scene.end() }
        await scene.send("Build it all")
        for _ in 0..<3 {
            let card = try await scene.waiting()
            #expect(await scene.answer(card, true) == taken)
            await eventually { scene.card(card)?.status == .done }
        }
        #expect(await scene.ended() == .done)
        #expect(scene.workspace.commands.count == 3)
    }

    /// A Mac's teammate still cannot leave one going away from it: nobody would be there when it ends.
    @Test func aMacDoesNotStartOne() {
        #expect(DestinationPolicy.remoteTools.isDisjoint(with: DestinationPolicy.serverTools))
        #expect(AppModel.remoteTools(for: Agent(name: "A", providerID: UUID(), model: "m")).allSatisfy { !"\($0.parameters)".contains("background") })
    }
}
