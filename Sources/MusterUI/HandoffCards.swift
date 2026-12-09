import MusterCore
import SwiftUI

/// One teammate handing work to another: who, what was asked, and the answer once it is in.
/// Clicking it opens the other teammate's conversation, where the full exchange lives. When that
/// teammate holds its work, the answer waits here for Pass it on or Keep it.
///
/// Once settled cleanly without needing the person, a standalone handoff folds to a single inline
/// line (`Teammate → Asker  summary`) that expands to the full card on click.
struct HandoffCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage
    let handoff: Handoff
    let isLive: Bool
    var askerID: UUID? = nil
    @State private var hovering = false
    @State private var expandedWhenSettled = false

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
                if canFoldInline && !expandedWhenSettled {
                    compactLine(teammate: teammate, asker: askerID.flatMap { model.agent($0) })
                } else {
                    fullCard(teammate: teammate)
                }
            }
            .animation(reduceMotion ? nil : Theme.settle, value: expandedWhenSettled)
            .animation(Theme.settle, value: handoff.hold)
        }
    }

    /// Single-line inline handoff (`Teammate → Asker  summary`), expandable on click.
    private func compactLine(teammate: Agent, asker: Agent?) -> some View {
        Button {
            expandedWhenSettled = true
        } label: {
            HStack(spacing: 6) {
                AgentAvatar(agent: teammate, size: 17, mood: .idle)
                Text(teammate.name)
                    .font(Theme.rowDetail.weight(.medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let asker {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                    AgentAvatar(agent: asker, size: 17, mood: .idle)
                    Text(asker.name)
                        .font(Theme.rowDetail.weight(.medium))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                if !inlineSummary.isEmpty {
                    Text(inlineSummary)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 2)
                }
                if let label = outcomeLabel {
                    Text(label)
                        .font(Theme.tag)
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Image(systemName: "chevron.down")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(hovering ? Theme.secondary : Theme.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(hovering ? Theme.hover : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.quiet)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("Expand handoff from \(teammate.name)")
        // Keep the leading avatar flush with cards and bubbles when the hover pill is invisible.
        .padding(.leading, -8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fullCard(teammate: Agent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 6) {
                Button {
                    model.selectedAgentID = teammate.id
                } label: {
                    summary(teammate)
                }
                .buttonStyle(PressableStyle())
                .help("Open \(teammate.name)")

                if canFoldInline {
                    Button { expandedWhenSettled = false } label: {
                        Image(systemName: "chevron.up")
                            .font(Theme.Glyph.chevron)
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .clickable()
                    .help("Collapse handoff")
                }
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
                    working: pending.isEmpty ? nil : "Waiting on \(pending.map(\.name).formatted(.list(type: .and)))",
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
                            ThreadBubble(author: model.agent(model.selectedAgentID ?? UUID()), text: group.request, quote: nil)
                                .transition(.opacity.combined(with: .offset(y: -4)))
                        }
                    }
                    ForEach(cards, id: \.message.id) { card in
                        if Self.needsPerson(card.handoff) || card.handoff.reply == nil {
                            // Still going, or waiting for the person: the full card, with its buttons.
                            HandoffCard(message: card.message, handoff: card.handoff,
                                        isLive: isStreaming && card.handoff.reply == nil && !card.handoff.failed)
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
        .background(hovering ? Theme.hover : .clear, in: Capsule())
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
            .background(hovering ? Theme.hover : .clear, in: Capsule())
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
        HStack(alignment: .bottom, spacing: 8) {
            if let author { AgentAvatar(agent: author, size: 24) }
            VStack(alignment: .leading, spacing: 3) {
                if let author {
                    Text(author.name)
                        .font(Theme.memberName)
                        .foregroundStyle(Theme.tint(author.tint))
                        .padding(.leading, 4)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(MessageBubble.markdown(text, mentioning: model.agents))
                        .font(Theme.body)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let quote {
                        Text(quote).font(Theme.rowDetail).foregroundStyle(Theme.tertiary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
