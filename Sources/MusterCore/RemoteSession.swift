import Foundation

/// A step in a remote workspace that did not end with an answer of its own (ADR 0077).
enum RemoteStepError: Error, Equatable, LocalizedError {
    case readFirst(String)
    case nothingToChange(String)
    case tooLargeToShow
    case cannotBeShown
    case badRange
    /// The other side says it never came, and it never will be done.
    case neverRan
    /// It was sent and nobody could be asked how it went. It can be asked again.
    case unconfirmed
    /// It was sent and how it went cannot be known any more.
    case unknown

    var errorDescription: String? {
        switch self {
        case let .readFirst(path): "Read \(path) first: a change is made to the version you read, and is shown against it."
        case let .nothingToChange(path): "\(path) already says that."
        case .tooLargeToShow: "That change is too long for a card to show whole, so it cannot be approved. Make it in smaller parts."
        case .badRange: "No file has that many lines. Ask for a smaller offset."
        case .cannotBeShown: "That change cannot be shown on a card, so it cannot be approved."
        case .neverRan: "The connection dropped before it arrived. It did not run, and it will not."
        case .unconfirmed: "The connection dropped and Muster could not ask how it ended. It may have run, and it was not tried again."
        case .unknown: "How it ended cannot be known: the workspace started again or no longer remembers. It may have run, and it was not tried again."
        }
    }
}

/// A connection the person opened to one remote workspace, for as long as the workspace's own process
/// lives. It turns workspace tools into requests, and makes sure a step is taken once: each has an id,
/// a lost answer is asked for and never sent again, and a file changes only from the version that was read.
final class RemoteSession: WorkspaceExecutor, @unchecked Sendable {
    let connection: RemoteConnection
    /// Which run of the workspace's process this is. A step approved for one is refused by the next.
    let boot: String
    /// Waits between questions about a step whose answer was lost.
    private let pause: @Sendable (Duration) async throws -> Void
    private let lock = NSLock()
    /// The files read here, whole, by path: what a change is made to and shown against.
    /// The path is by its bytes: two that only look the same are two files.
    private var files: [Data: (text: String, version: String)] = [:]
    private var order: [Data] = []

    static let largestPreview = 60_000
    static let filesKept = 64
    /// The most matches a search brings.
    static let matches = 100
    /// The commits a log brings unless it asks for another number.
    static let commits = 20

    init(connection: RemoteConnection, boot: String, pause: @escaping @Sendable (Duration) async throws -> Void) {
        self.connection = connection
        self.boot = boot
        self.pause = pause
    }

    // MARK: Before the yes

    /// What was asked for with every gap filled in and every limit applied. The workspace takes it to the
    /// letter: it trims and guesses nothing.
    private static func asSent(_ operation: WorkspaceOperation) throws -> WorkspaceOperation {
        func trimmed(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        switch operation {
        case let .find(pattern, path, limit):
            return .find(pattern: trimmed(pattern) ?? "", path: path, limit: min(max(limit, 1), 1_000))
        case let .search(pattern, path, glob, filesOnly, context):
            return .search(
                pattern: pattern, path: path, glob: trimmed(glob), filesOnly: filesOnly, context: filesOnly ? 0 : min(max(context, 0), 5)
            )
        case let .read(path, offset, limit):
            let (first, count) = (max(offset, 1), max(limit, 1))
            // Its last line has to be a number too, or no card can say what it shows.
            guard !first.addingReportingOverflow(count - 1).overflow else { throw RemoteStepError.badRange }
            return .read(path: path, offset: first, limit: count)
        case let .git(view, path, ref, limit):
            return .git(view, path: path?.isEmpty == true ? nil : path, ref: trimmed(ref), limit: min(max(limit ?? commits, 1), 100))
        case .list, .write, .edit, .command, .job:
            return operation
        }
    }

    /// Says exactly what would be done, without asking the workspace anything.
    func prepare(_ operation: WorkspaceOperation) throws -> PreparedStep {
        // The card, its line and the request are all made from this one, so they cannot differ.
        let operation = try Self.asSent(operation)
        switch operation {
        case let .list(path): return PreparedStep(operation, wire: .list(path: path))
        case let .find(pattern, path, limit): return PreparedStep(operation, wire: .find(pattern: pattern, path: path, limit: limit))
        case let .read(path, _, _): return PreparedStep(operation, wire: .read(path: path))
        case let .search(pattern, path, glob, filesOnly, context):
            return PreparedStep(operation, wire: .search(
                pattern: pattern, path: path, glob: glob, filesOnly: filesOnly, context: context, limit: Self.matches
            ))
        case let .git(view, path, ref, limit):
            return PreparedStep(operation, wire: .git(view, path: path, ref: ref, limit: limit ?? Self.commits))
        case let .command(line, timeout): return PreparedStep(operation, wire: .command(line, timeout: timeout))
        case let .job(line): return PreparedStep(operation, wire: .start(line))
        case let .write(path, content):
            return try change(operation, at: path, from: known(path), to: content)
        case let .edit(path, edits):
            guard let known = known(path) else { throw RemoteStepError.readFirst(path) }
            let (text, result) = try Workspace.applying(edits, to: known.text, path: path)
            var step = try change(operation, at: path, from: known, to: text)
            step.summary = result.summary
            return step
        }
    }

    private func change(
        _ operation: WorkspaceOperation, at path: String, from known: (text: String, version: String)?, to text: String
    ) throws -> PreparedStep {
        if let known, known.text.isSameBytes(as: text) { throw RemoteStepError.nothingToChange(path) }
        var step = PreparedStep(operation, wire: .write(path: path, content: text, expect: known?.version))
        step.before = known?.text
        step.after = text
        step.preview = try Self.preview(from: known?.text, to: text)
        return step
    }

    /// Putting a file back as it was before a step, if it is still as that step left it.
    static func restoring(_ path: String, to before: String?, from after: String) throws -> PreparedStep {
        let version = RemoteConnection.version(of: after)
        var step = PreparedStep(
            .write(path: path, content: before ?? ""),
            wire: before.map { .write(path: path, content: $0, expect: version) } ?? .remove(path: path, expect: version)
        )
        (step.before, step.after) = (after, before)
        step.preview = try preview(from: after, to: before)
        return step
    }

    /// Nil is no file, which is not the same as an empty one.
    private static func preview(from old: String?, to new: String?) throws -> String {
        guard old?.isEmpty != false, new?.isEmpty != false else { return try difference(from: old ?? "", to: new ?? "") }
        switch (old, new) {
        case (nil, _?): return "(a new file with nothing in it)"
        case (_?, nil): return "(removes a file with nothing in it)"
        default: throw RemoteStepError.cannotBeShown
        }
    }

    private static func difference(from old: String, to new: String) throws -> String {
        // Looked at before it is worked out, since working out a long one takes long too.
        guard old.utf8.count + new.utf8.count <= 4_000_000 else { throw RemoteStepError.tooLargeToShow }
        let diff = UnifiedDiff.make(from: old, to: new)
        guard diff.utf8.count <= largestPreview else { throw RemoteStepError.tooLargeToShow }
        // A change with nothing to show for it is not asked about as if it were none.
        guard !diff.isEmpty else { throw RemoteStepError.cannotBeShown }
        return diff
    }

    // MARK: After the yes

    func perform(_ operation: WorkspaceOperation) async throws -> WorkspaceOutcome { try await perform(prepare(operation)) }

    func perform(_ step: PreparedStep) async throws -> WorkspaceOutcome {
        guard let wire = step.wire else { throw RemoteError.badAnswer }
        guard wire.changesSomething else {
            return outcome(of: step, try await connection.perform(wire, boot: boot, id: step.id))
        }
        do {
            return outcome(of: step, try await connection.perform(wire, boot: boot, id: step.id))
        } catch let error as RemoteError where !error.leavesDoubt {
            throw error
        } catch is CancellationError {
            // Hanging up asks it to stop. Whether it did is for `fate` to say, not for us.
            throw CancellationError()
        } catch {
            return try await settled(step)
        }
    }

    /// Finds out how a step went after its answer was lost. It only ever asks.
    private func settled(_ step: PreparedStep) async throws -> WorkspaceOutcome {
        for wait in [0, 1, 2, 4, 8] {
            if wait > 0 { try await pause(.seconds(wait)) }
            switch await fate(of: step) {
            case let .ended(outcome): return outcome
            case let .refused(error): throw error
            case .never: throw RemoteStepError.neverRan
            case .unknown: throw RemoteStepError.unknown
            case .running, .unreachable: continue
            }
        }
        throw RemoteStepError.unconfirmed
    }

    enum Fate {
        case running
        case ended(WorkspaceOutcome)
        case refused(RemoteError)
        case never
        case unknown
        case unreachable
    }

    /// How a step went, as the workspace remembers it. One it never saw is called off by asking, so
    /// `never` stays true even if the request is still on its way.
    func fate(of step: PreparedStep) async -> Fate {
        guard let wire = step.wire else { return .unknown }
        do {
            switch try await connection.status(of: step.id, boot: boot) {
            case .running: return .running
            case .never: return .never
            case .forgotten: return .unknown
            case let .refused(error): return .refused(error)
            case let .done(result):
                // It says it is done and not what came of it. That is no answer, so it is asked again.
                return result.isWhole(for: wire) ? .ended(outcome(of: step, result)) : .unreachable
            }
        } catch RemoteError.remote(code: "restarted", _) {
            return .unknown
        } catch {
            return .unreachable
        }
    }

    // MARK: Files

    /// `./a//b` and `/root/a/b` are `a/b`. Links are not looked through: the version sees to that.
    private func key(_ path: String) -> Data {
        var path = path
        if path == connection.workspace.root || path.hasPrefix(connection.workspace.root + "/") {
            path.removeFirst(connection.workspace.root.count)
        }
        return Data(path.split(separator: "/").filter { $0 != "." }.joined(separator: "/").utf8)
    }

    private func known(_ path: String) -> (text: String, version: String)? { lock.withLock { files[key(path)] } }

    private func remember(_ path: String, _ text: String?, version: String?) {
        lock.withLock {
            let key = key(path)
            order.removeAll { $0 == key }
            files[key] = nil
            guard let text, let version else { return }
            files[key] = (text, version)
            order.append(key)
            if order.count > Self.filesKept { files[order.removeFirst()] = nil }
        }
    }

    private func outcome(of step: PreparedStep, _ result: RemoteConnection.Result) -> WorkspaceOutcome {
        switch step.operation {
        case .job:
            return WorkspaceOutcome("Started job j-\(step.id.uuidString.prefix(8).lowercased()). It goes on by itself. Read it with job_output.")
        case .list:
            let lines = (result.entries ?? []).map { entry in
                entry.kind == "folder" ? entry.name + "/" : entry.kind == "link" ? "\(entry.name)  (link)" : "\(entry.name)  (\(entry.size) bytes)"
            }
            return WorkspaceOutcome(lines.isEmpty ? "(empty)" : lines.joined(separator: "\n") + (result.cut == true ? "\n… (more left out)" : ""))
        case .find, .search:
            let isFind = if case .find = step.operation { true } else { false }
            let lines = result.lines ?? []
            return WorkspaceOutcome(lines.isEmpty ? (isFind ? "No matching files." : "No matches.")
                : lines.joined(separator: "\n") + (result.cut == true ? "\n… (stopped at \(lines.count))" : ""))
        case let .read(path, offset, limit):
            remember(path, result.text, version: result.version)
            return WorkspaceOutcome(Workspace.slice(result.text ?? "", offset: offset, limit: limit))
        case .git:
            return WorkspaceOutcome(result.text ?? "")
        case let .write(path, _), let .edit(path, _):
            remember(path, step.after, version: result.version)
            return WorkspaceOutcome(step.summary ?? (step.after == nil ? "Removed." : "Saved \(result.bytes ?? 0) bytes."), shown: step.preview)
        case let .command(_, timeout):
            return WorkspaceOutcome(CommandResult(
                output: (result.output ?? "") + (result.cut == true ? "\n… (output stopped at 1 MB)" : ""),
                exitCode: Int32(clamping: result.exitCode ?? -1), timedOut: result.ended == "timeout", timeout: timeout,
                stopped: result.ended == "stopped"
            ))
        }
    }
}
