import Foundation

/// A step that changes something and that left for a workspace, from the moment it is sent until it is known how it
/// ended (ADR 0078). Whether a teammate may go on is decided by these and nothing else: not by what the conversation
/// shows, how long it is, or when anything was written.
public struct SentStep: Codable, Equatable, Identifiable, Sendable {
    public enum Fate: String, Codable, Sendable {
        /// Its workspace can still say.
        case asking
        /// Nobody can say any more.
        case unknown
    }

    /// The step's id in the workspace.
    public let id: UUID
    public let agentID: UUID
    let workspaceID: UUID
    /// The run of the workspace it went to. In another one nobody knows of it.
    let boot: String
    let cardID: UUID
    /// What an answer about it has to say. Kept here too, so the card is not needed.
    let expects: RemoteExpectation?
    /// The call its teammate knows it by. Nil in a file from before it was kept: then its card has to say.
    var call: ToolCall?
    public var fate = Fate.asking
    /// The owner was told that nobody could say, and said to go on. It holds nothing back any more.
    public var isAcknowledged = false
}

/// Why a teammate does nothing by itself. Only its owner takes it away, by writing to it or with `unblock`.
public struct TeammateBlock: Codable, Equatable, Sendable {
    public let why: String
    public let at: Date
    let runID: UUID?
}

extension AppModel {
    func sentSteps(of agentID: UUID) -> [SentStep] { rest.server?.steps?.filter { $0.agentID == agentID } ?? [] }

    /// The ones that hold a teammate back.
    func unsettledSteps(of agentID: UUID) -> [SentStep] { sentSteps(of: agentID).filter { !$0.isAcknowledged } }

    public func block(of agentID: UUID) -> TeammateBlock? { rest.server?.blocks?[agentID] }

    /// Whether something nobody asked for now, such as a routine, may start with this teammate. On a server it may not
    /// over work that is open, a card that waits, a step in doubt, or a block.
    func mayStartByItself(_ agentID: UUID) -> Bool {
        guard isServer else { return true }
        return rest.server?.isHeld != true && block(of: agentID) == nil && openRun(of: agentID) == nil
            && unsettledSteps(of: agentID).isEmpty && !isWaitingForApproval(agentID)
    }

    /// Written with the change that sends it.
    func noteSent(_ step: PreparedStep, on cardID: UUID, of agentID: UUID, in place: RemoteDestination, boot: String?) {
        guard isServer, let wire = step.wire, wire.changesSomething else { return }
        state.server?.steps?.append(SentStep(
            id: step.id, agentID: agentID, workspaceID: place.workspaceID, boot: boot ?? "", cardID: cardID, expects: RemoteExpectation(wire), call: wire.asCall(step.id)
        ))
    }

    /// What became of a step, on its card and in what is kept of it. The only way either changes after it was sent. When it
    /// is known, `ending` goes in the same change to its teammate's reports. True when it did.
    @discardableResult
    func setFate(_ fate: RemoteStep.Fate, on cardID: UUID, of agentID: UUID, ending: StepEnding? = nil, recovered: Bool = false) -> Bool {
        let id = message(cardID, in: agentID)?.activity?.remote?.id
        updateMessage(cardID, in: agentID) { $0.activity?.remote?.fate = fate }
        return id.map { setFate(fate, of: $0, ending: ending, recovered: recovered) } ?? false
    }

    @discardableResult
    private func setFate(_ fate: RemoteStep.Fate, of step: UUID, ending: StepEnding? = nil, recovered: Bool = false) -> Bool {
        guard isServer, let index = rest.server?.steps?.firstIndex(where: { $0.id == step }), let sent = rest.server?.steps?[index] else { return false }
        switch fate {
        case .known:
            guard let call = sent.call ?? callOnCard(sent) else {
                // How it ended is known, and not what it was. Its teammate could not be told, so its owner is.
                if sent.isAcknowledged { state.server?.steps?.remove(at: index) } else { state.server?.steps?[index].fate = .unknown }
                return false
            }
            state.server?.steps?.remove(at: index)
            let ending = ending ?? StepEnding(.unknown, "It ended, and what came of it was not kept. Look at how things are.")
            report(ending, step: sent.id, card: sent.cardID, call: call, of: sent.agentID, recovered: recovered)
            return true
        case .notSent: state.server?.steps?.remove(at: index)
        case .unknown where rest.server?.steps?[index].isAcknowledged == true: state.server?.steps?.remove(at: index)
        case .unknown: state.server?.steps?[index].fate = .unknown
        case .sent: break
        }
        return false
    }

    private func callOnCard(_ step: SentStep) -> ToolCall? {
        guard let activity = message(step.cardID, in: step.agentID)?.activity, activity.remote?.id == step.id else { return nil }
        let (name, field) = switch activity.kind {
        case .command: ("run_command", "command")
        case .edit: ("edit_file", "path")
        default: ("write_file", "path")
        }
        guard let data = try? JSONEncoder.request.encode(JSONValue.object([field: .string(Retention.headTail(activity.subject, limit: StepReport.longest))])) else { return nil }
        return ToolCall(id: "step_" + step.id.uuidString.prefix(8).lowercased(), name: name, arguments: String(decoding: data, as: UTF8.self))
    }

    /// Asks about every step nobody has told about, by its id. Its card is told if it is there; if it is not, the
    /// step counts just the same.
    func askAboutSentSteps(of agentID: UUID) async {
        for step in sentSteps(of: agentID) where step.fate == .asking {
            guard remoteStatuses[step.workspaceID] == .connected, let session = remoteSessions[step.workspaceID] else { continue }
            if message(step.cardID, in: agentID)?.activity?.remote?.id == step.id {
                await askAboutStep(step.cardID, of: agentID)
                continue
            }
            guard step.boot == session.boot else {
                setFate(.unknown, of: step.id)
                save()
                continue
            }
            switch try? await session.connection.status(of: step.id, boot: session.boot) {
            case .never?: setFate(.known, of: step.id, ending: StepEnding(RemoteStepError.neverRan), recovered: true)
            case let .refused(error)?: setFate(.known, of: step.id, ending: StepEnding(error), recovered: true)
            case let .done(result)? where step.expects?.isMet(by: result) == true:
                setFate(.known, of: step.id, ending: Self.ending(of: result, step: step.id), recovered: true)
            case .forgotten?: setFate(.unknown, of: step.id)
            case .done?, .running?, nil: continue
            }
            save()
        }
    }

    /// Holds a teammate until its owner says. It outlives its run, the conversation and the server.
    func blockTeammate(_ agentID: UUID, _ why: String) {
        append(ChatMessage(role: .assistant, content: why, createdAt: clock(), isError: true), to: agentID)
        let run = openRun(of: agentID) ?? rest.server?.runs.last { $0.agentID == agentID }
        closeRun(of: agentID, as: .blocked, note: why)
        cutOffHere.remove(agentID)
        // Worked out first: the state cannot be read while it is being changed.
        let block = TeammateBlock(why: why, at: clock(), runID: run?.id)
        if state.server?.blocks == nil { state.server?.blocks = [:] }
        state.server?.blocks?[agentID] = block
        saveBeforeItIsSeen()
    }

    /// The owner has been told, and says to go on. Part of the change that goes with it, so it counts only if that is
    /// written down.
    func liftBlock(of agentID: UUID) {
        guard let block = block(of: agentID) else { return }
        state.server?.blocks?[agentID] = nil
        for step in unsettledSteps(of: agentID) {
            guard let index = rest.server?.steps?.firstIndex(where: { $0.id == step.id }) else { continue }
            if let call = step.call ?? callOnCard(step) {
                report(StepEnding(.unknown, "Read what the owner wrote, and look at how things are."), step: step.id, card: step.cardID, call: call, of: agentID, recovered: true)
            }
            // One that can still be asked about stays, to put its card right.
            if step.fate == .unknown { state.server?.steps?.remove(at: index) } else { state.server?.steps?[index].isAcknowledged = true }
        }
        state.server?.journal.record(.run, agent: agentID, subject: block.runID, status: "unblocked", at: clock())
    }
}

extension AppState {
    /// A server's file from before sent steps were kept apart: what its cards say, once. What was blocked still is.
    mutating func fillSentSteps(at date: Date) {
        guard var record = server, record.steps == nil else { return }
        var steps: [SentStep] = [], blocks: [UUID: TeammateBlock] = [:]
        for conversation in conversations {
            let last = record.runs.last { $0.agentID == conversation.agentID }
            if let last, last.status == .blocked {
                blocks[conversation.agentID] = TeammateBlock(why: last.note ?? "A step may have run, and nobody can say.", at: last.endedAt ?? date, runID: last.id)
            }
            for message in conversation.messages {
                guard let remote = message.activity?.remote, remote.expects != nil,
                      remote.fate == .sent || (remote.fate == .unknown && last?.status == .open) else { continue }
                var step = SentStep(
                    id: remote.id, agentID: conversation.agentID, workspaceID: remote.destination.workspaceID, boot: remote.boot ?? "",
                    cardID: message.id, expects: remote.expects
                )
                if remote.fate == .unknown { step.fate = .unknown }
                steps.append(step)
            }
        }
        (record.steps, record.blocks) = (steps, blocks)
        server = record
    }
}
