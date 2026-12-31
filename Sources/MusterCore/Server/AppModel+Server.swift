import Foundation

/// What the engine does differently when nobody sits in front of it (ADR 0078): it remembers what it was
/// doing, keeps cards waiting across a restart, and goes on with both. The answer loop, the tools and the
/// checks before each step are the same as on a Mac.
extension AppModel {
    var isServer: Bool { host == .server }

    // MARK: Runs

    public func openRun(of agentID: UUID) -> RunRecord? {
        rest.server?.runs.last { $0.agentID == agentID && $0.status == .open }
    }

    /// Notes that a teammate has work. What it already has open is the same work.
    func openRun(for agentID: UUID) {
        guard isServer, openRun(of: agentID) == nil else { return }
        var run = RunRecord(agentID: agentID, startedAt: clock())
        run.routineID = activeRoutineRun[agentID]
        run.dryRun = activeDryRunRoutine[agentID] != nil
        state.server?.runs.append(run)
        if let extra = rest.server.map({ $0.runs.count - ServerRecord.keptRuns }), extra > 0 {
            // The oldest that ended go. One still open is never forgotten.
            var left = extra
            state.server?.runs.removeAll { run in
                guard left > 0, run.status != .open else { return false }
                left -= 1
                return true
            }
        }
    }

    /// The work ended. `status` when it is known how; otherwise its last message says.
    func closeRun(of agentID: UUID, as status: RunRecord.Status? = nil, note: String? = nil, announce: Bool = true) {
        guard isServer, let index = rest.server?.runs.lastIndex(where: { $0.agentID == agentID && $0.status == .open }) else { return }
        let last = messages(for: agentID).last
        state.server?.runs[index].status = status ?? (last?.isError == true ? .failed : .done)
        state.server?.runs[index].endedAt = clock()
        state.server?.runs[index].note = note
        if rest.server?.runs[index].status == .done {
            dropDeliveredReports(of: agentID)
        } else {
            resetHeardJobs(of: agentID)
        }
        if announce, let run = rest.server?.runs[index] {
            onServerEvent?("run", ["run": run.id.uuidString, "teammate": agentID.uuidString, "status": run.status.rawValue])
        }
    }

    /// Retries closing runs whose end could not be saved when they finished, once disk is writable again (ADR 0078).
    func flushPendingCloses() {
        guard isServer, !pendingRunCloses.isEmpty else { return }
        for agentID in Array(pendingRunCloses) {
            guard !isStreaming(agentID), openRun(of: agentID) != nil else {
                pendingRunCloses.remove(agentID)
                continue
            }
            do {
                try commit { closeRun(of: agentID, announce: false) }
                pendingRunCloses.remove(agentID)
                if let run = rest.server?.runs.last(where: { $0.agentID == agentID }) {
                    onServerEvent?("run", ["run": run.id.uuidString, "teammate": agentID.uuidString, "status": run.status.rawValue])
                }
            } catch {
                return
            }
        }
    }

    /// Writes the state before returning, through to the disk. Throws when it is not there.
    func saveNow() throws {
        if let loadError { throw ServerProblem(loadError) }
        if isServer { journalStamps.note(&state, at: clock()) }
        flushSave()
        try store.save(state)
        saveWorked()
    }

    /// Makes a change that is on disk or did not happen: when it cannot be written down, everything it touched is as
    /// it was, what the journal says of it included. What had been waiting to be written still is.
    @discardableResult
    func commit<T>(_ change: () throws -> T) throws -> T {
        let before = (state, journalStamps, steering)
        do {
            let value = try change()
            try saveNow()
            return value
        } catch {
            (state, journalStamps, steering) = before
            // The disk may have taken the change and failed after. This puts back what holds.
            save()
            saveFailed(error)
            throw error
        }
    }

    /// A card its owner can answer and work that ended are on a server's disk before anyone hears of them. A
    /// Mac saves a moment later, with whatever else changed.
    func saveBeforeItIsSeen() {
        guard isServer else { return save() }
        do { try saveNow() } catch { saveFailed(error) }
    }

    // MARK: A card answered after a restart

    enum CardAnswer: Equatable, Sendable {
        case taken
        /// It had been answered, or had expired: how it stands.
        case already(Activity.Status)
        /// It cannot be answered now, and still waits.
        case notNow(String)
        case unknown
    }

    /// The owner's yes or no to a card, once. A second one changes nothing, whoever sends it.
    func answerCard(_ cardID: UUID, approve: Bool) -> CardAnswer {
        guard let agentID = conversations.conversations.first(where: { $0.messages.contains { $0.id == cardID } })?.agentID,
              let activity = message(cardID, in: agentID)?.activity else { return .unknown }
        guard activity.status == .waiting else { return .already(activity.status) }
        if approvals[cardID] != nil {
            // Spent on disk before anyone is told that it was taken. If that fails it was not answered.
            do {
                try commit {
                    if !approve, let step = rest.pendingApprovals.first(where: { $0.id == cardID })?.step { noteNotDone(step, on: cardID, of: agentID, nil) }
                    state.pendingApprovals.removeAll { $0.id == cardID }
                    updateMessage(cardID, in: agentID) { $0.activity?.status = approve ? .running : .denied }
                }
            } catch {
                return .notNow("The answer could not be saved: \(error.localizedDescription)")
            }
            resolveApproval(cardID, approve: approve)
            return .taken
        }
        guard let record = rest.pendingApprovals.first(where: { $0.id == cardID }), let step = record.step, let remote = activity.remote else {
            return .already(.waiting)
        }
        guard !isStreaming(agentID) else { return .notNow("It is busy with something else.") }
        let executor = executorThere(remote.destination)
        if approve, clock() < remote.expiresAt, record.destination == agent(agentID)?.destination {
            // Nothing is lost by waiting for the workspace: the card stays.
            if let problem = whyNothingRuns(at: record.destination, for: agentID) { return .notNow(problem.localizedDescription) }
        }
        var problem: String?
        if approve {
            problem = executor.map { whyItIsTooLate(remote, with: $0, for: agentID) } ?? DestinationError.missing.localizedDescription
        } else if clock() >= remote.expiresAt {
            problem = "Nobody answered in time, so it did not run."
        }
        do {
            // The card is spent on disk before anything comes of it: after another restart it is not asked again.
            try commit {
                if !approve || problem != nil { noteNotDone(step, on: cardID, of: agentID, problem) }
                state.pendingApprovals.removeAll { $0.id == cardID }
                updateMessage(cardID, in: agentID) {
                    $0.activity?.status = problem != nil ? .failed : approve ? .running : .denied
                    $0.activity?.output = problem
                }
            }
        } catch {
            return .notNow("The answer could not be saved: \(error.localizedDescription)")
        }
        let call = "`\(record.call.name)` (\(remote.subject.prefix(200)))"
        guard approve, problem == nil, let executor else {
            let said = problem ?? "\(userName) said no. Do not try the same thing again; continue another way or say where things stand."
            goOn(agentID, note: "Muster Server started again while \(call) waited for \(userName)'s OK. \(said)")
            return problem == nil ? .taken : .already(.failed)
        }
        goOn(
            agentID,
            note: "Muster Server started again while \(call) waited for \(userName)'s OK. They said yes.",
            omittingCards: [cardID]
        ) { [weak self] in
            guard let self else { return [] }
            @MainActor func asToolResult(_ text: String) -> [ChatTurn] {
                let shown = ToolOutput.bounded(self.redactedSecrets(text), tool: record.call.name, spill: nil)
                return [ChatTurn(role: .assistant, content: nil, toolCalls: [record.call]), .toolResult(for: record.call, shown)]
            }
            do {
                let outcome = try await self.send(step, on: cardID, with: executor, agentID: agentID, at: remote.destination, recovered: true)
                // Mutating steps are delivered via their `StepReport` in `news()`. Read steps have no report, so carry
                // their output as a tool result turn (never inside a `[Muster harness]` user turn).
                return self.reports(of: agentID).contains(where: { $0.id == step.id }) ? [] : asToolResult(outcome.text)
            } catch let error as NotTaken {
                guard !self.haltedAgents.contains(agentID) else { return [] }
                return self.reports(of: agentID).contains(where: { $0.id == step.id }) ? [] : asToolResult(error.said)
            } catch {
                guard !self.haltedAgents.contains(agentID) else { return [] }
                return self.reports(of: agentID).contains(where: { $0.id == step.id }) ? [] : asToolResult("Error: \(error.localizedDescription)")
            }
        }
        return .taken
    }

    /// A step that never left, because its owner said no or it was too late for a yes.
    private func noteNotDone(_ step: PreparedStep, on cardID: UUID, of agentID: UUID, _ problem: String?) {
        guard let call = step.wire?.asCall(step.id) else { return }
        report(StepEnding(problem == nil ? .denied : .notRun, problem ?? "Do not try the same thing again unchanged."),
               step: step.id, card: cardID, call: call, of: agentID, recovered: false)
    }

    // MARK: Going on after a restart

    /// Whether the workspace is still the one that was connected to. One that started again took its jobs and what
    /// it knew of its steps with it, and nobody would notice until the next step.
    func checkWorkspace(_ id: UUID) async {
        guard let session = remoteSessions[id], remoteStatuses[id] == .connected else { return }
        do {
            let (boot, _) = try await session.connection.hello()
            if boot != session.boot { loseSession(id, session, because: .remote(code: "restarted", message: "It started again.")) }
        } catch let error as RemoteError {
            loseSession(id, session, because: error)
        } catch {}
    }

    /// Finds out what is still in doubt in a workspace, and goes on with the work that waited for it.
    func clearUp(in workspaceID: UUID) async {
        for agent in teammates(in: workspaceID) {
            await askAboutSentSteps(of: agent.id)
            // Work that was stopped can leave one that nobody can tell about. Its owner has to hear of it all the same.
            if openRun(of: agent.id) == nil, !isStreaming(agent.id), block(of: agent.id) == nil,
               unsettledSteps(of: agent.id).contains(where: { $0.fate == .unknown }) {
                blockTeammate(agent.id, Self.nobodyCanSay(agent.name))
            }
        }
        await resumeRuns(in: workspaceID)
    }

    private static func nobodyCanSay(_ name: String) -> String {
        "A step may have run, and the workspace cannot say how it ended. Look at how things are there, then write to \(name) to go on, or say `unblock`."
    }

    /// Goes on with what was open in a workspace once it can be reached: first it clears up what was in the
    /// middle, and it only goes on when that is known.
    func resumeRuns(in workspaceID: UUID) async {
        guard isServer, rest.server?.isHeld == false else { return }
        flushPendingCloses()
        if saveError != nil {
            guard (try? saveNow()) != nil else { return }
        }
        for agent in teammates(in: workspaceID) {
            let agentID = agent.id
            guard let run = openRun(of: agentID), !isStreaming(agentID), !isWaitingForApproval(agentID) else { continue }
            // A command that was cut off takes a moment to end over there. While it runs it is asked again.
            for wait in [0, 1, 2, 4] + Array(repeating: 5, count: 12) where unsettledSteps(of: agentID).contains(where: { $0.fate == .asking }) {
                if wait > 0 { try? await pause(.seconds(wait)) }
                await askAboutSentSteps(of: agentID)
            }
            guard openRun(of: agentID)?.id == run.id, !isStreaming(agentID), !isWaitingForApproval(agentID) else { continue }
            // One left is enough, whatever the conversation looks like by now.
            guard unsettledSteps(of: agentID).isEmpty else {
                blockTeammate(agentID, Self.nobodyCanSay(agent.name))
                continue
            }
            guard run.restarts < RunRecord.mostRestarts else {
                blockTeammate(agentID, "Muster Server started again \(run.restarts) times during this, so it does not go on by itself. Write to \(agent.name) to go on, or say `unblock`.")
                continue
            }
            // What was in the middle has been asked about, and its answer is told with the rest.
            changeConversations { $0.updateConversation(for: agentID) { $0.cutOff = nil } }
            let isRestart = cutOffHere.remove(agentID) == nil
            goOn(agentID, note: """
            \(isRestart ? "Muster Server started again" : "The connection to the workspace was lost") while you were working on this. The cards and results above are what you had done: \
            do not do it again. Go on from there and finish what was asked.
            """, isRestart: isRestart)
        }
    }

    /// Carries on with a teammate's open work as itself: a rehearsal stays a rehearsal. `first` runs before the
    /// brain is asked, returning any tool result turns that should precede the answer.
    private func goOn(
        _ agentID: UUID, note: String, isRestart: Bool = false, omittingCards: Set<UUID> = [],
        first: (@MainActor () async -> [ChatTurn])? = nil
    ) {
        guard agent(agentID) != nil, !isStreaming(agentID) else { return }
        openRun(for: agentID)
        if isRestart, let index = rest.server?.runs.lastIndex(where: { $0.agentID == agentID && $0.status == .open }) {
            state.server?.runs[index].restarts += 1
        }
        let run = openRun(of: agentID)
        if let routine = run?.routineID {
            activeRoutineRun[agentID] = routine
            if run?.dryRun == true { activeDryRunRoutine[agentID] = routine }
        }
        streamingAgentIDs.insert(agentID)
        let runID = UUID()
        activeRunIDs[agentID] = runID
        let scope = answerScope(for: agentID)
        runs[agentID] = Task { [weak self] in
            defer { self?.activeDryRunRoutine[agentID] = nil }
            let carried = await first?() ?? []
            if !Task.isCancelled {
                _ = await self?.respond(in: scope, depth: 0, kickoff: note, carriedTurns: carried, omittingCards: omittingCards)
            }
            while !Task.isCancelled && !(self?.steering[agentID]?.isEmpty ?? true) {
                _ = await self?.respond(agentID, depth: 0)
            }
            self?.finish(agentID, runID: runID)
        }
        save()
    }

    // MARK: Being asked

    /// The owner's message. `id` is the client's: the same one again is the same message, so a client that
    /// lost the answer can ask again. It is on disk before this returns true, and one that is refused is nowhere.
    func take(_ text: String, id: UUID, for agentID: UUID) throws -> Bool {
        flushPendingCloses()
        if message(id, in: agentID) != nil { return false }
        guard agent(agentID) != nil else { throw ServerProblem("There is no such teammate.") }
        if let problem = destinationProblem(of: agentID) { throw problem }
        let message = ChatMessage(id: id, role: .user, content: text, createdAt: clock())
        // A card that waits holds the work: this joins it when the card is answered. So does work that was cut off and is
        // still being cleared up: nothing goes on before that.
        // Writing to a teammate that is blocked is its owner saying to go on. What was written before that says nothing of
        // the kind: its owner did not know yet.
        let joins = isStreaming(agentID) || isWaitingForApproval(agentID) || openRun(of: agentID) != nil
            || (block(of: agentID) == nil && !unsettledSteps(of: agentID).isEmpty)
        try commit {
            liftBlock(of: agentID)
            state.updateConversation(for: agentID) { $0.messages.append(message) }
            if isStreaming(agentID) { steering[agentID, default: []].append(message) }
            openRun(for: agentID)
        }
        if !joins { startAnswerIfIdle(for: agentID) }
        return true
    }

    /// Its owner looked, and has nothing for it to do now.
    func unblock(_ agentID: UUID) throws {
        guard block(of: agentID) != nil else { throw ServerProblem("It is not blocked.") }
        try commit { liftBlock(of: agentID) }
    }

    /// Stops a teammate's work for good: it is not picked up after a restart.
    func stopRun(of agentID: UUID) {
        pendingRunCloses.remove(agentID)
        jobOutputRead.removeValue(forKey: agentID)
        closeRun(of: agentID, as: .stopped)
        cutOffHere.remove(agentID)
        stop(agentID)
        endJobs(of: agentID)
        save()
    }
}

/// Something the server could not do, in words for its owner.
struct ServerProblem: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
