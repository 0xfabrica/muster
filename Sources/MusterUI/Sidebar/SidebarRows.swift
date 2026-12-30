import MusterCore
import SwiftUI

/// A room in the sidebar. It takes what it shows, not the room: a room changes with every piece of
/// a teammate's reply, and while someone has the floor the row only says who is writing.
struct RoomRow: View, Equatable {
    let name: String
    let members: [Agent]
    /// Who is writing right now, if the room is talking.
    let speakers: [Agent]
    /// The line under the name: who is writing, or the last message.
    let detail: String
    /// Unsent composer draft preview, shown when not selected and not actively speaking.
    var draftPreview: String? = nil
    /// When the last message came, if any did.
    let lastAt: Date?
    let isSelected: Bool
    /// Shared by the sidebar's rows, so the selection slides to the one clicked.
    var pill: Namespace.ID?
    let now: Date
    @State private var hovering = false

    nonisolated static func == (lhs: RoomRow, rhs: RoomRow) -> Bool {
        lhs.name == rhs.name && lhs.members == rhs.members && lhs.speakers == rhs.speakers && lhs.detail == rhs.detail
            && lhs.draftPreview == rhs.draftPreview && lhs.lastAt == rhs.lastAt && lhs.isSelected == rhs.isSelected
            && lhs.pill == rhs.pill && lhs.now == rhs.now
    }

    /// Who is writing, or who said the last thing and what.
    static func detail(of room: Room, members: [Agent], speakers: [Agent]) -> String {
        if speakers.count > 1 { return "\(speakers.count) teammates are writing…" }
        if let speaker = speakers.first { return "\(speaker.name) is writing…" }
        // A saved memory or a line about the context is not something anyone said.
        guard let last = room.messages.last(where: { $0.activity == nil && $0.contextNote == nil && !$0.isBlank }) else { return members.map(\.name).joined(separator: ", ") }
        let who = last.author.flatMap { id in members.first { $0.id == id }?.name } ?? "You"
        return "\(who): \(last.preview)"
    }

    var body: some View {
        HStack(spacing: 11) {
            RoomAvatar(members: members, size: Theme.Conversation.avatar, speakerIDs: speakers.map(\.id))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name)
                        .font(Theme.Conversation.name)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(lastAt.map { TimeLabels().short($0, now: now) } ?? "")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }
                if !isSelected, speakers.isEmpty, let draftPreview {
                    HStack(spacing: 4) {
                        Text("Draft:")
                            .font(Theme.Conversation.detail.weight(.medium))
                            .foregroundStyle(Theme.tint(.amber))
                        Text(draftPreview)
                            .font(Theme.Conversation.detail)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(detail)
                        .font(Theme.Conversation.detail)
                        .foregroundStyle(speakers.count == 1 ? Theme.tint(speakers[0].tint) : Theme.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, Theme.Conversation.rowPadding)
        .background { RowBackground(selected: isSelected, hovering: hovering, pill: pill) }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Conversation.rowRadius))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .gazeBlock()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct AgentRow: View {
    let agent: Agent
    let last: ChatMessage?
    let isWorking: Bool
    var isWaiting = false
    /// Count of open items waiting on the person for this teammate (approvals, choices, Ship PRs, etc.).
    var waitingCount = 0
    /// Kind label of the top waiting item (e.g. "Ship PR", "Choice", "Approval") when waitingCount == 1.
    var waitingLabel: String? = nil
    var unread = 0
    var draftPreview: String? = nil
    let isSelected: Bool
    /// Shared by the sidebar's rows, so the selection slides to the one clicked.
    var pill: Namespace.ID?
    let now: Date
    @State private var hovering = false
    /// A moment of joy after finishing a piece of work.
    @State private var pleased = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var needsAttention: Bool { isWaiting || waitingCount > 0 }
    private var badgeWaitingCount: Int { max(waitingCount, isWaiting ? 1 : 0) }

    private var detail: String {
        if needsAttention {
            if badgeWaitingCount > 1 { return "\(badgeWaitingCount) waiting for you" }
            if let waitingLabel, !waitingLabel.isEmpty { return "Waiting · \(waitingLabel)" }
            return "Waiting for you"
        }
        if isWorking { return "Working…" }
        if let last, !last.isError { return last.preview }
        if last?.isError == true { return "Couldn’t reach the model" }
        return "No messages yet"
    }

    /// Clean, uncluttered teammate name in the sidebar (role stays in the row tooltip).
    private var name: some View {
        Text(agent.name)
            .font(Theme.Conversation.name)
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .layoutPriority(1)
    }

    var body: some View {
        HStack(spacing: 11) {
            AgentAvatar(
                agent: agent,
                size: Theme.Conversation.avatar,
                mood: needsAttention ? .idle : isWorking ? .working : last?.isError == true ? .worried : pleased ? .happy : .idle,
                // Waiting: looks up at you.
                gaze: needsAttention ? CGPoint(x: 0, y: -0.8) : nil
            )
            .overlay(alignment: .bottomTrailing) {
                // Priority: waiting decision count, else working bubble, else unread replies count.
                if badgeWaitingCount > 0 {
                    WaitingBadge(count: badgeWaitingCount)
                        .offset(x: 5, y: 3)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                } else if isWorking {
                    WorkingBubble(tint: Theme.tint(agent.tint))
                        .offset(x: 7, y: 4)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                } else if unread > 0 {
                    UnreadBadge(count: unread)
                        .offset(x: 5, y: 3)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .animation(Theme.settle, value: badgeWaitingCount)
            .animation(Theme.settle, value: isWorking)
            .animation(Theme.settle, value: unread)
            // Lifts a little when the pointer arrives.
            .offset(y: hovering && !reduceMotion ? -2 : 0)
            .scaleEffect(hovering && !reduceMotion ? 1.06 : 1, anchor: .bottom)
            .animation(Theme.settle, value: hovering)
            .onChange(of: isWorking) { was, now in
                guard was, !now, last?.isError != true else { return }
                pleased = true
            }
            // The pleased look lasts a moment after the work ends.
            .settles($pleased, to: false, after: 2.4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    name
                    Spacer(minLength: 4)
                    Text(last.map { TimeLabels().short($0.createdAt, now: now) } ?? "")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }
                if !isSelected, !needsAttention, !isWorking, let draftPreview {
                    HStack(spacing: 4) {
                        Text("Draft:")
                            .font(Theme.Conversation.detail.weight(.medium))
                            .foregroundStyle(Theme.tint(.amber))
                        Text(draftPreview)
                            .font(Theme.Conversation.detail)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                } else if isWorking && !needsAttention {
                    ShimmerText(text: "Working…")
                        .frame(height: Theme.Conversation.previewHeight, alignment: .leading)
                } else {
                    Text(detail)
                        .font(Theme.Conversation.detail)
                        .foregroundStyle(needsAttention ? Theme.tint(.amber) : Theme.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, Theme.Conversation.rowPadding)
        .background { RowBackground(selected: isSelected, hovering: hovering, pill: pill) }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Conversation.rowRadius))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .gazeBlock()
        .help(agent.role.isEmpty ? agent.name : "\(agent.name) · \(agent.role)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// How many decisions or approvals wait for the person on this teammate.
struct WaitingBadge: View {
    let count: Int

    var body: some View {
        Text(count > 9 ? "9+" : "\(count)")
            .font(Theme.unreadCount)
            .foregroundStyle(.white)
            .padding(.horizontal, count > 9 ? 3.5 : 0)
            .frame(minWidth: 15, minHeight: 15)
            .background(Theme.tint(.amber), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.sidebar, lineWidth: 1.5))
            .accessibilityLabel("\(count) waiting for you")
    }
}

/// Three dots in a bubble on a working teammate's avatar, breathing in turn.
struct WorkingBubble: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PulsingDots(color: Theme.text, diameter: 3.5, step: 6, floor: 0.35, moving: !reduceMotion, still: 0.7)
            .frame(width: 15.5, height: 3.5)
        .padding(.horizontal, 5)
        .frame(height: 13)
        .background(Theme.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.sidebar, lineWidth: 1.5))
        .accessibilityHidden(true)
    }
}

/// How many replies came in since the chat was last open.
struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count > 9 ? "9+" : "\(count)")
            .font(Theme.unreadCount)
            .foregroundStyle(Theme.userText)
            .padding(.horizontal, count > 9 ? 3.5 : 0)
            .frame(minWidth: 15, minHeight: 15)
            .background(Theme.userBubble, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.sidebar, lineWidth: 1.5))
            .accessibilityLabel("\(count) new")
    }
}
