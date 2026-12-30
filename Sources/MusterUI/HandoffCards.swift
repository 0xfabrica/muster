import MusterCore
import SwiftUI

/// A settled handoff opens its read-only exchange. Holds stay in the chat for approval.
struct HandoffCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage
    let handoff: Handoff
    let isLive: Bool
    let askerID: UUID
    @State private var hovering = false
    @State private var showsExchange = false

    private var waiting: Bool { handoff.hold == .waiting }

    /// A settled handoff that needs nothing from the person folds into a single inline line.
    private var canFoldInline: Bool {
        guard handoff.reply != nil, !handoff.failed, !waiting else { return false }
        if handoff.hold != .kept, handoff.outcome?.needsPerson == true { return false }
        return true
    }

    /// First non-empty line of the reply, plain text, for the compact inline summary.
    private var inlineSummary: String {
        if handoff.hold == .kept { return "Kept back" }
        if let change = handoff.routineHandoff {
            return change.problem == nil ? "Schedules transferred" : "Schedules unchanged"
        }
        guard let reply = handoff.reply else { return "" }
        let first = reply.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return first
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    /// Where the work stands, said only when it is not simply done.
    private var outcomeLabel: String? {
        switch handoff.outcome?.kind {
        case .unfinished: "Unfinished"
        case .blocked: "Blocked"
        case .needsDecision: "Needs your decision"
        case .nothingToDo: "Nothing to do"
        case .done, nil: nil
        }
    }

    var body: some View {
        if let teammate = model.agent(handoff.teammateID) {
            Group {
                if canFoldInline {
                    compactLine(teammate: teammate, asker: model.agent(askerID))
                } else {
                    fullCard(teammate: teammate)
                }
            }
            .sheet(isPresented: $showsExchange) {
                HandoffExchange(cardID: message.id, senderID: askerID, recipientID: teammate.id)
            }
            .animation(reduceMotion ? nil : Theme.settle, value: handoff.hold)
        }
    }

    /// Centered quiet divider (`Messaged [avatar] Name · summary`), opening the exchange sheet on click.
    private func compactLine(teammate: Agent, asker _: Agent?) -> some View {
        Button {
            showsExchange = true
        } label: {
            HStack(spacing: 6) {
                Text("Messaged")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
                AgentAvatar(agent: teammate, size: 17, mood: .idle)
                Text(teammate.name)
                    .font(Theme.rowDetail.weight(.medium))
                    .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let change = handoff.routineHandoff {
                    Text("·")
                        .foregroundStyle(Theme.tertiary)
                    Text(change.problem == nil ? "Schedules transferred" : "Schedules unchanged")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                } else if handoff.hold == .kept {
                    Text("· Kept back")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                }
                if let label = outcomeLabel {
                    Text(label)
                        .font(Theme.tag)
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.hover.shown(when: hovering), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.quiet)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("View exchange with \(teammate.name)")
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func fullCard(teammate: Agent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    model.selectedAgentID = teammate.id
                } label: {
                    summary(teammate)
                }
                .buttonStyle(PressableStyle())
                .help("Open \(teammate.name)")

                Button("View exchange") { showsExchange = true }
                    .buttonStyle(.textLink)
                    .font(Theme.control)
                    .fixedSize()
            }

            if waiting {
                HStack(spacing: 8) {
                    Text("\(teammate.name) waits for your OK before this goes back.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                    Spacer(minLength: 8)
                    Button("Keep it") { model.resolveApproval(message.id, approve: false) }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Keep it back (⌥⌘⌫)")
                    Button("Pass it on") { model.resolveApproval(message.id, approve: true) }
                        .buttonStyle(PrimaryButtonStyle())
                        .help("Pass it on (⌥⌘↩)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(hovering && !waiting ? Theme.raised : Theme.canvas)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(waiting ? Theme.secondary.opacity(0.5) : Theme.hairlineStrong, lineWidth: 1)
        )
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }

    private func summary(_ teammate: Agent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentAvatar(agent: teammate, size: 18, mood: isLive ? .working : handoff.failed ? .worried : .idle)
                Text("Asked \(teammate.name)")
                    .font(Theme.cardHeader)
                    .foregroundStyle(Theme.secondary)
                ModelChip(model: teammate.model, provider: nil)
                Spacer(minLength: 8)
                switch handoff.hold {
                case .waiting:
                    HStack(spacing: 5) {
                        Circle().fill(Theme.tint(.amber)).frame(width: 6, height: 6)
                        Text("Needs you")
                    }
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                case .kept:
                    Text("Kept back").font(Theme.caption).foregroundStyle(Theme.tertiary)
                case .passed, nil:
                    if let label = outcomeLabel {
                        HStack(spacing: 5) {
                            if handoff.outcome?.needsPerson == true {
                                Circle().fill(Theme.tint(.amber)).frame(width: 6, height: 6)
                            }
                            Text(label)
                        }
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                    } else {
                        Image(systemName: "arrow.up.right")
                            .font(Theme.Glyph.handoff)
                            .foregroundStyle(Theme.tertiary)
                            .opacity(hovering ? 1 : 0)
                    }
                }
            }
            Text(handoff.request)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
            Group {
                if let reply = handoff.reply {
                    VStack(alignment: .leading, spacing: 6) {
                        if !reply.isEmpty {
                            Text(MessageBubble.markdown(reply))
                                .foregroundStyle(handoff.hold == .kept ? Theme.secondary : Theme.text)
                                .lineLimit(waiting ? 12 : 4)
                        }
                        // What the person has to answer or supply is never cut by the line limit.
                        if handoff.hold != .kept, let outcome = handoff.outcome, outcome.needsPerson,
                           let detail = outcome.detail {
                            Text(detail)
                                .font(Theme.rowDetail.weight(.medium))
                                .foregroundStyle(Theme.text)
                        }
                    }
                } else if handoff.failed {
                    Text("\(teammate.name) couldn’t answer.")
                        .foregroundStyle(Theme.danger)
                } else {
                    HStack(spacing: 8) {
                        TypingDots(thinkingSince: model.thinking[message.id])
                        Text("\(teammate.name) is on it")
                            .foregroundStyle(Theme.tertiary)
                    }
                }
            }
            .font(Theme.body)
            .lineSpacing(3)
            .multilineTextAlignment(.leading)
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                Capsule().fill(Theme.tint(teammate.tint)).frame(width: 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Handoffs in a row, folded into one quiet line: how many messages went back and forth, with
/// whose faces. Opened, each message is a line of its own that unfolds into what was said. A
/// teammate still at work, an answer waiting for the person, or one that failed keeps its full
/// card, so nothing that needs the person hides in a fold.
struct ChainRow: View {
    @Environment(AppModel.self) private var model
    let handoffs: [ChatMessage]
    let askerID: UUID
    @State private var exchange: ChatMessage?
    let isStreaming: Bool
    /// Nil until the person opens or closes it; until then it follows the work.
    @State private var chosen: Bool?
    @State private var unfolded: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cards: [(message: ChatMessage, handoff: Handoff, teammate: Agent)] {
        handoffs.compactMap { message in
            guard let handoff = message.handoff, let teammate = model.agent(handoff.teammateID) else { return nil }
            return (message, handoff, teammate)
        }
    }
    private var pending: [Agent] { cards.filter { $0.handoff.reply == nil && !$0.handoff.failed }.map(\.teammate) }
    private var needsPerson: Bool { cards.contains { Self.needsPerson($0.handoff) } }

    private static func needsPerson(_ handoff: Handoff) -> Bool {
        handoff.hold == .waiting || handoff.failed || (handoff.hold != .kept && handoff.outcome?.needsPerson == true)
    }
    private var open: Bool { chosen ?? (!pending.isEmpty || needsPerson) }

    /// Requests that read the same are one message sent to several.
    private var sent: [(request: String, to: [Agent], at: Date)] {
        var groups: [(request: String, to: [Agent], at: Date)] = []
        for card in cards {
            if let index = groups.firstIndex(where: { $0.request == card.handoff.request }) {
                groups[index].to.append(card.teammate)
            } else {
                groups.append((card.handoff.request, [card.teammate], card.message.createdAt))
            }
        }
        return groups
    }

    var body: some View {
        let cards = cards
        let teammates = cards.map(\.teammate)
        let messages = sent.count + cards.filter { $0.handoff.reply != nil }.count
        VStack(spacing: 8) {
            Button { chosen = !open } label: {
                ThreadLine(
                    lead: pending.isEmpty ? "\(messages) message\(messages == 1 ? "" : "s") with" : nil,
                    faces: teammates,
                    label: teammates.count == 1 ? teammates[0].name : "\(teammates.count) teammates",
                    time: cards.first?.message.createdAt,
                    working: pending.isEmpty ? nil : "Waiting on \(pending.map(\.name).inWords)",
                    open: open
                )
            }
            .buttonStyle(.quiet)
            .accessibilityLabel(open ? "Fold the messages with \(teammates.count) teammates" : "Show the messages with \(teammates.count) teammates")

            if open {
                VStack(spacing: 6) {
                    ForEach(Array(sent.enumerated()), id: \.offset) { _, group in
                        let key = "sent:" + group.request
                        FoldLine(lead: "Sent to", faces: group.to,
                                 label: group.to.count == 1 ? group.to[0].name : "\(group.to.count) teammates",
                                 time: group.at, isOpen: unfolded.contains(key)) { toggle(key) }
                        if unfolded.contains(key) {
                            ThreadBubble(author: model.agent(askerID), text: group.request, quote: nil)
                                .transition(.opacity.combined(with: .offset(y: -4)))
                        }
                    }
                    ForEach(cards, id: \.message.id) { card in
                        if Self.needsPerson(card.handoff) || card.handoff.reply == nil {
                            // Still going, or waiting for the person: the full card, with its buttons.
                            HandoffCard(message: card.message, handoff: card.handoff,
                                        isLive: isStreaming && card.handoff.reply == nil && !card.handoff.failed, askerID: askerID)
                        } else if let reply = card.handoff.reply {
                            let key = "from:" + card.message.id.uuidString
                            let snippet = card.handoff.hold == .kept
                                ? "Kept back"
                                : reply.split(whereSeparator: \.isNewline)
                                    .map { $0.trimmingCharacters(in: .whitespaces) }
                                    .first { !$0.isEmpty }?
                                    .replacingOccurrences(of: "**", with: "")
                                    .replacingOccurrences(of: "`", with: "")
                            FoldLine(lead: "From", faces: [card.teammate], label: card.teammate.name,
                                     preview: snippet, time: card.message.createdAt, isOpen: unfolded.contains(key)) { toggle(key) }
                            if unfolded.contains(key) {
                                Button("View exchange with \(card.teammate.name)") { exchange = card.message }
                                    .buttonStyle(.textLink)
                                    .font(Theme.control)
                                ThreadBubble(author: card.teammate, text: reply,
                                             quote: card.handoff.hold == .kept ? "You kept this back." : nil)
                                    .transition(.opacity.combined(with: .offset(y: -4)))
                            }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : Theme.settle, value: open)
        .animation(reduceMotion ? nil : Theme.settle, value: unfolded)
        .sheet(item: $exchange) { card in
            if let recipient = card.handoff?.teammateID {
                HandoffExchange(cardID: card.id, senderID: askerID, recipientID: recipient)
            }
        }
    }

    private func toggle(_ key: String) {
        if unfolded.contains(key) { unfolded.remove(key) } else { unfolded.insert(key) }
    }
}

/// Faces side by side, each a little over the last, ringed so they read apart.
private struct FaceStack: View {
    let faces: [Agent]

    var body: some View {
        HStack(spacing: -5) {
            ForEach(faces.prefix(4)) { agent in
                AgentAvatar(agent: agent, size: 17)
                    .background(Circle().fill(Theme.canvas).padding(-1.5))
            }
        }
    }
}

/// The folded thread: "4 messages with [faces] 3 teammates 21:44", or, while someone works, what
/// it waits on, shimmering.
private struct ThreadLine: View {
    let lead: String?
    let faces: [Agent]
    let label: String
    let time: Date?
    let working: String?
    let open: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            if let lead { Text(lead).foregroundStyle(Theme.tertiary) }
            FaceStack(faces: faces)
            if let working {
                ShimmerText(text: working)
            } else {
                Text(label).foregroundStyle(hovering ? Theme.text : Theme.secondary).fontWeight(.medium)
            }
            if let time { Text(time, format: .dateTime.hour().minute()).foregroundStyle(Theme.tertiary).monospacedDigit() }
            Image(systemName: "chevron.down")
                .font(Theme.Glyph.chevron)
                .foregroundStyle(Theme.tertiary)
                .rotationEffect(.degrees(open ? 180 : 0))
        }
        .font(Theme.rowDetail)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Theme.hover.shown(when: hovering), in: Capsule())
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

/// One message in an opened thread: who sent it or whom it went to, and a chevron that unfolds it.
private struct FoldLine: View {
    let lead: String
    let faces: [Agent]
    let label: String
    var preview: String? = nil
    let time: Date
    let isOpen: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(lead).foregroundStyle(Theme.tertiary)
                FaceStack(faces: faces)
                Text(label).foregroundStyle(hovering ? Theme.text : Theme.secondary).layoutPriority(1)
                if let preview, !preview.isEmpty, !isOpen {
                    Text(preview)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 260, alignment: .leading)
                }
                Text(time, format: .dateTime.hour().minute()).foregroundStyle(Theme.tertiary).monospacedDigit()
                Image(systemName: "chevron.down")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(Theme.tertiary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .font(Theme.rowDetail)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Theme.hover.shown(when: hovering), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.quiet)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}

/// What one teammate said in the thread: its face, its name in its color, and the words.
private struct ThreadBubble: View {
    @Environment(AppModel.self) private var model
    let author: Agent?
    let text: String
    let quote: String?

    var body: some View {
        let agents = model.agents
        let style = MessageBubble.mentionStyle(agents)
        HStack(alignment: .bottom, spacing: 8) {
            if let author {
                AgentAvatar(agent: author, size: 24)
                    .padding(.bottom, 2)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let author {
                    Text(author.name)
                        .font(Theme.memberName)
                        .foregroundStyle(Theme.tint(author.tint))
                        .padding(.leading, 8)
                }
                VStack(alignment: .leading, spacing: 6) {
                    RichTextView(text: text, style: style) {
                        MessageBubble.markdown($0, mentioning: agents)
                    }
                    .equatable()
                    .font(Theme.Prose.body)
                    .lineSpacing(Theme.Prose.line)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    if let quote {
                        Text(quote).font(Theme.rowDetail).foregroundStyle(Theme.tertiary)
                    }
                }
                .padding(.horizontal, Theme.Prose.insetX)
                .padding(.vertical, Theme.Prose.insetY)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
                    shape.fill(Theme.Prose.surface)
                        .overlay(shape.strokeBorder(Theme.Prose.border, lineWidth: 1))
                }
            }
        }
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Read the request and its answer without switching chats or exposing another turn.
public struct HandoffExchange: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let cardID: UUID
    let senderID: UUID
    let recipientID: UUID

    public init(cardID: UUID, senderID: UUID, recipientID: UUID) {
        self.cardID = cardID
        self.senderID = senderID
        self.recipientID = recipientID
    }

    public var body: some View {
        VStack(spacing: Theme.Conversation.inset) {
            if let sender = model.agent(senderID), let recipient = model.agent(recipientID),
               let card = model.exchangeCard(cardID, from: senderID, to: recipientID),
               let handoff = card.handoff {
                HStack(spacing: Theme.Conversation.inset) {
                    participant(sender)
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.secondary)
                    participant(recipient)
                }
                .font(Theme.Header.title)
                .padding(Theme.Conversation.inset)
                .floatingCapsule()
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Prose.block) {
                        ThreadBubble(author: sender, text: handoff.request, quote: nil)
                        if let reply = handoff.reply {
                            ThreadBubble(author: recipient, text: reply, quote: holdLabel(handoff))
                        } else {
                            Text(handoff.failed ? "No reply received." : "Waiting for a reply…")
                                .font(Theme.rowDetail).foregroundStyle(Theme.secondary)
                        }
                    }
                    .padding(Theme.Conversation.inset)
                }
                if let change = handoff.routineHandoff {
                    RoutineTransferSummary(change: change)
                }
            } else {
                Spacer()
                Text("This exchange is no longer available.").foregroundStyle(Theme.secondary)
                Spacer()
            }
            HStack {
                Label("Read-only exchange", systemImage: "lock")
                    .font(Theme.rowDetail).foregroundStyle(Theme.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.Prose.block)
        .frame(width: Theme.cardWidth + Theme.Prose.block * 2, height: Theme.previewHeight)
        .sheetSurface()
    }

    private func participant(_ agent: Agent) -> some View {
        Button {
            dismiss()
            model.selectedAgentID = agent.id
        } label: {
            HStack(spacing: Theme.Conversation.panelActionGap) {
                AgentAvatar(agent: agent, size: Theme.Header.avatar)
                Text(agent.name).lineLimit(1)
            }
        }
        .buttonStyle(TextLinkStyle(color: Theme.text))
        .help("Open \(agent.name)’s chat")
    }

    private func holdLabel(_ handoff: Handoff) -> String? {
        switch handoff.hold {
        case .waiting: "Waiting for your approval. The sender has not seen this reply."
        case .kept: "You kept this reply back."
        case .passed: "You approved this reply."
        case nil: handoff.outcome?.kind == .done ? nil : handoff.outcome?.line
        }
    }
}

/// What happened to routines during a handoff, rendered as a quiet summary box.
private struct RoutineTransferSummary: View {
    private struct Entry: Identifiable {
        let id: String
        let icon: String
        let verb: String
        let text: String
        let muted: Bool
    }

    let change: RoutineHandoff

    private var entries: [Entry] {
        if let problem = change.problem {
            return [Entry(id: "problem", icon: "exclamationmark.circle", verb: "Schedules unchanged", text: problem, muted: true)]
        }
        let paused = change.paused.enumerated().map { idx, title in
            Entry(id: "paused-\(idx)-\(title)", icon: "pause.circle", verb: "Paused", text: title, muted: true)
        }
        let scheduled = change.scheduled.enumerated().map { idx, title in
            Entry(id: "scheduled-\(idx)-\(title)", icon: "clock", verb: "Scheduled", text: title, muted: false)
        }
        return paused + scheduled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(change.problem == nil ? "Routines transferred" : "Routines")
                .font(Theme.cardHeader)
                .foregroundStyle(Theme.secondary)
            ForEach(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: entry.icon)
                        .font(Theme.Glyph.cardLine)
                        .foregroundStyle(entry.muted ? Theme.tertiary : Theme.secondary)
                    Text("\(entry.verb) · ")
                        .font(Theme.Conversation.detail.weight(.medium))
                        .foregroundStyle(entry.muted ? Theme.secondary : Theme.text)
                        + Text(entry.text)
                        .font(Theme.Conversation.detail)
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
        .padding(Theme.Conversation.inset)
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: Theme.Conversation.edge)
        }
    }
}
