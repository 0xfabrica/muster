import Foundation

/// Where a step in a remote workspace was going to run and what became of it, on its card (ADR 0077).
public struct RemoteStep: Codable, Equatable, Sendable {
    public enum Fate: String, Codable, Sendable {
        /// It waits for the person, or never left.
        case notSent
        /// It was sent. While the card is not running, how it ended is still to be asked.
        case sent
        /// The workspace said how it ended.
        case known
        /// It can no longer be known.
        case unknown
    }

    /// The step's id there. It is taken once.
    public let id: UUID
    public let destination: RemoteDestination
    public let name: String
    /// `box.example.com:2222`, and the fingerprint the person trusted.
    public let server: String?
    public let fingerprint: String?
    /// The run of the workspace's process it was approved for.
    let boot: String?
    /// What an answer about it has to say. Nil for what changes nothing.
    var expects: RemoteExpectation?
    /// Everything it will do, from the step as it was worked out, not from how the teammate puts it.
    public var details: [Detail]?

    public struct Detail: Codable, Equatable, Hashable, Sendable {
        public let label: String
        public let value: String
    }
    public let expiresAt: Date
    /// The command or path as it is, with nothing hidden, or all of a search in a line, and the change it
    /// makes, whole.
    public let subject: String
    public let preview: String?
    public var fate: Fate

    /// How it ended can be asked for: it left, and nobody has said.
    public var canBeAsked: Bool { fate == .sent }
}

/// How a remote workspace stands in this run of Muster.
public enum RemoteStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    /// It was connected, or tried to, and this is what happened.
    case lost(String)
}

/// Steps in a remote workspace: each is shown whole, approved for one place, taken once, and asked
/// about when its answer is lost (ADR 0077).
extension AppModel {
    // MARK: Connecting

    public func remoteStatus(of workspaceID: UUID) -> RemoteStatus { remoteStatuses[workspaceID] ?? .disconnected }

    /// Signs in, checks the workspace and opens it to the teammates pointed at it, until the person
    /// closes it, something in it changes, or it is lost. Muster never does this by itself.
    public func connectRemoteWorkspace(_ id: UUID) async throws {
        guard let workspace = remoteWorkspace(id) else { throw DestinationError.missing }
        guard remoteStatuses[id] != .connecting else { throw RemoteError.alreadyConnecting }
        // Whatever was open is not any more, nor any card for it: if this fails there is no way in. A server
        // connects by itself when its workspace starts again, and its cards hold the step, not the connection.
        if !isServer { stopTeammates(in: id) }
        remoteSessions[id] = nil
        let attempt = UUID()
        remoteAttempts[id] = attempt
        remoteStatuses[id] = .connecting
        do {
            let connection = try remoteConnection(to: workspace)
            let boot = try await connection.verify()
            guard remoteWorkspace(id) == workspace, remoteAttempts[id] == attempt else { throw DestinationError.changed }
            remoteSessions[id] = RemoteSession(connection: connection, boot: boot, pause: pause)
            remoteStatuses[id] = .connected
        } catch {
            // One that was closed or changed meanwhile keeps what that left.
            if remoteAttempts[id] == attempt { remoteStatuses[id] = .lost(error.localizedDescription) }
            throw error
        }
        for agent in rest.agents where agent.destination.remote?.workspaceID == id { await askAboutSteps(of: agent.id) }
    }

    /// Closes it. What a teammate was doing there is asked to stop.
    public func disconnectRemoteWorkspace(_ id: UUID) {
        guard remoteSessions[id] != nil || remoteStatuses[id] != nil else { return }
        // Whoever was working there hears no from a workspace that is already closed.
        close(id)
        stopTeammates(in: id)
    }

    /// The open connection for exactly this destination: not for the same workspace set up differently.
    func remoteSession(for place: RemoteDestination) -> RemoteSession? {
        guard remoteStatuses[place.workspaceID] == .connected, let session = remoteSessions[place.workspaceID], session.connection.workspace.destination == place else { return nil }
        return session
    }

    /// What runs steps at `place`, or nil when nothing does.
    func executorThere(_ place: RemoteDestination) -> (any WorkspaceExecutor)? {
        if let remoteExecutor { return remoteExecutor(place) }
        return remoteSession(for: place)
    }

    /// The session a step was lost on, if it is still the one that is open.
    private func lose(_ place: RemoteDestination, _ session: RemoteSession?, because error: RemoteError) {
        loseSession(place.workspaceID, session, because: error)
    }

    func loseSession(_ id: UUID, _ session: RemoteSession?, because error: RemoteError) {
        guard error.closesTheWay, session != nil, remoteSessions[id] === session else { return }
        remoteSessions[id] = nil
        remoteStatuses[id] = .lost(error.localizedDescription)
    }

    // MARK: A teammate's step

    func useRemoteWorkspace(
        _ operation: WorkspaceOperation, showing activity: Activity, as agent: Agent, at place: RemoteDestination
    ) async -> String {
        if let problem = whyNothingRuns(at: .remote(place), for: agent.id) { return "Error: \(problem.localizedDescription)" }
        // What is still in doubt is cleared up first, so it is not done again over itself.
        await askAboutSteps(of: agent.id)
        do {
            guard let executor = executorThere(place) else { throw DestinationError.missing }
            let step = try executor.prepare(operation)
            return try await take(step, with: executor, showing: activity, agentID: agent.id, at: place).text
        } catch let error as NotTaken {
            return error.said
        } catch is CancellationError {
            return "Stopped."
        } catch {
            return "Error: \(error.localizedDescription)"
        }
    }

    /// The person said no, or it was too late for a yes.
    struct NotTaken: Error { let said: String }

    /// Shows a step, waits for its yes, checks that the yes still stands, and takes it. The card says how
    /// it ended whichever way it does.
    private func take(
        _ step: PreparedStep, with executor: any WorkspaceExecutor, showing activity: Activity, agentID: UUID, at place: RemoteDestination
    ) async throws -> WorkspaceOutcome {
        let workspace = remoteWorkspace(place.workspaceID)
        var activity = activity
        activity.remote = RemoteStep(
            id: step.id, destination: place, name: workspace?.name ?? "Remote",
            server: workspace?.endpoint.map { "\($0.host):\($0.port)" }, fingerprint: workspace?.hostKey?.fingerprint,
            boot: (executor as? RemoteSession)?.boot, expiresAt: clock().addingTimeInterval(remoteApprovalLifetime),
            subject: RemoteStep.subject(of: step.operation), preview: step.preview, fate: .notSent
        )
        activity.remote?.expects = step.wire.flatMap(RemoteExpectation.init)
        activity.remote?.details = RemoteStep.details(of: step)
        let shown = activity.remote!
        // Only a server's owner can let reads go without a card, and only reads (ADR 0078).
        let asks = step.wire?.changesSomething != false || rest.server?.readsFreely.contains(agentID) != true
        guard let card = await showCard(activity, to: agentID, asking: asks, step: step) else {
            if clock() >= shown.expiresAt {
                settle(shown: agentID, latest: shown.id, .failed, "Nobody answered in time, so it did not run.", fate: .notSent)
                throw NotTaken(said: "Error: nobody answered in time, so it did not run. Ask again when \(userName) is there.")
            }
            throw NotTaken(said: saidNo)
        }
        // The yes was for this step, in this place, on this connection, for a while.
        let executor = isServer ? executorThere(place) ?? executor : executor
        if let problem = whyItIsTooLate(shown, with: executor, for: agentID) {
            settle(card.id, of: agentID, .failed, output: problem)
            throw NotTaken(said: "Error: \(problem)")
        }
        return try await send(step, on: card.id, with: executor, agentID: agentID, at: place)
    }

    /// Takes an approved step and says on its card how it ended. The only way one leaves.
    func send(
        _ step: PreparedStep, on cardID: UUID, with executor: any WorkspaceExecutor, agentID: UUID, at place: RemoteDestination,
        recovered: Bool = false
    ) async throws -> WorkspaceOutcome {
        // On disk before it leaves: if Muster ends now, the next one knows there is something to ask.
        // What cannot be written down is not sent.
        do {
            try commit {
                updateMessage(cardID, in: agentID) { $0.activity?.remote?.fate = .sent }
                noteSent(step, on: cardID, of: agentID, in: place, boot: (executor as? RemoteSession)?.boot)
                noteJob(step, of: agentID, in: place, boot: (executor as? RemoteSession)?.boot)
            }
        } catch {
            let problem = "Muster could not save that it was about to do this, so it did not: \(error.localizedDescription)"
            settle(cardID, of: agentID, .failed, output: problem)
            throw NotTaken(said: "Error: \(problem)")
        }
        do {
            let outcome = try await executor.perform(step)
            finish(cardID, of: agentID, with: outcome, step: step, at: place, recovered: recovered)
            return outcome
        } catch {
            let session = executor as? RemoteSession
            if let error = error as? RemoteError { lose(place, session, because: error) }
            if error as? RemoteStepError == .unconfirmed || error as? RemoteStepError == .unknown { lose(place, session, because: .dropped) }
            if error is CancellationError || Task.isCancelled {
                stopped(cardID, of: agentID, step: step, session: session, at: place)
                throw CancellationError()
            }
            let fate: RemoteStep.Fate = switch error as? RemoteStepError {
            case .unconfirmed?: .sent
            case .unknown?: .unknown
            default: .known
            }
            setFate(fate, on: cardID, of: agentID, ending: StepEnding(error), recovered: recovered)
            settle(cardID, of: agentID, .failed, output: redactedSecrets(error.localizedDescription))
            save()
            if fate != .known {
                // With nobody in front, nothing more is done over a step that may have run (ADR 0078).
                if isServer { haltedAgents.insert(agentID) }
                throw NotTaken(said: "Error: \(error.localizedDescription) Do not ask for the same step again. Tell \(userName), and look at how things are there before anything else.")
            }
            throw error
        }
    }

    /// Why an approved step cannot be taken any more, or nil when it can.
    func whyItIsTooLate(_ step: RemoteStep, with executor: any WorkspaceExecutor, for agentID: UUID) -> String? {
        if clock() >= step.expiresAt { return "The approval came too late, so it did not run. Ask for it again." }
        if let problem = whyNothingRuns(at: .remote(step.destination), for: agentID) { return problem.localizedDescription }
        guard remoteWorkspace(step.destination.workspaceID)?.hostKey?.fingerprint == step.fingerprint,
              (executor as? RemoteSession).map({ $0 === remoteSession(for: step.destination) }) ?? true
        else { return "The workspace was connected again since this was asked, so it did not run. Ask for it again." }
        return nil
    }

    /// True when its teammate is told by a report.
    @discardableResult
    private func finish(
        _ cardID: UUID, of agentID: UUID, with outcome: WorkspaceOutcome, step: PreparedStep, at place: RemoteDestination, recovered: Bool = false
    ) -> Bool {
        let ending = outcome.command.map { StepEnding($0) } ?? StepEnding(.done, outcome.text)
        defer { save() }
        let isReported = setFate(.known, on: cardID, of: agentID, ending: ending, recovered: recovered)
        if let command = outcome.command {
            showEnd(of: command, on: cardID, of: agentID)
        } else {
            settle(cardID, of: agentID, .done, output: Retention.headTail(redactedSecrets(outcome.text), limit: 2_000))
            if step.wire?.changesSomething == true { keepForRestore(step, card: cardID, of: agentID, at: place) }
        }
        return isReported
    }

    /// The person pressed Stop. Hanging up is how the workspace is told; the card does not say that it
    /// stopped until the workspace does.
    private func stopped(_ cardID: UUID, of agentID: UUID, step: PreparedStep, session: RemoteSession?, at place: RemoteDestination) {
        guard step.wire?.changesSomething == true, let session else {
            setFate(.known, on: cardID, of: agentID)
            settle(cardID, of: agentID, .failed, output: "Stopped.")
            save()
            return
        }
        settle(cardID, of: agentID, .failed, output: Self.askedToStop)
        save()
        Task { [weak self, pause] in
            for wait in [0, 1, 2, 4] {
                if wait > 0 { try? await pause(.seconds(wait)) }
                guard let self else { return }
                if await self.ask(session, about: step, card: cardID, of: agentID, at: place) { return }
            }
        }
    }

    static let askedToStop = "Asked it to stop. The workspace has not said yet that it did."

    // MARK: Asking how it ended

    /// Asks again about a step whose end was never heard. It is not sent again.
    public func askAboutStep(_ cardID: UUID, of agentID: UUID) async {
        guard let activity = message(cardID, in: agentID)?.activity, let remote = activity.remote, remote.canBeAsked,
              activity.status != .running, remoteStatuses[remote.destination.workspaceID] == .connected,
              let session = remoteSessions[remote.destination.workspaceID] else { return }
        // The answer needs only the step's id. What it did is in the card already.
        guard remote.boot == session.boot else {
            conclude(cardID, of: agentID, .failed, RemoteStepError.unknown.localizedDescription, fate: .unknown)
            return
        }
        let connection = session.connection
        switch try? await connection.status(of: remote.id, boot: session.boot) {
        case .running?, nil: return
        case .never?:
            conclude(cardID, of: agentID, .failed, RemoteStepError.neverRan.localizedDescription, fate: .known, StepEnding(RemoteStepError.neverRan))
        case .forgotten?: conclude(cardID, of: agentID, .failed, RemoteStepError.unknown.localizedDescription, fate: .unknown)
        case let .refused(error)?:
            conclude(cardID, of: agentID, .failed, "It did not run. \(error.localizedDescription)", fate: .known, StepEnding(error))
        case let .done(result)?:
            // The same as is asked of an answer that comes at once. Short of that it stays in doubt.
            guard let expects = remote.expects, expects.isMet(by: result) else {
                settle(cardID, of: agentID, .failed, output: Self.answerDoesNotAddUp)
                save()
                return
            }
            if let command = Self.ending(result) {
                showEnd(of: command, on: cardID, of: agentID)
                conclude(cardID, of: agentID, nil, "The workspace says how it ended: \(redactedSecrets(command.summary).suffix(400))", fate: .known, StepEnding(command))
            } else {
                conclude(cardID, of: agentID, .done, "Done. The answer had been lost.", fate: .known, Self.ending(of: result, step: remote.id))
            }
        }
    }

    static let answerDoesNotAddUp = "The workspace says it ended, and not how. It may have run, and it was not tried again."

    private static func ending(_ result: RemoteConnection.Result) -> CommandResult? {
        guard let output = result.output, let ended = result.ended else { return nil }
        return CommandResult(output: output, exitCode: Int32(clamping: result.exitCode ?? -1), timedOut: ended == "timeout", stopped: ended == "stopped")
    }

    static func ending(of result: RemoteConnection.Result, step: UUID) -> StepEnding {
        if let command = ending(result) { return StepEnding(command) }
        if result.started == true { return StepEnding(.done, "It was started as job j-\(step.uuidString.prefix(8).lowercased()). Read it with job_output.") }
        return StepEnding(.done, result.removed == true ? "The file was removed." : "The file was written as it was approved.")
    }

    /// Every card whose end was never heard, however far back.
    func askAboutSteps(of agentID: UUID) async {
        let open = messages(for: agentID).filter { $0.activity?.remote?.canBeAsked == true && $0.activity?.status != .running }
        for card in open { await askAboutStep(card.id, of: agentID) }
    }

    /// True when there is nothing more to ask.
    private func ask(_ session: RemoteSession, about step: PreparedStep, card cardID: UUID, of agentID: UUID, at place: RemoteDestination) async -> Bool {
        guard message(cardID, in: agentID)?.activity?.remote?.canBeAsked == true else { return true }
        switch await session.fate(of: step) {
        case .running, .unreachable: return false
        case let .ended(outcome):
            let isReported = finish(cardID, of: agentID, with: outcome, step: step, at: place, recovered: true)
            if !isReported { tell(agentID, "The step you had asked for before being stopped ended: \(outcome.text.suffix(400))") }
        case .never: conclude(cardID, of: agentID, .failed, "Stopped before it arrived. It did not run, and it will not.", fate: .known, StepEnding(RemoteStepError.neverRan))
        case let .refused(error): conclude(cardID, of: agentID, .failed, "It did not run. \(error.localizedDescription)", fate: .known, StepEnding(error))
        case .unknown: conclude(cardID, of: agentID, .failed, RemoteStepError.unknown.localizedDescription, fate: .unknown)
        }
        return true
    }

    private func conclude(
        _ cardID: UUID, of agentID: UUID, _ status: Activity.Status?, _ text: String, fate: RemoteStep.Fate, _ ending: StepEnding? = nil
    ) {
        let isReported = setFate(fate, on: cardID, of: agentID, ending: ending, recovered: true)
        if let status { settle(cardID, of: agentID, status, output: text) }
        if !isReported, let subject = message(cardID, in: agentID)?.activity?.remote?.subject { tell(agentID, "About `\(subject.prefix(200))`: \(text)") }
        save()
    }

    /// Something the teammate should know at its next step. It answers nothing by itself.
    private func tell(_ agentID: UUID, _ note: String) { jobNotices[agentID, default: []].append(note) }

    private func settle(shown agentID: UUID, latest stepID: UUID, _ status: Activity.Status, _ text: String, fate: RemoteStep.Fate) {
        guard let card = messages(for: agentID).last(where: { $0.activity?.remote?.id == stepID }) else { return }
        setFate(fate, on: card.id, of: agentID)
        settle(card.id, of: agentID, status, output: text)
        save()
    }

    /// Answers no to a card nobody answered while its yes would have counted.
    func expire(_ cardID: UUID, after lifetime: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            guard let self else { return }
            if self.isServer { _ = self.answerCard(cardID, approve: false) } else { self.resolveApproval(cardID, approve: false) }
        }
    }

    /// From anywhere that is not the step's own card (the island, the menu bar, a shortcut). Those cannot show
    /// a remote step whole, so a yes there only opens the chat that does. A no counts anywhere.
    public func answerApproval(_ cardID: UUID, of agentID: UUID, approve: Bool) {
        if approve, message(cardID, in: agentID)?.activity?.remote != nil {
            selectedAgentID = agentID
            onReview?(agentID)
            return
        }
        resolveApproval(cardID, approve: approve)
    }

    // MARK: Putting a file back

    private func keepForRestore(_ step: PreparedStep, card cardID: UUID, of agentID: UUID, at place: RemoteDestination) {
        guard case let .write(path, _, _)? = step.wire ?? nil, let after = step.after else {
            // A restore that removed a file: there is nothing after it to put back from, and its card says so.
            return
        }
        guard (try? checkpoints.record(path, before: step.before, after: after, at: place, agentID: agentID, messageID: cardID, now: clock())) != nil else { return }
        updateMessage(cardID, in: agentID) { $0.activity?.checkpointed = true }
        restorable = checkpoints.messageIDs()
    }

    /// The person's Restore on a remote change. It is a step like any other there: shown as a change,
    /// approved, and only made if the file is still as that step left it.
    func restoreThere(_ checkpoint: Checkpoint, card messageID: UUID, of agentID: UUID) {
        guard remoteRestores[agentID] == nil else { return }
        remoteRestores[agentID] = Task { [weak self] in
            defer { self?.remoteRestores[agentID] = nil }
            guard let self else { return }
            do {
                guard let place = checkpoint.destination, self.agent(agentID)?.destination == .remote(place) else {
                    throw CheckpointError.movedOn(checkpoint.path)
                }
                if let problem = self.whyNothingRuns(at: .remote(place), for: agentID) { throw problem }
                guard let executor = self.executorThere(place) else { throw DestinationError.missing }
                let kept = try self.checkpoints.texts(of: checkpoint)
                let step = try RemoteSession.restoring(checkpoint.path, to: kept.before, from: kept.after)
                var activity = Activity(kind: .write, subject: checkpoint.path, reason: "Your Restore: puts it back as it was before that step.")
                activity.restores = messageID
                _ = try await self.take(step, with: executor, showing: activity, agentID: agentID, at: place)
            } catch is NotTaken {
                // Its card says why.
            } catch is CancellationError {
            } catch {
                self.append(ChatMessage(
                    role: .assistant, content: "Could not restore \(checkpoint.path): \(error.localizedDescription)", createdAt: self.clock(), isError: true
                ), to: agentID)
                self.save()
            }
        }
    }
}

// MARK: - What a card says of a step

extension RemoteStep {
    /// Every value a step is sent with, as it is sent: with its limits applied and its gaps filled in. What
    /// the teammate wrote is in quotes, in one line with nothing hidden. What has none is Muster's words, so
    /// a folder called "The whole workspace" is not taken for it.
    static func details(of step: PreparedStep) -> [Detail] {
        func folder(_ path: String?) -> String {
            guard let path, !["", ".", "./"].contains(path) else { return "The whole workspace" }
            return path.quoted
        }
        func count(_ number: Int, _ one: String, _ many: String) -> String { number == 1 ? "1 \(one)" : "\(number) \(many)" }
        func detail(_ label: String, _ value: String) -> Detail { Detail(label: label, value: value) }

        switch step.wire {
        case let .list(path)?:
            return [detail("Folder", folder(path))]
        case let .find(pattern, path, limit)?:
            return [
                detail("Names", pattern.isEmpty ? "All" : pattern.quoted),
                detail("Folder", folder(path)), detail("At most", count(limit, "file", "files")),
            ]
        case let .search(pattern, path, glob, filesOnly, context, limit)?:
            return [
                detail("Pattern", pattern.quoted), detail("Folder", folder(path)), detail("Only files", glob?.quoted ?? "All"),
                detail("Brings", filesOnly ? "The names of the files" : context == 0 ? "Each line" : "Each line and \(context) around it"),
                detail("At most", filesOnly ? count(limit, "file", "files") : count(limit, "line", "lines")),
            ]
        case let .read(path)?:
            var all = [detail("File", path.quoted)]
            if case let .read(_, offset, limit) = step.operation {
                all.append(detail("Shown to it", "Lines \(offset) to \(offset + (limit - 1))"))
            }
            return all
        case let .git(view, path, ref, limit)?:
            var all = [detail("Git", view.rawValue)]
            if view != .branches {
                if view != .status { all.append(detail("Reference", ref?.quoted ?? (view == .log ? "Where it is now" : "HEAD"))) }
                all.append(detail("Only in", folder(path)))
            }
            if view == .log { all.append(detail("At most", count(limit, "commit", "commits"))) }
            return all
        case let .write(path, _, expect)?:
            return [detail("File", path.quoted), detail("Replaces", expect == nil ? "Nothing: it must not be there" : "The version below")]
        case let .remove(path, _)?:
            return [detail("File", path.quoted), detail("Removes", "The version below")]
        case let .command(_, timeout)?:
            return [detail("Ends after", timeout == timeout.rounded() ? count(Int(timeout), "second", "seconds") : "\(timeout) seconds")]
        case .start?:
            return [detail("Runs", "By itself, after the answer too"), detail("Ends after", "2 hours")]
        case nil:
            return []
        }
    }

    /// The step in a line, for where there is no room for all of it. For a command, the command.
    static func subject(of operation: WorkspaceOperation) -> String {
        switch operation {
        case let .command(line, _), let .job(line): return line.withNothingHidden
        case let .read(path, _, _), let .write(path, _), let .edit(path, _), let .list(path): return path.asOneShownLine
        case let .find(pattern, path, _): return (pattern.isEmpty ? "All files" : pattern.quoted) + (path.isEmpty ? "" : " in \(path.quoted)")
        case let .search(pattern, path, glob, _, _):
            return pattern.quoted + (path.isEmpty ? "" : " in \(path.quoted)") + (glob.map { ", only \($0.quoted)" } ?? "")
        case let .git(view, path, ref, _):
            return view.rawValue + (ref.map { " \($0.quoted)" } ?? "") + (path.map { " in \($0.quoted)" } ?? "")
        }
    }
}
