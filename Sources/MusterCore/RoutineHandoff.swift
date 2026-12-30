import Foundation

/// A snapshot for the person, even after the underlying schedules change.
public struct RoutineHandoff: Codable, Equatable, Sendable {
    public let paused: [String]
    public let scheduled: [String]
    public let problem: String?

    public init(paused: [String], scheduled: [String], problem: String? = nil) {
        self.paused = paused
        self.scheduled = scheduled
        self.problem = problem
    }

    var result: String {
        if let problem { return "No schedules changed. " + problem }
        return "Paused: " + paused.joined(separator: ", ") + ". Scheduled: " + scheduled.joined(separator: ", ") + "."
    }
}

/// Proposals never enter the scheduler until the recipient has finished and any hold has passed.
struct RoutineProposal {
    let originals: [Routine]
    var replacements: [Routine] = []
    var invalid = false

    mutating func stage(_ routine: Routine) -> String {
        guard replacements.count < 12,
              !replacements.contains(where: { $0.title.localizedCaseInsensitiveCompare(routine.title) == .orderedSame })
        else {
            invalid = true
            return "Error: duplicate title or too many replacements. No schedules will change."
        }
        var replacement = routine
        if originals.contains(where: \.dryRun) { replacement.dryRun = true }
        replacements.append(replacement)
        return "Proposed \(routine.title) · \(routine.schedule.summary). Not active until this handoff succeeds."
    }
}

extension AppModel {
    func finishRoutineHandoff(_ proposal: RoutineProposal, from sender: UUID, to target: UUID,
                              cardID: UUID, accepted: Bool) -> RoutineHandoff {
        func decline(_ reason: String) -> RoutineHandoff {
            RoutineHandoff(paused: [], scheduled: [], problem: reason)
        }
        guard accepted, !Task.isCancelled, !proposal.invalid, !proposal.replacements.isEmpty else {
            return decline("The handoff did not complete with a valid replacement.")
        }
        guard agent(sender) != nil, agent(target) != nil,
              message(cardID, in: sender)?.handoff?.teammateID == target,
              proposal.originals.allSatisfy({ routine($0.id) == $0 && $0.agentID == sender && $0.enabled }),
              proposal.replacements.allSatisfy({ $0.agentID == target && $0.schedule.kind != .once }) else {
            return decline("The conversation, teammate or original schedule changed during the handoff.")
        }
        var all = rest.routines
        let titles = Set(all.filter { $0.agentID == target && $0.enabled }.map { $0.title.lowercased() })
        guard !proposal.replacements.contains(where: { titles.contains($0.title.lowercased()) }) else {
            return decline("The recipient already has an active routine with that title.")
        }
        let ids = Set(proposal.originals.map(\.id))
        for index in all.indices where ids.contains(all[index].id) { all[index].enabled = false }
        let now = clock()
        var scheduled = proposal.replacements
        for index in scheduled.indices { scheduled[index].nextRun = scheduled[index].schedule.next(after: now) }
        state.routines = all + scheduled
        for original in proposal.originals { noteRoutineChange(.paused, routine: original) }
        for item in scheduled { noteRoutineChange(.scheduled, routine: item) }
        return RoutineHandoff(
            paused: proposal.originals.map(\.title),
            scheduled: scheduled.map { $0.title + " · " + $0.schedule.summary + ($0.dryRun ? " · Dry run" : "") },
            problem: nil
        )
    }

    /// The signed request points back to the exact card. Similar message text is never a match.
    public func exchangeCard(_ cardID: UUID, from sender: UUID, to target: UUID) -> ChatMessage? {
        guard let card = message(cardID, in: sender), card.handoff?.teammateID == target else { return nil }
        return card
    }

    func appendHandoffRequest(_ card: ChatMessage, from sender: UUID, to target: UUID, context: String) {
        guard let request = card.handoff?.request else { return }
        var incoming = ChatMessage(role: .user, content: request, author: sender, context: context)
        incoming.handoffOriginID = card.id
        append(incoming, to: target)
    }
}
