import Foundation

/// Long work a teammate left going in its workspace (ADR 0038, 0078). It runs there, not in the server, so it goes
/// on while the server starts again: the server finds it by its id, and never starts it a second time.
public struct ServerJob: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// It was sent, and nobody has said yet that it is running.
        case starting
        case running
        case done
        case stopped
        /// It never started.
        case failed
        /// The workspace started again and took it with it, or the state came from a copy.
        case lost
    }

    /// The step that started it.
    public let id: UUID
    public let agentID: UUID
    let workspaceID: UUID
    /// The run of the workspace it is in. In another one it does not exist.
    let boot: String
    public let command: String
    public let startedAt: Date
    public var status = Status.starting
    public var endedAt: Date?
    public var exitCode: Int?
    /// Who or what stopped it, in a few words.
    var stoppedBy: String?
    /// Somebody asked for it to stop. It has stopped when the workspace says so, and until then it is asked again.
    var stopAsked: Bool?
    /// Whether its teammate has heard that it ended and finished the work. Nil while it goes on.
    var wasTold: Bool?
    /// A brain has answered with its end in front during the open run; kept until the run closes done.
    var wasHeard: Bool?

    public var isStopping: Bool { isGoing && stopAsked == true }
    public var isGoing: Bool { status == .starting || status == .running }

    /// Short, for a model and a person to say back.
    public var name: String { "j-" + id.uuidString.prefix(8).lowercased() }

    func line(at now: Date) -> String {
        let took = Jobs.duration((endedAt ?? now).timeIntervalSince(startedAt))
        let state = switch status {
        case .starting: "starting"
        case .running: "running for \(took)" + (isStopping ? ", asked to stop and not confirmed yet" : "")
        case .done: "finished with exit code \(exitCode ?? -1) after \(took)"
        case .stopped: "\(stoppedBy ?? "stopped") after \(took)"
        case .failed: "did not start"
        case .lost: "lost: its workspace started again after \(took), and it may not have finished"
        }
        return "\(name) · `\(command)` · \(state)"
    }
}

extension AppModel {
    static let mostEndedJobs = 100

    func serverJobs(of agentID: UUID) -> [ServerJob] { rest.server?.jobs.filter { $0.agentID == agentID } ?? [] }

    private func changeJob(_ id: UUID, _ change: (inout ServerJob) -> Void) {
        guard let index = rest.server?.jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&state.server!.jobs[index])
    }

    /// Written down before it is sent, so that whatever happens next there is something to look for.
    func noteJob(_ step: PreparedStep, of agentID: UUID, in place: RemoteDestination, boot: String?) {
        guard isServer, case let .start(line)? = step.wire, let boot else { return }
        state.server?.jobs.append(ServerJob(
            id: step.id, agentID: agentID, workspaceID: place.workspaceID, boot: boot, command: line, startedAt: clock()
        ))
        // A pending ending belongs to the next answer, even when another teammate fills the history.
        let ended = Set((rest.server?.jobs ?? []).filter { !$0.isGoing && $0.wasTold != false }
            .dropLast(Self.mostEndedJobs).map(\.id))
        if !ended.isEmpty { state.server?.jobs.removeAll { ended.contains($0.id) } }
    }

    /// Asks each workspace how the jobs in it are, and to end the ones somebody stopped. It never starts one.
    func lookAtJobs() async {
        for job in rest.server?.jobs ?? [] where job.isGoing {
            guard remoteStatuses[job.workspaceID] == .connected, let session = remoteSessions[job.workspaceID] else { continue }
            guard session.boot == job.boot else {
                end(job, as: .lost)
                continue
            }
            // Until it is known whether it was sent, there is nothing to look for.
            if job.status == .starting, isInDoubt(job.id, of: job.agentID) { continue }
            do {
                // Asked as often as it takes: ending one that ended changes nothing, and says how it did.
                let told = job.isStopping ? try await session.connection.endJob(job.id, boot: session.boot)
                    : try await session.connection.job(job.id, boot: session.boot, since: .max)
                take(told, for: job)
            } catch RemoteError.remote(code: "missing", _) {
                end(job, as: job.status == .starting ? .failed : .lost)
            } catch let error as RemoteError {
                // It started again, or cannot be reached: which of the two is known when it is connected to again.
                loseSession(job.workspaceID, session, because: error)
            } catch {}
        }
    }

    private func isInDoubt(_ step: UUID, of agentID: UUID) -> Bool {
        sentSteps(of: agentID).contains { $0.id == step && $0.fate == .asking }
    }

    func take(_ told: RemoteConnection.Job, for job: ServerJob) {
        guard told.isOver else {
            // Another poll or a stop may have settled this job while the request was in flight.
            if rest.server?.jobs.first(where: { $0.id == job.id })?.status == .starting {
                changeJob(job.id) { $0.status = .running }
                save()
            }
            return
        }
        end(job, as: told.ended == "exit" ? .done : .stopped, code: told.exitCode, by: told.ended == "timeout" ? "stopped at the time limit" : nil)
    }

    /// A job ended: its teammate hears of it at its next step. No answer is started for it (ADR 0038).
    private func end(_ job: ServerJob, as status: ServerJob.Status, code: Int? = nil, by: String? = nil) {
        guard let now = rest.server?.jobs.first(where: { $0.id == job.id }), now.isGoing else { return }
        let date = clock()
        changeJob(job.id) {
            ($0.status, $0.exitCode, $0.endedAt, $0.wasTold, $0.wasHeard) = (status, code, date, false, false)
            if let by { $0.stoppedBy = by }
        }
        state.server?.journal.record(.job, agent: job.agentID, subject: job.id, status: status.rawValue, at: clock())
        onServerEvent?("job", ["job": job.id.uuidString, "teammate": job.agentID.uuidString, "status": status.rawValue])
        saveBeforeItIsSeen()
    }

    /// Ends what a teammate left going. It is asked for; the workspace says when it is so.
    func endJobs(of agentID: UUID) {
        // Worked out first: the state cannot be read while it is being changed.
        let owner = "stopped by \(userName)"
        for job in serverJobs(of: agentID) where job.isGoing { changeJob(job.id) { ($0.stopAsked, $0.stoppedBy) = (true, owner) } }
        Task { [weak self] in await self?.lookAtJobs() }
    }

    /// The three tools about a teammate's own jobs. They read and stop its own work, so they never ask.
    func useServerJobs(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable { let job_id: String?; let wait_seconds: Int?; let since: Int? }
        let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))
        let own = serverJobs(of: agent.id)
        if call.name == "job_list" {
            return own.isEmpty ? "You have no background jobs." : own.map { $0.line(at: clock()) }.joined(separator: "\n")
        }
        let id = (arguments?.job_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let job = own.first(where: { $0.name == id }) else {
            return "Error: \(JobError.unknown(id, mine: own.map(\.name)).localizedDescription)"
        }
        let isKill = call.name == "job_kill"
        if isKill {
            guard job.isGoing else { return "Error: \(job.line(at: clock())). It already ended; nothing to stop." }
            changeJob(job.id) { ($0.stopAsked, $0.stoppedBy) = (true, "stopped by \(agent.name)") }
            saveBeforeItIsSeen()
        }
        let later = "The workspace cannot be reached now. \(job.name) may still be running there, and it is asked to stop as soon as it can be."
        guard let session = remoteSessions[job.workspaceID], remoteStatuses[job.workspaceID] == .connected else {
            return isKill ? later : "Error: the workspace cannot be reached now. The job may still be running there."
        }
        guard session.boot == job.boot else {
            end(job, as: .lost)
            jobOutputRead[agent.id, default: []].insert(job.id)
            return serverJobs(of: agent.id).first { $0.id == job.id }?.line(at: clock()) ?? "It is gone."
        }
        do {
            if isKill {
                take(try await session.connection.endJob(job.id, boot: session.boot), for: job)
            }
            let since = max(arguments?.since ?? 0, 0)
            var told = try await session.connection.job(job.id, boot: session.boot, since: since)
            for _ in 0..<min(max(arguments?.wait_seconds ?? 0, 0), Jobs.maxWait) where !told.isOver && told.output.isEmpty {
                try await pause(.seconds(1))
                told = try await session.connection.job(job.id, boot: session.boot, since: since)
            }
            take(told, for: job)
            // The tool result carries the ending into the next round; wait for the brain to answer and finish before
            // retiring `wasTold`, so a provider error or restart never loses it.
            if told.isOver { jobOutputRead[agent.id, default: []].insert(job.id) }
            let line = serverJobs(of: agent.id).first { $0.id == job.id }?.line(at: clock()) ?? job.line(at: clock())
            return [
                line + (told.cut ? "\n(What came before is no longer kept.)" : ""),
                "Cursor \(told.cursor): pass it as since to read only what comes next.",
                told.output.isEmpty ? "(no new output)" : told.output,
            ].joined(separator: "\n")
        } catch is CancellationError {
            return "Stopped."
        } catch {
            if let error = error as? RemoteError { loseSession(job.workspaceID, session, because: error) }
            return isKill ? later : "Error: \(error.localizedDescription)"
        }
    }

    /// What a teammate on a server can use: what it has in any remote workspace, and jobs, which need a server that
    /// is there when they end.
    static func serverTools(for agent: Agent) -> [ToolSpec] {
        var asking = agent
        asking.fullAccess = false
        let command = workspaceTools(for: asking).first { $0.name == "run_command" }
        return remoteTools(for: agent).map { spec in
            guard spec.name == "run_command", let command else { return spec }
            return ToolSpec(name: spec.name, description: spec.description + """
             Work that takes longer than 10 minutes goes with background: it returns a job at once, which goes on by itself for up to 2 hours.
            """, parameters: command.parameters)
        } + jobTools
    }
}
