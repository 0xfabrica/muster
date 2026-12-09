import Foundation
import Observation

/// Long work a teammate started in the background: a dev server, a watcher, a slow build
/// (ADR 0038). It runs under the same fence and approval as any command, belongs to the teammate
/// that started it, and never outlives the app.
public struct Job: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case running
        /// Ended on its own, with this exit code.
        case done(Int32)
        /// Stopped before it ended; `stoppedBy` says by whom.
        case stopped
        /// Could not start.
        case failed(String)
    }

    /// Short and stable, so the model and the person can say it back: "j-3f2a".
    public let id: String
    public let agentID: UUID
    public let command: String
    public let startedAt: Date
    public var status: Status = .running
    public var endedAt: Date?
    /// Who or what stopped it, in a few words for its card: "Stopped by you".
    public var stoppedBy: String?
    /// The chat card that shows it.
    public let cardID: UUID?

    public var isRunning: Bool { status == .running }

    /// How it ended, in a few words for its card: "Finished · exit 0", "Stopped by you".
    public var ending: String? {
        switch status {
        case .running: nil
        case let .done(code): "Finished · exit \(code)"
        case .stopped: stoppedBy ?? "Stopped"
        case .failed: "Could not start"
        }
    }

    /// One line the model reads about it.
    public func line(at now: Date) -> String {
        let took = Jobs.duration((endedAt ?? now).timeIntervalSince(startedAt))
        let state = switch status {
        case .running: "running for \(took)"
        case let .done(code): "finished with exit code \(code) after \(took)"
        case .stopped: "\((stoppedBy ?? "stopped").lowercased()) after \(took)"
        case let .failed(why): "could not start: \(why)"
        }
        return "\(id) · `\(command)` · \(state)"
    }
}

/// What `job_output` hands back: the job as it is now, the slice of output, and where to read on.
public struct JobRead: Sendable {
    public var job: Job
    public var text: String
    /// Byte offset to pass as `since` next time.
    public var cursor: Int
    /// More output already waits after the cursor.
    public var more: Bool
}

public enum JobError: Error, Equatable, LocalizedError {
    case capped(String)
    case unfenced(String)
    case unknown(String, mine: [String])
    case gone(String)

    public var errorDescription: String? {
        switch self {
        case let .capped(why), let .unfenced(why): why
        case let .unknown(id, mine):
            "You have no job called \(id.isEmpty ? "that" : id)." + (mine.isEmpty ? "" : " Yours: \(mine.joined(separator: ", ")).")
        case let .gone(id): "The output of \(id) is gone: it was cleaned up. Its card in the chat still shows how it ended."
        }
    }
}

public enum Jobs {
    /// At most this many running jobs per teammate, and in the whole app.
    public static let perTeammate = 3
    public static let perApp = 8
    /// A job that runs this long is stopped.
    public static let wallClock: TimeInterval = 2 * 60 * 60
    /// The longest one `job_output` call waits.
    public static let maxWait = 120
    /// Lines one `job_output` call returns at most, and by default.
    public static let maxLines = 1_000
    public static let defaultLines = 200

    /// Why another job cannot start now, or nil when it can.
    public static func refusal(starting agentID: UUID, among jobs: [Job]) -> String? {
        let running = jobs.filter(\.isRunning)
        let own = running.filter { $0.agentID == agentID }
        if own.count >= perTeammate {
            return "You already run \(own.count) jobs (\(own.map(\.id).joined(separator: ", "))), the most one teammate may. Stop one with job_kill first."
        }
        if running.count >= perApp {
            return "Muster already runs \(running.count) background jobs, the most it allows at once. Stop one of yours with job_kill, or wait for one to end."
        }
        return nil
    }

    /// Reads whole lines from `data`, which starts at byte `start` of the output: at most `limit`
    /// of them. A last line with no newline yet waits for the rest while the job runs.
    static func lines(_ data: Data, from start: Int, limit: Int, complete: Bool) -> (text: String, cursor: Int, more: Bool) {
        var lines: [Data] = []
        var position = data.startIndex
        while lines.count < limit, position < data.endIndex {
            guard let newline = data[position...].firstIndex(of: UInt8(ascii: "\n")) else {
                if complete {
                    lines.append(data[position...])
                    position = data.endIndex
                }
                break
            }
            lines.append(data[position..<newline])
            position = newline + 1
        }
        let text = lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        return (text, start + (position - data.startIndex), position < data.endIndex)
    }

    /// The last `limit` whole lines of `data`, which ends the output; `skipsFirst` drops a line cut
    /// off by where the read began.
    static func tail(_ data: Data, limit: Int, skipsFirst: Bool) -> String {
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        if skipsFirst, !lines.isEmpty { lines.removeFirst() }
        if lines.last == "" { lines.removeLast() }
        return lines.suffix(limit).joined(separator: "\n")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole)s" }
        if whole < 3_600 { return "\(whole / 60)m \(whole % 60)s" }
        return "\(whole / 3_600)h \(whole % 3_600 / 60)m"
    }

    static func newID(taken: Set<String>) -> String {
        while true {
            let id = "j-" + String(format: "%04x", UInt16.random(in: .min ... .max))
            if !taken.contains(id) { return id }
        }
    }
}

/// The background jobs of this session (ADR 0038). It starts them through `CommandRunner`, keeps
/// their output in a file each, stops them on request, at the wall clock and at quit, and says
/// when one ends. Approvals are not its business: the tool call that asked for a job got one.
@MainActor
@Observable
public final class JobRegistry {
    /// Running and ended, oldest first.
    public private(set) var all: [Job] = []
    /// Called once for every job that ends, however it ends, with the last of what it printed.
    @ObservationIgnored public var onFinish: ((Job, String) -> Void)?
    @ObservationIgnored private var commands: [String: RunningCommand] = [:]
    @ObservationIgnored private var files: [String: URL] = [:]
    @ObservationIgnored private var walls: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let folder: (UUID) -> URL
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let wallClock: TimeInterval

    /// `folder` is where a teammate's job output files go: Muster's own spill folder.
    public init(folder: @escaping (UUID) -> URL, clock: @escaping () -> Date = Date.init, wallClock: TimeInterval = Jobs.wallClock) {
        self.folder = folder
        self.clock = clock
        self.wallClock = wallClock
    }

    public func jobs(for agentID: UUID) -> [Job] {
        all.filter { $0.agentID == agentID }
    }

    public func job(_ id: String) -> Job? {
        all.first { $0.id == id }
    }

    /// Starts `command` for a teammate. Throws, and starts nothing, past the caps or when the fence
    /// is needed and missing.
    /// `id` is for demos that show a known job; otherwise one is made up.
    @discardableResult
    public func start(
        _ command: String, in directory: URL, agentID: UUID, fenced: Bool, cardID: UUID? = nil, id: String? = nil
    ) throws -> Job {
        if let refusal = Jobs.refusal(starting: agentID, among: all) { throw JobError.capped(refusal) }
        if fenced, let refusal = CommandRunner.fenceRefusal { throw JobError.unfenced(refusal) }
        let id = id ?? Jobs.newID(taken: Set(all.map(\.id)))
        let file = folder(agentID).appendingPathComponent("job-\(id).log")
        var job = Job(id: id, agentID: agentID, command: command, startedAt: clock(), cardID: cardID)
        guard let running = CommandRunner.startJob(command, in: directory, fenced: fenced, output: OutputFile(url: file)) else {
            throw JobError.unfenced(CommandRunner.fenceRefusal ?? "The command sandbox is unavailable.")
        }
        files[id] = file
        if let failed = running.finished {
            job.status = .failed(failed.output)
            job.endedAt = clock()
            all.append(job)
            onFinish?(job, failed.output)
            return job
        }
        all.append(job)
        commands[id] = running
        Task { [weak self] in
            let result = await running.wait()
            self?.settle(id, result)
        }
        let wallClock = wallClock
        walls[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wallClock))
            guard !Task.isCancelled else { return }
            self?.kill(id, by: "Stopped at the \(Jobs.duration(wallClock)) limit")
        }
        return job
    }

    /// Reads a job's output: from `since` (a cursor a previous read returned) on, or its last lines.
    /// With `wait`, first waits up to that many seconds for new output or the end.
    public func output(_ id: String, of agentID: UUID, since: Int?, limit: Int, wait: TimeInterval = 0) async throws -> JobRead {
        let mine = jobs(for: agentID)
        guard mine.contains(where: { $0.id == id }) else { throw JobError.unknown(id, mine: mine.map(\.id)) }
        if wait > 0, let running = commands[id] {
            _ = await running.wait(upTo: wait, orOutputPast: since ?? running.buffer.received)
            if let result = running.finished { settle(id, result) }
        }
        guard let job = job(id) else { throw JobError.unknown(id, mine: mine.map(\.id)) }
        guard let file = files[id], let handle = try? FileHandle(forReadingFrom: file) else {
            throw JobError.gone(id)
        }
        defer { try? handle.close() }
        let size = Int((try? handle.seekToEnd()) ?? 0)
        let limit = min(max(limit, 1), Jobs.maxLines)
        if let since {
            let start = min(max(since, 0), size)
            try handle.seek(toOffset: UInt64(start))
            let data = (try? handle.read(upToCount: 4_000_000)) ?? Data()
            let read = Jobs.lines(data, from: start, limit: limit, complete: !job.isRunning)
            return JobRead(job: job, text: read.text, cursor: read.cursor, more: read.more)
        }
        let start = max(0, size - 400_000)
        try handle.seek(toOffset: UInt64(start))
        let data = (try? handle.readToEnd()) ?? Data()
        return JobRead(job: job, text: Jobs.tail(data, limit: limit, skipsFirst: start > 0), cursor: size, more: false)
    }

    /// Stops a job and everything it started. `by` is what its card says.
    public func kill(_ id: String, by: String) {
        guard let running = commands[id], let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].stoppedBy = by
        running.stop()
    }

    /// Waits up to `seconds` for a job to end, as a kill does before answering.
    public func settled(_ id: String, within seconds: TimeInterval) async {
        guard let running = commands[id] else { return }
        if let result = await running.wait(upTo: seconds) { settle(id, result) }
    }

    public func stopAll(for agentID: UUID, by: String) {
        for job in all where job.agentID == agentID && job.isRunning { kill(job.id, by: by) }
    }

    /// The app is quitting: everything stops now, with no later to wait for.
    public func shutdown() {
        for running in commands.values { running.stopNow() }
        for wall in walls.values { wall.cancel() }
        commands.removeAll()
        walls.removeAll()
    }

    /// Ended jobs leave the list; their cards stay in the chat.
    public func clearEnded(for agentID: UUID) {
        let gone = all.filter { $0.agentID == agentID && !$0.isRunning }.map(\.id)
        all.removeAll { gone.contains($0.id) }
        for id in gone { files[id] = nil }
    }

    private func settle(_ id: String, _ result: CommandResult) {
        guard let index = all.firstIndex(where: { $0.id == id }), all[index].isRunning else { return }
        commands[id] = nil
        walls.removeValue(forKey: id)?.cancel()
        all[index].endedAt = clock()
        all[index].status = result.stopped || all[index].stoppedBy != nil ? .stopped : .done(result.exitCode)
        onFinish?(all[index], result.output)
    }
}
