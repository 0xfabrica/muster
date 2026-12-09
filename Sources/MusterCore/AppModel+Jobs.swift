import Foundation

/// Jobs: long work a teammate runs in the background, its output and its end (ADR 0038).
extension AppModel {
    // MARK: Jobs

    /// The tools for a teammate's background jobs. They read and stop its own work, so they
    /// never ask; starting one is `run_command` with background, which does (ADR 0038).
    static let jobTools: [ToolSpec] = {
        func property(_ type: String, _ description: String) -> JSONValue {
            .object(["type": .string(type), "description": .string(description)])
        }
        let jobID = property("string", "The job's id, like job-1.")
        return [
            ToolSpec(
                name: "job_output",
                description: """
                Read a background job's output and whether it is still running. Without since you get \
                its last lines; with the cursor a previous read gave you, only what came after. Set \
                wait_seconds to wait for new output or the end instead of calling again and again.
                """,
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "job_id": jobID,
                        "wait_seconds": property("integer", "Wait up to this many seconds, up to \(Jobs.maxWait), for new output or the end."),
                        "since": property("integer", "The cursor from your last job_output call, to read only what came after it."),
                        "limit": property("integer", "How many lines, up to \(Jobs.maxLines); \(Jobs.defaultLines) if not set."),
                    ]),
                    "required": .array([.string("job_id")]),
                ])
            ),
            ToolSpec(
                name: "job_kill",
                description: "Stop one of your background jobs and everything it started.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object(["job_id": jobID]),
                    "required": .array([.string("job_id")]),
                ])
            ),
            ToolSpec(
                name: "job_list",
                description: "List your background jobs: running ones and those that ended in this session.",
                parameters: .object(["type": .string("object"), "properties": .object([:])])
            ),
        ]
    }()

    /// A job ended: its card says how, and its teammate hears of it, in the current answer when
    /// there is one, otherwise as a line in the chat. No answer is started for it.
    func jobEnded(_ job: Job, tail: String) {
        guard let cardID = job.cardID else { return }
        updateMessage(cardID, in: job.agentID) {
            if case .done(0) = job.status {
                $0.activity?.status = .done
            } else if case .stopped = job.status {
                $0.activity?.status = .done
            } else {
                $0.activity?.status = .failed
            }
            $0.activity?.jobEnding = job.ending
            $0.activity?.output = Retention.headTail(tail, limit: 2_000)
        }
        if jobEndsSeen.insert(job.id).inserted {
            if isStreaming(job.agentID) {
                jobNotices[job.agentID, default: []].append(
                    "Job \(job.line(at: clock())). Read it with job_output."
                )
            } else {
                var line = Activity(kind: .command, subject: job.command, status: .done, jobID: job.id)
                line.jobEnding = job.ending
                line.jobLine = true
                append(ChatMessage(role: .assistant, content: "", activity: line), to: job.agentID)
            }
        }
        save()
    }

    /// The person's Stop on a job's card or in the panel.
    public func stopJob(_ id: String) {
        jobs.kill(id, by: "Stopped by you")
    }

    /// Called when the app quits: no command of the person's outlives Muster.
    public func shutdownJobs() {
        jobs.shutdown()
    }

    func useJobs(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable {
            let job_id: String?
            let wait_seconds: Int?
            let since: Int?
            let limit: Int?
        }
        let arguments = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))
            ?? Arguments(job_id: nil, wait_seconds: nil, since: nil, limit: nil)
        let own = jobs.jobs(for: agent.id)
        if call.name == "job_list" {
            guard !own.isEmpty else { return "You have no background jobs." }
            return own.map { $0.line(at: clock()) }.joined(separator: "\n")
        }
        let id = (arguments.job_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // One teammate never sees another's jobs.
        guard let job = own.first(where: { $0.id == id }) else {
            return "Error: \(JobError.unknown(id, mine: own.map(\.id)).localizedDescription)"
        }
        if call.name == "job_kill" {
            guard job.isRunning else { return "Error: \(job.line(at: clock())). It already ended; nothing to stop." }
            jobs.kill(id, by: "Stopped by \(agent.name)")
            await jobs.settled(id, within: 3)
            jobEndsSeen.insert(id)
            return (jobs.job(id) ?? job).line(at: clock())
        }
        do {
            let read = try await jobs.output(
                id, of: agent.id, since: arguments.since,
                limit: arguments.limit ?? Jobs.defaultLines,
                wait: TimeInterval(min(max(arguments.wait_seconds ?? 0, 0), Jobs.maxWait))
            )
            if !read.job.isRunning { jobEndsSeen.insert(id) }
            let next = read.more
                ? "More output follows: call again with since \(read.cursor)."
                : "Cursor \(read.cursor): pass it as since to read only what comes next."
            return [read.job.line(at: clock()), next, read.text.isEmpty ? "(no new output)" : read.text]
                .joined(separator: "\n")
        } catch {
            return "Error: \(error.localizedDescription)"
        }
    }
}
