import Foundation

/// A background step and the job it starts share a UUID, but their results arrive independently.
enum ServerNotice: Hashable {
    case step(UUID)
    case job(UUID)
}

/// What became of a step, for the teammate that asked for it (ADR 0078). It is written in the change that settles the step
/// and kept until a brain has answered with it in front and the work is over, so neither a card that is gone, a
/// conversation too long to show, nor another restart leaves the teammate not knowing what it did.
public struct StepReport: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case done
        /// It ran and went wrong: a command that did not end in 0, ran out of time or was stopped.
        case failed
        /// The workspace would not do it.
        case refused
        /// It never got there, or was too late.
        case notRun
        /// The owner said no.
        case denied
        /// Nobody could say, and the owner said to go on.
        case unknown

        fileprivate var words: String {
            switch self {
            case .done: "It ran once and it is done."
            case .failed: "It ran once and did not end well."
            case .refused: "The workspace refused it. It did not run."
            case .notRun: "It did not run, and it will not."
            case .denied: "The owner said no. It did not run."
            case .unknown: "It may have run: nobody can say. The owner was told, and said to go on."
            }
        }
    }

    /// The step's id in the workspace.
    public let id: UUID
    public let agentID: UUID
    public let runID: UUID?
    let cardID: UUID
    /// The tool and what it was called with, as far as is needed to know which step this was.
    let call: ToolCall
    public let outcome: Outcome
    /// What came back, shortened and with no key in it.
    public let text: String
    public let exitCode: Int?
    public let at: Date
    /// It was found out later, not told at once in the answer that asked for it.
    let isRecovered: Bool
    /// A brain has answered with it in front.
    var isDelivered = false

    static let longest = 4_000
    static let kept = 100
    static let headingPrefix = "[Step "
    static let callIDPrefix = "step_"

    fileprivate var heading: String { "\(Self.headingPrefix)\(id.uuidString.lowercased())" }

    /// As a tool's result, which is what it is: words from a workspace, not from the owner or from Muster.
    var turns: [ChatTurn] {
        [
            ChatTurn(role: .assistant, content: nil, toolCalls: [call]),
            .toolResult(for: call, """
            \(heading), found out \(isRecovered ? "after its answer was lost" : "before"). \(outcome.words) Do not do it again without looking.]
            \(text)
            """),
        ]
    }
}

/// How a step ended, on its way to a report.
struct StepEnding {
    let outcome: StepReport.Outcome
    let text: String
    var exitCode: Int?

    init(_ outcome: StepReport.Outcome, _ text: String) { (self.outcome, self.text) = (outcome, text) }

    init(_ command: CommandResult) {
        let ended = !command.timedOut && !command.stopped
        self.init(ended && command.exitCode == 0 ? .done : .failed, command.summary)
        exitCode = ended ? Int(command.exitCode) : nil
    }

    /// For an error that says that the step was not done.
    init(_ error: Error) {
        let outcome: StepReport.Outcome = if case .remote? = error as? RemoteError { .refused }
            else if error is RemoteError || error as? RemoteStepError == .neverRan { .notRun } else { .failed }
        self.init(outcome, error.localizedDescription)
    }
}

extension RemoteConnection.Operation {
    /// The call a teammate would know this step by. A file's text is left out: it is in the workspace.
    func asCall(_ id: UUID) -> ToolCall? {
        let (name, fields): (String, [String: JSONValue])
        switch self {
        case let .command(line, _): (name, fields) = ("run_command", ["command": .string(Retention.headTail(line, limit: StepReport.longest))])
        case let .start(line): (name, fields) = ("run_command", ["command": .string(Retention.headTail(line, limit: StepReport.longest)), "background": .bool(true)])
        case let .write(path, _, expect): (name, fields) = (expect == nil ? "write_file" : "edit_file", ["path": .string(path)])
        case let .remove(path, _): (name, fields) = ("write_file", ["path": .string(path)])
        case .list, .find, .search, .read, .git: return nil
        }
        guard let data = try? JSONEncoder.request.encode(JSONValue.object(fields)) else { return nil }
        return ToolCall(id: StepReport.callIDPrefix + id.uuidString.prefix(8).lowercased(), name: name, arguments: String(decoding: data, as: UTF8.self))
    }
}

extension AppModel {
    func reports(of agentID: UUID) -> [StepReport] { rest.server?.reports?.filter { $0.agentID == agentID } ?? [] }

    /// Part of whatever settles the step. A later one about the same step takes its place.
    func report(_ ending: StepEnding, step: UUID, card: UUID, call: ToolCall, of agentID: UUID, recovered: Bool) {
        guard isServer else { return }
        let report = StepReport(
            id: step, agentID: agentID, runID: openRun(of: agentID)?.id, cardID: card, call: call, outcome: ending.outcome,
            text: Retention.headTail(redactedSecrets(ending.text), limit: StepReport.longest), exitCode: ending.exitCode, at: clock(),
            isRecovered: recovered
        )
        var all = rest.server?.reports ?? []
        all.removeAll { $0.id == step }
        all.append(report)
        // Evict delivered first, then non-recovered undelivered, and finally recovered undelivered (blocking so nothing
        // is silently lost) so reports never grow without bound.
        var extra = all.count { $0.agentID == agentID } - StepReport.kept
        if extra > 0 {
            all.removeAll { each in
                guard extra > 0, each.agentID == agentID, each.isDelivered else { return false }
                extra -= 1
                return true
            }
        }
        if extra > 0 {
            all.removeAll { each in
                guard extra > 0, each.agentID == agentID, !each.isRecovered else { return false }
                extra -= 1
                return true
            }
        }
        var droppedRecovered = false
        if extra > 0 {
            all.removeAll { each in
                guard extra > 0, each.agentID == agentID else { return false }
                extra -= 1
                droppedRecovered = true
                return true
            }
        }
        state.server?.reports = all
        if droppedRecovered, block(of: agentID) == nil {
            if state.server?.blocks == nil { state.server?.blocks = [:] }
            state.server?.blocks?[agentID] = TeammateBlock(
                why: "Too many step outcomes piled up before the model could read them. Look at how things are there, then write to go on or say `unblock`.",
                at: clock(), runID: openRun(of: agentID)?.id
            )
        }
    }

    /// Cards whose reports are about to be delivered as tool results, so the conversation does not also show their
    /// untrusted output inside an assistant turn.
    func omittedCardIDs(for agentID: UUID, showing shown: Set<UUID>) -> Set<UUID> {
        guard isServer else { return [] }
        return Set(reports(of: agentID).compactMap { report in
            (report.isRecovered && !report.isDelivered && shown.contains(report.cardID)) ? report.cardID : nil
        })
    }

    /// What a teammate has to hear before it goes on, as turns, and the ids of it. At the start of an answer, everything of
    /// its open work that the conversation does not show; after that, only what was found out since.
    func news(
        for agentID: UUID, showing shown: Set<UUID>?, told: inout Set<ServerNotice>, shownByCard: inout Set<ServerNotice>
    ) -> [ChatTurn] {
        guard isServer else { return [] }
        var turns: [ChatTurn] = []
        for report in reports(of: agentID) where !told.contains(.step(report.id)) {
            let isNew = report.isRecovered && !report.isDelivered
            if isNew || shown?.contains(report.cardID) == false {
                turns += report.turns
                told.insert(.step(report.id))
                shownByCard.remove(.step(report.id))
            } else if shown?.contains(report.cardID) == true {
                shownByCard.insert(.step(report.id))
            }
        }
        for job in serverJobs(of: agentID) where job.wasTold == false && !told.contains(.job(job.id)) {
            turns.append(ChatTurn(role: .user, content: "[Muster harness] Job \(job.line(at: clock())). Read it with job_output."))
            told.insert(.job(job.id))
        }
        return turns
    }

    /// The ones of `told` that are really in what a brain is about to be sent. Making room can take a result or a job
    /// notice out, and one that was taken out has not been heard.
    func heard(_ told: Set<ServerNotice>, in turns: [ChatTurn], by agentID: UUID) -> Set<ServerNotice> {
        guard isServer, !told.isEmpty else { return [] }
        var present: Set<ServerNotice> = []
        for report in reports(of: agentID) where told.contains(.step(report.id)) {
            if turns.contains(where: { $0.role == .tool && $0.content?.hasPrefix(report.heading) == true }) {
                present.insert(.step(report.id))
            }
        }
        for job in serverJobs(of: agentID) where told.contains(.job(job.id)) && job.wasTold == false {
            let ending = job.line(at: clock())
            let harnessPrefix = "[Muster harness] Job \(ending)."
            let inHarness = turns.contains { $0.role == .user && $0.content?.hasPrefix(harnessPrefix) == true }
            let inTool = turns.contains { $0.role == .tool && $0.content?.hasPrefix(ending) == true }
            if inHarness || inTool { present.insert(.job(job.id)) }
        }
        return present
    }

    /// A brain answered with these in front. They stay until the work is over: a restart before that starts from them again.
    func delivered(_ ids: Set<ServerNotice>, to agentID: UUID) {
        guard isServer, !ids.isEmpty else { return }
        var changed = false
        var reports = rest.server?.reports ?? [], jobs = rest.server?.jobs ?? []
        for index in reports.indices where reports[index].agentID == agentID && ids.contains(.step(reports[index].id)) && !reports[index].isDelivered {
            reports[index].isDelivered = true
            changed = true
        }
        for index in jobs.indices where jobs[index].agentID == agentID && ids.contains(.job(jobs[index].id)) && jobs[index].wasTold == false && jobs[index].wasHeard != true {
            jobs[index].wasHeard = true
            changed = true
        }
        guard changed else { return }
        state.server?.reports = reports
        state.server?.jobs = jobs
        save()
    }

    /// The work is over and its teammate has said what it had to say of it.
    func dropDeliveredReports(of agentID: UUID) {
        state.server?.reports?.removeAll { $0.agentID == agentID && $0.isDelivered }
        guard let jobs = rest.server?.jobs else { return }
        for index in jobs.indices where jobs[index].agentID == agentID && jobs[index].wasTold == false && jobs[index].wasHeard == true {
            state.server?.jobs[index].wasTold = true
            state.server?.jobs[index].wasHeard = nil
        }
    }

    /// The work ended without finishing cleanly: any job ending heard in it stays to be told on the next run.
    func resetHeardJobs(of agentID: UUID) {
        guard let jobs = rest.server?.jobs else { return }
        for index in jobs.indices where jobs[index].agentID == agentID && jobs[index].wasHeard == true {
            state.server?.jobs[index].wasHeard = false
        }
    }
}
