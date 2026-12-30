import MusterCore
import SwiftUI

/// One row of a teammate's conversation as it is drawn: a message or card, a run of folded steps,
/// or a chain of handoffs.
///
/// It takes values and compares them, so while a reply streams in, the rows whose messages have
/// not changed are not drawn again: only the chat around them is. What it reads from the model
/// (live words, names, a routine) is read in the branch that needs it, never the whole state.
struct ConversationRow: View, Equatable {
    @Environment(AppModel.self) private var model
    @Environment(\.conversationScroller) private var scroller
    let item: TimelineRow
    let agentID: UUID
    let tint: Tint
    /// The teammate is answering.
    let isStreaming: Bool
    /// The last row: it holds the reply still coming in.
    let isLast: Bool
    /// The row the teammate is at work in: the last one, or the fold before its `tail`.
    let isLive: Bool
    /// The reply hidden behind a working fold until its words come.
    let tail: UUID?
    /// Since when the model has been thinking, for the working fold.
    let thinkingSince: Date?
    let reply: ReplyAction

    nonisolated static func == (lhs: ConversationRow, rhs: ConversationRow) -> Bool {
        lhs.item == rhs.item && lhs.agentID == rhs.agentID && lhs.tint == rhs.tint
            && lhs.isStreaming == rhs.isStreaming && lhs.isLast == rhs.isLast && lhs.isLive == rhs.isLive
            && lhs.tail == rhs.tail && lhs.thinkingSince == rhs.thinkingSince && lhs.reply == rhs.reply
    }

    private var writing: Bool { isStreaming && isLast }

    var body: some View {
        switch item {
        case let .steps(steps):
            StepsRow(steps: steps, agentID: agentID, isLive: isLive, thinkingSince: thinkingSince)
        case let .postDrafts(posts):
            PostDraftsRow(messages: posts, agentID: agentID)
        case let .chain(handoffs):
            ChainRow(handoffs: handoffs, askerID: agentID, isStreaming: isStreaming)
        case let .message(message):
            if let quote = message.replyTo, message.role == .user {
                VStack(alignment: .trailing, spacing: 3) {
                    QuoteLine(quote: quote) { scroller?.reveal(quote.messageID) }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 6)
                    content(message)
                }
            } else {
                content(message)
            }
        }
    }

    /// A message as the card or bubble its content calls for.
    @ViewBuilder
    private func content(_ message: ChatMessage) -> some View {
        if let note = message.contextNote {
            ContextNoteLine(note: note)
                .padding(.vertical, 4)
        } else if message.routineID != nil {
            RoutineMarker(message: message, routine: model.routine(message.routineID))
                .padding(.vertical, 4)
        } else if let choice = message.choice {
            ChoiceCard(message: message, choice: choice, agentID: agentID)
                .padding(.vertical, 4)
        } else if let shipPR = message.shipPR {
            ShipPRCard(message: message, shipPR: shipPR, agentID: agentID)
                .padding(.vertical, 4)
        } else if let draft = message.draft {
            DraftCard(message: message, draft: draft, agentID: agentID)
                .padding(.vertical, 4)
        } else if let activity = message.activity {
            ActivityCard(message: message, activity: activity, agentID: agentID)
        } else if let note = message.voiceNote {
            VoiceNoteCard(message: message, note: note)
        } else if let table = message.table {
            DataTableCard(message: message, table: table, agentID: agentID)
                .padding(.vertical, 4)
        } else if let chart = message.chart {
            DataChartCard(chart: chart, tint: Theme.tint(tint))
                .padding(.vertical, 4)
        } else if let document = message.document {
            DocumentCard(message: message, document: document, agentID: agentID)
                .padding(.vertical, 4)
        } else if let plan = message.plan {
            PlanCard(plan: plan)
                .padding(.vertical, 4)
        } else if let handoff = message.handoff {
            HandoffCard(message: message, handoff: handoff, isLive: isStreaming && handoff.reply == nil && !handoff.failed, askerID: agentID)
        } else if let authorID = message.author {
            TeammateMessage(message: message, author: model.agent(authorID), recipientID: agentID)
        } else if let live = model.liveText(for: message.id) {
            // Words still streaming: this bubble watches them, the chat around it does not.
            LiveReplyBubble(
                live: live, message: message, isStreaming: writing, teammates: model.agents, person: model.userName,
                hidesUntilWords: message.id == tail
            )
            .environment(\.replyToMessage, reply)
        } else {
            MessageBubble(message: message, isStreaming: writing, teammates: model.agents, person: model.userName, isLast: isLast, accentTint: tint)
                // A reply streaming in redraws itself only, not every bubble above it.
                .equatable()
                .environment(\.replyToMessage, reply)
        }
    }
}
