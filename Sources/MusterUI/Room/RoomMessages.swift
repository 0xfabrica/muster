import MusterCore
import SwiftUI

/// The person's message in a room, under what it answers when it is a reply.
///
/// It takes values and compares them, as the chat's `ConversationRow` does, so while a teammate
/// writes it is not drawn again: the way back to a quoted message goes through the room's
/// `ConversationScroller`, not a closure made anew with every piece of the reply.
struct PersonLine: View, Equatable {
    @Environment(AppModel.self) private var model
    @Environment(\.conversationScroller) private var scroller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage

    nonisolated static func == (lhs: PersonLine, rhs: PersonLine) -> Bool { lhs.message == rhs.message }

    var body: some View {
        if let quote = message.replyTo {
            VStack(alignment: .trailing, spacing: 3) {
                QuoteLine(quote: quote) { scroller?.reveal(quote.messageID, reduceMotion: reduceMotion) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 6)
                bubble
            }
        } else {
            bubble
        }
    }

    private var bubble: some View {
        MessageBubble(message: message, isStreaming: false, teammates: model.agents, person: model.userName)
    }
}

/// One teammate's line in a room: its face and name on the first line of a run, then plain bubbles.
struct RoomLine: View, Equatable {
    @Environment(AppModel.self) private var model
    let roomID: UUID
    let message: ChatMessage
    let author: Agent
    let showsName: Bool
    let members: [Agent]
    /// This teammate's line is the one still being written: only its face needs to move.
    let isSpeaking: Bool
    /// Read-only code inspection step currently running in a code room, if any.
    let activity: String?
    let projectRoot: URL?
    @State private var hovering = false
    @State private var picking = false

    nonisolated static func == (lhs: RoomLine, rhs: RoomLine) -> Bool {
        lhs.roomID == rhs.roomID
            && lhs.message == rhs.message && lhs.author == rhs.author && lhs.showsName == rhs.showsName
            && lhs.members == rhs.members && lhs.isSpeaking == rhs.isSpeaking
            && lhs.activity == rhs.activity && lhs.projectRoot == rhs.projectRoot
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if showsName {
                    AgentAvatar(agent: author, size: 26, mood: isSpeaking ? .working : message.isError ? .worried : .idle)
                } else {
                    Color.clear
                }
            }
            .frame(width: 26, height: 26)
            .padding(.top, showsName ? 22 : 0)

            VStack(alignment: .leading, spacing: 5) {
                if showsName {
                    RoomAuthorButton(author: author, roomID: roomID)
                }
                if let reasoning = message.reasoning, !reasoning.isEmpty {
                    ReasoningDisclosure(text: reasoning, seconds: message.thoughtFor, live: isSpeaking && message.content.isEmpty)
                }
                if let shown = message.shows.flatMap({ model.shownCard($0, of: author.id) }), let draft = shown.draft {
                    // The draft lives in the teammate's chat; sending it here sends that one.
                    DraftCard(message: shown, draft: draft, agentID: author.id)
                } else if let note = message.voiceNote, !message.isError {
                    VoiceNoteCard(message: message, note: note)
                } else {
                    messageContent
                }
                // The work goes on in the teammate's own chat: drafts and questions wait there.
                if message.tookOn != nil {
                    Button {
                        model.selectedAgentID = author.id
                    } label: {
                        HStack(spacing: 3) {
                            Text("Open \(author.name)’s chat")
                            Image(systemName: "chevron.right").font(Theme.Glyph.chevron)
                        }
                    }
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
                    .padding(.leading, 6)
                    .padding(.top, message.reactions == nil ? 0 : 12)
                }
                // Actions and time under the line, in a row always kept, shown on hover.
                if !message.isError, !message.content.isEmpty {
                    Color.clear
                        .frame(height: Theme.actionRow)
                        .padding(.top, message.reactions == nil || message.tookOn != nil ? 0 : 12)
                        .overlay(alignment: .leading) {
                            if hovering || picking {
                                MessageActions(message: message, picking: $picking)
                                    .fixedSize()
                                    .transition(.opacity)
                            }
                        }
                }
            }
            Spacer(minLength: 60)
        }
        .padding(.bottom, message.reactions == nil ? 0 : Theme.reactionRoom)
        .lingeringHover($hovering)
        .animation(Theme.quick, value: hovering)
        .animation(Theme.settle, value: message.reactions)
        // Faces in a thread are decoration: still unless they are the one speaking or the pointer
        // is on them. Only the teammate with the floor redraws while it writes.
        .environment(\.avatarsStill, true)
    }

    private var messageContent: some View {
        Group {
            if message.isError {
                Label(message.content, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.danger)
            } else if message.content.isEmpty {
                HStack(spacing: 8) {
                    TypingDots(thinkingSince: model.thinking[message.id])
                    if let activity, !activity.isEmpty {
                        Text(activity)
                            .font(Theme.smallDetail)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                }
            } else {
                let root = projectRoot ?? author.projectURL ?? model.workspace(for: author.id).root
                RichTextView(
                    text: message.content,
                    style: MessageBubble.mentionStyle(members, person: model.userName, root: root)
                ) {
                    MessageBubble.markdown($0, mentioning: members, person: model.userName, root: root)
                }.equatable()
            }
        }
        .font(Theme.body)
        .lineSpacing(4)
        .textSelection(.enabled)
        // Still waiting for words: the dots sit loose, without a bubble.
        .padding(.horizontal, message.content.isEmpty && !message.isError ? 4 : 15)
        .padding(.vertical, 10)
        .background(
            message.content.isEmpty && !message.isError ? Color.clear : Theme.raised,
            in: RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
        )
        .mentionsYou(!message.isError && PersonMention.found(in: message.content, name: model.userName))
        .overlay(alignment: .bottomLeading) {
            if message.reactions != nil {
                ReactionBadges(message: message).offset(x: 10, y: 16)
            }
        }
    }
}

/// Interactive teammate signature above a room message: clicking opens the same quick brain switcher
/// and editor popover as the room header chips, without adding closures to `RoomLine`.
private struct RoomAuthorButton: View {
    @Environment(AppModel.self) private var model
    let author: Agent
    let roomID: UUID
    @State private var open = false
    @State private var hovering = false

    private var modelLabel: String { model.displayModel(for: author) }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 6) {
                // Signed in the teammate's own color, so a busy room reads at a glance.
                Text(author.name)
                    .font(Theme.authorName)
                    .foregroundStyle(Theme.tint(author.tint))
                Text(modelLabel)
                    .font(Theme.caption)
                    .foregroundStyle(hovering || open ? Theme.secondary : Theme.tertiary)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                hovering || open ? Theme.hover : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("\(author.name) on \(modelLabel) — click to switch brain or edit")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            RoomMemberPopover(
                agentID: author.id,
                roomID: roomID,
                onEdit: { target in
                    NotificationCenter.default.post(
                        name: .musterEditTeammate,
                        object: nil,
                        userInfo: ["agentID": target.id.uuidString]
                    )
                },
                close: { open = false }
            )
        }
    }
}

/// A quiet inline note when a teammate saves or forgets a room/crew memory during a room turn.
struct RoomMemoryActivityLine: View {
    let activity: Activity

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: activity.kind == .remember ? "bookmark" : "bookmark.slash")
                .font(Theme.Glyph.smallButton)
                .foregroundStyle(Theme.tertiary)
            Text(activity.kind == .remember ? "Remembered: \(activity.subject)" : "Forgot: \(activity.subject)")
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.tertiary)
                .lineLimit(2)
            if let scope = activity.output, !scope.isEmpty {
                Text("· \(scope)")
                    .font(Theme.smallDetail)
                    .foregroundStyle(Theme.tertiary.opacity(0.8))
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 36)
    }
}

struct RoomIntro: View {
    @Environment(AppModel.self) private var model
    let room: Room
    let members: [Agent]
    var onMemories: () -> Void = {}
    @State private var hoveringMemories = false

    private var roomMemoryCount: Int { model.memories(in: room.id).count }
    private var crewMemoryCount: Int { model.crewMemories.count }

    private var memoryLabel: String {
        switch (roomMemoryCount, crewMemoryCount) {
        case (let r, 0): return r == 1 ? "1 room memory active" : "\(r) room memories active"
        case (0, let c): return c == 1 ? "1 crew memory active" : "\(c) crew memories active"
        case (let r, let c): return "\(r) room · \(c) crew memories active"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            RoomAvatar(members: members, size: 76)
            Text(room.name)
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Text(members.map(\.name).joined(separator: ", "))
                .font(Theme.body)
                .foregroundStyle(Theme.secondary)
            Text("Write to everyone, or @mention someone. \(members.first?.name ?? "The host") answers when nobody is mentioned, and they pass work to each other from there.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: 360)
                .padding(.top, 4)
            if roomMemoryCount + crewMemoryCount > 0 {
                Button(action: onMemories) {
                    HStack(spacing: 5) {
                        Image(systemName: "bookmark.fill")
                            .font(Theme.Glyph.smallButton)
                        Text(memoryLabel)
                            .font(Theme.smallDetail)
                    }
                    .foregroundStyle(hoveringMemories ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(hoveringMemories ? Theme.hover : Theme.raised, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .onHover { hoveringMemories = $0 }
                .animation(Theme.quick, value: hoveringMemories)
                .clickable()
                .help("Room and crew memories stay active even when you clear this room. Click to view or edit.")
                .padding(.top, 2)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, 40)
    }
}

/// A quiet line above the composer for something that blocks the conversation.
struct KeyNotice: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key")
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(Theme.secondary)
            Text(text)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            Spacer()
            SettingsLink {
                Text("Open Settings")
            }
            .buttonStyle(.textLink)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
