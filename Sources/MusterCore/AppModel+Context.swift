import Foundation

/// What a teammate's new brain will re-read uncached on its next reply when you switch provider or model.
/// Staying on the same brain lets providers reuse their prompt cache; switching drops that cache so the
/// active window (since the last compaction) is billed as fresh input tokens on the next turn.
public struct BrainSwitchImpact: Equatable, Sendable {
    public let tokens: Int
    public let messageCount: Int
    public let isRoom: Bool
    /// Whether there are uncompacted messages worth compacting before switching.
    public let canCompact: Bool

    public init(tokens: Int, messageCount: Int, isRoom: Bool, canCompact: Bool) {
        self.tokens = tokens
        self.messageCount = messageCount
        self.isRoom = isRoom
        self.canCompact = canCompact
    }

    public var isSignificant: Bool { messageCount > 0 && tokens > 0 }
}

/// Context as a budget: measuring each request against its brain's window and making room before it
/// breaks (ADR 0039).
extension AppModel {
    // MARK: Context

    /// What has been done to one answer's prompt to make room, so each fix and its line happen once.
    struct ContextFixes {
        var microcompacted = false
        var compacted = false
    }

    /// Measures the prompt about to be sent and makes room when it needs it: clearing old tool
    /// results first, then folding the older conversation into a digest. Returns why it cannot be
    /// sent when neither is enough; the provider is never asked to read past the ceiling.
    func fitContext(
        _ turns: inout [ChatTurn], tools: [ToolSpec], model: String, agentID: UUID, fixes: inout ContextFixes
    ) -> String? {
        let window = contextWindow(model)
        while true {
            let estimate = PromptMakeup.measure(turns: turns, tools: tools).sum
            let tokens = ContextBudget.tokens(estimate: estimate, last: contextAnchor[agentID])
            switch ContextBudget.action(tokens: tokens, window: window, microcompacted: fixes.microcompacted, compacted: fixes.compacted) {
            case .compact:
                fixes.compacted = true
                contextAnchor[agentID] = nil
                let before = turns.count
                turns = Compaction.compact(turns, header: Compaction.header(
                    of: turns.filter { $0.role != .system },
                    plan: Plan.latest(in: conversations.conversation(for: agentID).messages)?.standing,
                    jobs: jobs.jobs(for: agentID).filter(\.isRunning).map(\.id)
                ))
                append(ChatMessage(role: .assistant, content: "", contextNote: ContextNote(
                    kind: .compacted, count: max(0, before - turns.count)
                )), to: agentID)
            case .microcompact:
                fixes.microcompacted = true
                let (lighter, cleared) = Microcompaction.apply(turns)
                turns = lighter
                if cleared > 0 {
                    contextAnchor[agentID] = nil
                    append(ChatMessage(role: .assistant, content: "", contextNote: ContextNote(kind: .cleared, count: cleared)), to: agentID)
                }
            case let .refuse(reason):
                contextUse[agentID] = ContextUse(tokens: tokens, window: window)
                return """
                This conversation no longer fits \(ModelName.display(model)): \(reason) Use Compact now in \
                the ⋯ menu, or start a new chat.
                """
            case .warn, .send:
                contextUse[agentID] = ContextUse(tokens: tokens, window: window)
                return nil
            }
        }
    }

    /// The context warning to show for a teammate: once per threshold crossed, until closed.
    public func contextWarning(for agentID: UUID) -> ContextUse? {
        guard let use = contextUse[agentID], use.level >= ContextBudget.warnAt,
              use.level > (contextDismissed[agentID] ?? 0) else { return nil }
        return use
    }

    public func dismissContextWarning(for agentID: UUID) {
        contextDismissed[agentID] = contextUse[agentID]?.level
    }

    /// The person's Compact now: from here on the teammate reads a summary of the conversation
    /// instead of the conversation. The messages stay on screen.
    public func compactNow(_ agentID: UUID) {
        guard !isStreaming(agentID) else { return }
        let conversation = conversations.conversation(for: agentID)
        let since = conversation.messages.lastIndex { $0.contextNote?.kind == .rewritten }.map { $0 + 1 } ?? 0
        let count = conversation.messages[since...].filter { !$0.isError && $0.contextNote == nil }.count
        guard count > 0 else { return }
        // The last summary is carried in, shortened, rather than summarised as a line.
        let previous = since > 0 ? conversation.messages[since - 1].contextNote?.summary : nil
        let turns = Array(conversation.turns(instructions: "", names: teammateNames, window: .max).dropFirst(previous == nil ? 0 : 1))
        var summary = Compaction.summary(
            of: turns, plan: Plan.latest(in: conversation.messages)?.standing,
            jobs: jobs.jobs(for: agentID).filter(\.isRunning).map(\.id)
        )
        if let previous {
            summary = "Before that:\n" + Retention.headTail(previous, limit: Compaction.digestLimit) + "\n\n" + summary
        }
        append(ChatMessage(role: .assistant, content: "", createdAt: clock(), contextNote: ContextNote(
            kind: .rewritten, count: count, summary: summary
        )), to: agentID)
        resetContext(agentID)
        save()
    }

    func resetContext(_ agentID: UUID) {
        contextUse[agentID] = nil
        contextAnchor[agentID] = nil
        contextDismissed[agentID] = nil
    }

    /// Estimates how many active conversation tokens a new brain would re-read uncached on its
    /// next reply if this teammate switches provider or model.
    public func brainSwitchImpact(for agentID: UUID, in roomID: UUID? = nil) -> BrainSwitchImpact {
        if let roomID {
            return roomBrainSwitchImpact(for: roomID)
        }
        let chat = chatBrainSwitchImpact(for: agentID)
        if chat.isSignificant { return chat }
        // If this teammate only talks in rooms, reflect the heaviest active room it belongs to.
        let heaviestRoom = rooms
            .filter { $0.memberIDs.contains(agentID) }
            .map { roomBrainSwitchImpact(for: $0.id) }
            .max { $0.tokens < $1.tokens }
        return heaviestRoom ?? chat
    }

    private func chatBrainSwitchImpact(for agentID: UUID) -> BrainSwitchImpact {
        let conversation = conversations.conversation(for: agentID)
        let since = conversation.messages.lastIndex { $0.contextNote?.kind == .rewritten }.map { $0 + 1 } ?? 0
        let uncompacted = conversation.messages[since...].filter { !$0.isError && $0.contextNote == nil }
        let turns = conversation.turns(instructions: "", names: teammateNames)
        guard !turns.isEmpty else {
            return BrainSwitchImpact(tokens: 0, messageCount: 0, isRoom: false, canCompact: false)
        }
        let tokens = PromptMakeup.measure(turns: turns, tools: []).sum
        let messageCount = min(uncompacted.count, Conversation.window) + (since > 0 ? 1 : 0)
        return BrainSwitchImpact(
            tokens: tokens,
            messageCount: messageCount,
            isRoom: false,
            canCompact: !isStreaming(agentID) && !uncompacted.isEmpty
        )
    }

    private func roomBrainSwitchImpact(for roomID: UUID) -> BrainSwitchImpact {
        guard let room = room(roomID) else {
            return BrainSwitchImpact(tokens: 0, messageCount: 0, isRoom: true, canCompact: false)
        }
        var turns: [ChatTurn] = []
        var shown = room.messages[...]
        var hasSummary = false
        if let cut = room.messages.lastIndex(where: { $0.contextNote?.kind == .rewritten }),
           let summary = room.messages[cut].contextNote?.summary {
            turns.append(ChatTurn(role: .user, content: "[Muster harness] The room conversation so far, compacted:\n\(summary)"))
            shown = room.messages[(cut + 1)...]
            hasSummary = true
        }
        let active = Conversation.windowed(
            shown,
            matching: { !$0.isError && $0.contextNote == nil && $0.activity == nil && (!$0.content.isEmpty || $0.hasPictures) },
            window: Conversation.window
        )
        for message in active {
            let speaker = message.author.flatMap { self.agent($0)?.name } ?? userName
            turns.append(ChatTurn(role: message.author == nil ? .user : .assistant, content: "\(speaker): \(message.contentWithContext)"))
        }
        guard !turns.isEmpty else {
            return BrainSwitchImpact(tokens: 0, messageCount: 0, isRoom: true, canCompact: false)
        }
        let tokens = PromptMakeup.measure(turns: turns, tools: []).sum
        let uncompactedCount = shown.filter {
            !$0.isError && $0.contextNote == nil && $0.activity == nil
                && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
        return BrainSwitchImpact(
            tokens: tokens,
            messageCount: active.count + (hasSummary ? 1 : 0),
            isRoom: true,
            canCompact: !isBusy(room: roomID) && uncompactedCount > 0
        )
    }
}
