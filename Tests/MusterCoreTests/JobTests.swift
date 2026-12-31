import Foundation
@testable import MusterCore
import Testing

/// Background jobs at the registry, with real commands in a temporary folder (ADR 0038).
@MainActor
@Suite("Jobs", .serialized)
struct JobTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString)")
    let agentID = UUID()

    func registry() throws -> JobRegistry {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let logs = directory.appendingPathComponent("logs")
        return JobRegistry(folder: { logs.appendingPathComponent($0.uuidString) })
    }

    /// The runner is what these test; the fence has its own tests and may be missing here.
    func start(_ command: String, in jobs: JobRegistry) throws -> Job {
        try jobs.start(command, in: directory, agentID: agentID, fenced: false)
    }

    @Test(.needsAMac) func aBackgroundCommandReturnsAJobAndKeepsRunning() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = try registry()
        let job = try start("sleep 5", in: jobs)
        #expect(job.id.hasPrefix("j-") && job.id.count == 6)
        try await Task.sleep(for: .milliseconds(300))
        #expect(jobs.job(job.id)?.isRunning == true)
        jobs.stopAll(for: agentID, by: "Stopped by you")
        await jobs.settled(job.id, within: 3)
        #expect(jobs.job(job.id)?.status == .stopped)
    }

    @Test(.needsAMac) func jobOutputReadsOutputWhileItRuns() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = try registry()
        let job = try start("echo one; echo two; sleep 5", in: jobs)
        let read = try await jobs.output(job.id, of: agentID, since: 0, limit: 10, wait: 3)
        #expect(read.job.isRunning)
        #expect(read.text.hasPrefix("one"))
        // The cursor reads on from where the last read stopped, not from the start.
        let after = try await jobs.output(job.id, of: agentID, since: read.cursor, limit: 10)
        #expect(!after.text.contains("one"))
        jobs.shutdown()
    }

    @Test(.needsAMac) func jobOutputWaitsWithoutPolling() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = try registry()
        let job = try start("sleep 0.4; echo ready", in: jobs)
        let started = Date()
        let read = try await jobs.output(job.id, of: agentID, since: 0, limit: 10, wait: 10)
        #expect(read.text.contains("ready"))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test(.needsAMac) func jobOutputSeesTheExitCode() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = try registry()
        let job = try start("echo nearly; exit 3", in: jobs)
        await jobs.settled(job.id, within: 5)
        let read = try await jobs.output(job.id, of: agentID, since: nil, limit: 10)
        #expect(read.job.status == .done(3))
        #expect(read.text == "nearly")
        #expect(read.job.line(at: .now).contains("exit code 3"))
    }

    @Test(.needsAMac) func stoppingAJobKillsTheProcess() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = try registry()
        // A child of the job's shell must die with it.
        let job = try start("sleep 60 & echo $! > child.pid; wait", in: jobs)
        let pidFile = directory.appendingPathComponent("child.pid")
        await eventually { FileManager.default.fileExists(atPath: pidFile.path) && ((try? String(contentsOf: pidFile, encoding: .utf8)) ?? "").hasSuffix("\n") }
        let child = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        jobs.kill(job.id, by: "Stopped by you")
        await jobs.settled(job.id, within: 5)
        #expect(jobs.job(job.id)?.status == .stopped)
        #expect(jobs.job(job.id)?.ending == "Stopped by you")
        await eventually { kill(child, 0) != 0 }
        #expect(kill(child, 0) != 0)
    }

    @Test(.needsAMac) func jobsAreCappedPerTeammate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = try registry()
        for _ in 0..<Jobs.perTeammate { _ = try start("sleep 5", in: jobs) }
        #expect(throws: JobError.self) { _ = try start("sleep 5", in: jobs) }
        // Another teammate still has room.
        _ = try jobs.start("sleep 5", in: directory, agentID: UUID(), fenced: false)
        #expect(jobs.all.filter(\.isRunning).count == Jobs.perTeammate + 1)
        jobs.shutdown()
    }

    @Test(.needsAMac) func aJobStopsAtTheWallClock() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let jobs = JobRegistry(folder: { [directory] _ in directory }, wallClock: 0.3)
        let job = try start("sleep 30", in: jobs)
        await eventually { jobs.job(job.id)?.isRunning == false }
        #expect(jobs.job(job.id)?.status == .stopped)
        #expect(jobs.job(job.id)?.ending?.hasPrefix("Stopped at the") == true)
    }

    @Test func jobOutputForAnUnknownJobIsAToolError() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobs = try registry()
        let mine = try start("sleep 5", in: jobs)
        // Another teammate's job is as unknown as one that never was.
        await #expect(throws: JobError.unknown(mine.id, mine: [])) {
            _ = try await jobs.output(mine.id, of: UUID(), since: nil, limit: 10)
        }
        jobs.shutdown()
    }
}

/// Jobs through the harness: the approval, the tools, and what the model is told.
@MainActor
@Suite("Jobs in the harness", .serialized)
struct HarnessJobTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func model(_ provider: ScriptedProvider) -> AppModel {
        AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
    }

    /// Full access asks nothing, so a turn runs straight through.
    func trusted(_ model: AppModel) throws -> Agent {
        var agent = try #require(model.agents.first)
        agent.fullAccess = true
        model.updateAgent(agent)
        return agent
    }

    @Test func aDeniedBackgroundCommandCreatesNoJob() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"sleep 5","reason":"serve","background":true}"#)],
            [.text("Okay.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)
        model.send("serve it", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let card = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(card.id, approve: false)
        await model.waitForReply(agent.id)
        #expect(model.jobs.all.isEmpty)
        #expect(provider.received.last?.turns.last?.content?.contains("said no") == true)
    }

    @Test(.needsAMac) func theTeammateStartsReadsAndHearsTheEndOfAJob() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"echo booting; sleep 0.3; echo up","reason":"serve","background":true}"#)],
            // A foreground step long enough for the job to end in between.
            [call("run_command", #"{"command":"sleep 1.5","reason":"wait"}"#, id: "call_2")],
            [.text("It is up.")],
        ])
        let model = model(provider)
        let agent = try trusted(model)
        model.send("serve it", to: agent.id)
        await model.waitForReply(agent.id)

        let job = try #require(model.jobs.all.first)
        let started = try #require(provider.received[1].turns.last?.content)
        #expect(started.hasPrefix("Started job \(job.id)"))
        // The end arrived as a harness line without the teammate asking.
        let told = provider.received[2].turns.compactMap(\.content).filter { $0.hasPrefix("[Muster harness] Job \(job.id)") }
        #expect(told.count == 1)
        #expect(told.first?.contains("exit code 0") == true)
        let card = try #require(model.messages(for: agent.id).first { $0.activity?.jobID == job.id }?.activity)
        #expect(card.jobEnding == "Finished · exit 0")
        #expect(card.output?.contains("up") == true)
    }

    @Test(.needsAMac) func stoppingTheTeammateStopsItsJobs() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"sleep 30","reason":"watch","background":true}"#)],
            [.text("Watching.")],
        ])
        let model = model(provider)
        let agent = try trusted(model)
        model.send("watch", to: agent.id)
        await model.waitForReply(agent.id)
        let job = try #require(model.jobs.all.first)
        #expect(job.isRunning)

        model.stop(agent.id)
        await eventually { model.jobs.job(job.id)?.isRunning == false }
        #expect(model.jobs.job(job.id)?.ending == "Stopped by you")
        // It ended outside a turn: a line in the chat says so.
        await eventually { model.messages(for: agent.id).last?.activity?.jobLine == true }
        #expect(model.messages(for: agent.id).last?.activity?.jobLine == true)
    }

    @Test func jobToolsAnswerWithErrorsNotFailures() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("job_output", #"{"job_id":"j-0000"}"#)],
            [.text("No such job.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)
        model.send("check", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received.last?.turns.last?.content == "Error: You have no job called j-0000.")
        #expect(provider.received.first?.tools.map(\.name).contains("job_output") == true)
    }
}
