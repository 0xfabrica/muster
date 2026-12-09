import MusterCore
import SwiftUI

/// The emoji on a message, pinned to the bubble's lower corner. Clicking the person's own takes it back.
struct ReactionBadges: View {
    let message: ChatMessage

    var body: some View {
        HStack(spacing: 3) {
            ForEach(message.reactionEmoji, id: \.self) { emoji in
                ReactionChip(message: message, emoji: emoji)
            }
        }
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

/// One emoji on a message, alone in a small round chip; more than one reaction adds a count.
/// Resting on it lists who left it, with their faces; a click takes back the person's own.
private struct ReactionChip: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let emoji: String
    @State private var hovering = false
    @State private var showsWho = false
    @State private var pending: Task<Void, Never>?

    private var reactions: [Reaction] { (message.reactions ?? []).filter { $0.emoji == emoji } }
    private var mine: Bool { reactions.contains { $0.author == nil } }
    private var teammates: [Agent] { reactions.compactMap { $0.author.flatMap(model.agent) } }

    var body: some View {
        Group {
            if mine {
                Button {
                    model.react(emoji, to: message.id)
                } label: {
                    chipContent
                }
                .buttonStyle(PressableStyle())
            } else {
                chipContent
            }
        }
        .onHover { inside in
            hovering = inside
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(for: inside ? .milliseconds(250) : Theme.hoverLinger)
                if !Task.isCancelled { showsWho = inside }
            }
        }
        .popover(isPresented: $showsWho, arrowEdge: .bottom) { who }
        // The system's own tooltip too, so the names show even where a popover cannot open.
        .help(label + (mine ? " · click to remove yours" : ""))
        .animation(Theme.quick, value: hovering)
        .accessibilityLabel(label)
    }

    private var chipContent: some View {
        HStack(spacing: 3) {
            Text(emoji).font(Theme.reactionEmoji)
            if reactions.count > 1 {
                Text("\(reactions.count)")
                    .font(Theme.count)
                    .foregroundStyle(Theme.secondary)
            }
        }
        .frame(minWidth: 26, minHeight: 26)
        .padding(.horizontal, reactions.count > 1 ? 6 : 0)
        .background(hovering && mine ? Theme.hover : Theme.canvas, in: Capsule())
        .overlay(Capsule().strokeBorder(mine ? Theme.secondary.opacity(0.45) : Theme.hairlineStrong, lineWidth: 1))
    }

    /// The people behind the emoji, one per line: the person first, then each teammate's face.
    private var who: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(emoji).font(Theme.reactionListEmoji)
                Text("Reacted").font(Theme.meta).foregroundStyle(Theme.tertiary)
            }
            if mine {
                Text(teammates.isEmpty ? "You · click to remove" : "You")
                    .font(Theme.rowDetail.weight(.medium))
                    .foregroundStyle(Theme.text)
            }
            ForEach(teammates) { agent in
                HStack(spacing: 6) {
                    AgentAvatar(agent: agent, size: 16)
                    Text(agent.name)
                        .font(Theme.rowDetail.weight(.medium))
                        .foregroundStyle(Theme.tint(agent.tint))
                }
            }
        }
        .padding(12)
        .frame(minWidth: 140, alignment: .leading)
    }

    private var label: String {
        let names = (mine ? ["You"] : []) + teammates.map(\.name)
        return "\(emoji) from \(names.joined(separator: ", "))"
    }
}

/// The few emoji the person reacts with, in a small popover.
struct EmojiPicker: View {
    let onPick: (String) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Reaction.quick, id: \.self) { emoji in
                Button { onPick(emoji) } label: {
                    Text(emoji)
                        .font(Theme.reactionPickEmoji)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("React \(emoji)")
            }
        }
        .padding(6)
    }
}
