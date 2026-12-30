import Foundation

/// One item waiting for the person across the crew, surfaced in the sidebar's "Waiting for you"
/// strip and at the top of the Command Palette (⌘K).
public struct AttentionItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        /// A command, web read, connector write, computer step, or cloud action waiting for Run / Allow.
        case approval
        /// A teammate held its handoff answer waiting for Pass it on / Keep it (ADR 0028).
        case heldHandoff
        /// A handoff ended with `Outcome: needs decision` (ADR 0054).
        case needsDecision
        /// A handoff ended with `Outcome: blocked` (ADR 0054).
        case blocked
        /// A teammate stopped at its step limit and waits for Continue.
        case stepLimit
        /// A choice card waiting for the person to pick an option.
        case choice
        /// A pull request waiting for Ship / Deny approval.
        case shipPR

        public var label: String {
            switch self {
            case .approval: "Approval"
            case .heldHandoff: "Held answer"
            case .needsDecision: "Needs decision"
            case .blocked: "Blocked"
            case .stepLimit: "Step limit"
            case .choice: "Choice"
            case .shipPR: "Ship PR"
            }
        }

        public var symbol: String {
            switch self {
            case .approval: "hand.raised"
            case .heldHandoff: "arrow.triangle.branch"
            case .needsDecision: "questionmark.circle"
            case .blocked: "exclamationmark.triangle"
            case .stepLimit: "pause.circle"
            case .choice: "checklist"
            case .shipPR: "arrow.triangle.merge"
            }
        }

        /// Live pauses (approvals and held answers) sort above static follow-up items.
        var priority: Int {
            switch self {
            case .approval: 0
            case .heldHandoff: 1
            case .shipPR: 2
            case .needsDecision: 3
            case .blocked: 4
            case .stepLimit: 5
            case .choice: 6
            }
        }
    }

    public var id: UUID
    public var agentID: UUID
    public var kind: Kind
    public var title: String
    public var detail: String
    public var createdAt: Date

    public init(id: UUID, agentID: UUID, kind: Kind, title: String, detail: String, createdAt: Date) {
        self.id = id
        self.agentID = agentID
        self.kind = kind
        self.title = title
        self.detail = detail
        self.createdAt = createdAt
    }
}

extension AppModel {
    /// Everything across the crew currently waiting on the person: live approvals, held handoff
    /// answers, handoffs blocked or needing a decision (ADR 0054), step-limit stops, and open
    /// choice cards in the latest turn of each teammate.
    ///
    /// Scans only each teammate's trailing turn after the person's last message so it stays O(tail).
    public var attentionItems: [AttentionItem] {
        var items: [AttentionItem] = []
        let activeAgents = agents
        let convos = conversations
        for agent in activeAgents where !agent.isHidden {
            let messages = convos.conversation(for: agent.id).messages
            guard !messages.isEmpty else { continue }
            // Only inspect the trailing turn after the person's last message for choices and handoffs,
            // plus the last 30 messages for still-pending Ship PR cards (so replying to one PR never
            // hides a sibling PR that still waits for Approve/Deny).
            let lastPersonIndex = messages.lastIndex { $0.role == .user && $0.author == nil && $0.routineID == nil }
            let start = lastPersonIndex.map { $0 + 1 } ?? 0
            var seenIDs: Set<UUID> = []

            if start < messages.count {
                for message in messages[start...] {
                    if let activity = message.activity, activity.status == .waiting {
                        seenIDs.insert(message.id)
                        items.append(AttentionItem(
                            id: message.id,
                            agentID: agent.id,
                            kind: .approval,
                            title: agent.name,
                            detail: Self.attentionDetail(for: activity),
                            createdAt: message.createdAt
                        ))
                        continue
                    }
                    if let handoff = message.handoff {
                        let targetName = self.agent(handoff.teammateID)?.name ?? "teammate"
                        if handoff.hold == .waiting {
                            seenIDs.insert(message.id)
                            items.append(AttentionItem(
                                id: message.id,
                                agentID: agent.id,
                                kind: .heldHandoff,
                                title: agent.name,
                                detail: "\(targetName)’s answer waits for your OK",
                                createdAt: message.createdAt
                            ))
                            continue
                        }
                        if handoff.hold != .kept, let outcome = handoff.outcome, outcome.needsPerson {
                            let kind: AttentionItem.Kind = outcome.kind == .needsDecision ? .needsDecision : .blocked
                            let fallback = outcome.kind == .needsDecision
                                ? "\(targetName) needs your decision"
                                : "\(targetName) is blocked"
                            seenIDs.insert(message.id)
                            items.append(AttentionItem(
                                id: message.id,
                                agentID: agent.id,
                                kind: kind,
                                title: agent.name,
                                detail: outcome.detail ?? fallback,
                                createdAt: message.createdAt
                            ))
                            continue
                        }
                    }
                    if let choice = message.choice, !choice.isSettled {
                        let isStepLimit = choice.options == ["Continue"]
                            && (message.content.contains("step limit") || choice.question.contains("step"))
                        seenIDs.insert(message.id)
                        items.append(AttentionItem(
                            id: message.id,
                            agentID: agent.id,
                            kind: isStepLimit ? .stepLimit : .choice,
                            title: agent.name,
                            detail: choice.question,
                            createdAt: message.createdAt
                        ))
                        continue
                    }
                    if let shipPR = message.shipPR, shipPR.isWaiting {
                        seenIDs.insert(message.id)
                        items.append(AttentionItem(
                            id: message.id,
                            agentID: agent.id,
                            kind: .shipPR,
                            title: agent.name,
                            detail: "\(shipPR.slug): \(shipPR.title)",
                            createdAt: message.createdAt
                        ))
                    }
                }
            }

            let tailStart = max(0, messages.count - ShipPR.typedApprovalWindow)
            for message in messages[tailStart...] where !seenIDs.contains(message.id) {
                if let shipPR = message.shipPR, shipPR.isWaiting {
                    items.append(AttentionItem(
                        id: message.id,
                        agentID: agent.id,
                        kind: .shipPR,
                        title: agent.name,
                        detail: "\(shipPR.slug): \(shipPR.title)",
                        createdAt: message.createdAt
                    ))
                }
            }
        }
        return items.sorted { lhs, rhs in
            if lhs.kind.priority != rhs.kind.priority { return lhs.kind.priority < rhs.kind.priority }
            return lhs.createdAt > rhs.createdAt
        }
    }

    public var hasAttentionItems: Bool { !attentionItems.isEmpty }

    private static func attentionDetail(for activity: Activity) -> String {
        switch activity.kind {
        case .command: "Run \(activity.subject)"
        case .web: "Read \(activity.subject)"
        case .connector:
            if let app = activity.app { "Use \(app): \(activity.subject)" }
            else { "Use \(activity.subject)" }
        case .macApp: "Update \(activity.app ?? "Mac app"): \(activity.subject)"
        case .google: "Update \(activity.app ?? "Google"): \(activity.subject)"
        case .lookAt:
            if let consent = activity.desktopConsent {
                consent.attentionSummary
            } else if !activity.subject.isEmpty,
                      activity.subject.caseInsensitiveCompare(activity.app ?? "") != .orderedSame {
                "Look at \(activity.subject)"
            } else {
                "Look at \(activity.app ?? activity.subject)"
            }
        case .operate: "Act in \(activity.app ?? "app"): \(activity.subject)"
        case .handOver: "Take over \(activity.app ?? activity.subject)"
        case .loginRequest, .fillLogin, .fillCard, .fillAddress: "Vault: \(activity.subject)"
        case .picture: "Make a picture: \(activity.subject)"
        case .cloudComputer: "Cloud computer: \(activity.subject)"
        default: activity.subject
        }
    }
}
