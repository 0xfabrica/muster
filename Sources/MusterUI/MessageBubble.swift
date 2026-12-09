import AppKit
import MusterCore
import SwiftUI

/// A reply while its words stream in: it reads its `LiveText`, so each piece redraws this bubble
/// and nothing else. The chat draws the finished message once the conversation holds the words.
struct LiveReplyBubble: View {
    let live: LiveText
    let message: ChatMessage
    let isStreaming: Bool
    let teammates: [Agent]
    let person: String
    /// The fold above is the line at work: nothing here until words come.
    var hidesUntilWords = false

    var body: some View {
        if hidesUntilWords, message.content.isEmpty, live.text.isEmpty, !message.isError {
            EmptyView()
        } else {
            MessageBubble(message: shown, isStreaming: isStreaming, teammates: teammates, person: person)
        }
    }

    private var shown: ChatMessage {
        var shown = message
        shown.content += live.text
        return shown
    }
}

struct MessageBubble: View, Equatable {
    nonisolated static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message == rhs.message && lhs.isStreaming == rhs.isStreaming && lhs.isLast == rhs.isLast
            && lhs.teammates == rhs.teammates && lhs.person == rhs.person
    }

    @Environment(AppModel.self) private var model
    @Environment(\.localFileRoot) private var fileRoot
    @Environment(\.messageFlowActions) private var flowActions
    let message: ChatMessage
    let isStreaming: Bool
    /// Handed in, never read from the model here: a bubble that reads the model is redrawn on
    /// every change to it, which while a reply streams is every bubble, many times a second.
    let teammates: [Agent]
    /// The person's name, so a reply that @mentions them is marked.
    var person = ""
    /// True only on the trailing row of a chat, where regenerating or retrying makes sense.
    var isLast = false
    @State private var hovering = false
    /// The emoji popover is open: the actions stay while the pointer is over it.
    @State private var picking = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 120)
                VStack(alignment: .trailing, spacing: 0) {
                    VStack(alignment: .trailing, spacing: 6) {
                        if let attachments = message.attachments, !attachments.isEmpty {
                            SentAttachments(references: attachments)
                        }
                        if !message.content.isEmpty {
                            MentionText(Self.highlightingReferences(message.content, teammates: teammates, root: fileRoot))
                                .font(Theme.body)
                                .foregroundStyle(Theme.userText)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 9)
                                .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous))
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if message.reactions != nil {
                            ReactionBadges(message: message).offset(x: -8, y: 16)
                        }
                    }
                    // Room for the chips hanging under the bubble.
                    .padding(.bottom, message.reactions == nil ? 0 : Theme.reactionRoom)
                    // A row always kept under it for its time and copy, shown while the pointer
                    // is on it: nothing moves, nothing is covered.
                    if !message.content.isEmpty {
                        Color.clear
                            .frame(height: Theme.actionRow)
                            .overlay(alignment: .trailing) {
                                if hovering {
                                    SentActions(message: message)
                                        .fixedSize()
                                        .transition(.opacity)
                                }
                            }
                    }
                }
            }
            .lingeringHover($hovering)
            .animation(Theme.quick, value: hovering)
            .animation(Theme.settle, value: message.reactions)
        case .assistant, .system, .tool:
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    // What the model reasoned, apart from the answer and folded until asked for.
                    if let reasoning = message.reasoning, !reasoning.isEmpty {
                        ReasoningDisclosure(text: reasoning, seconds: message.thoughtFor, live: isStreaming && message.content.isEmpty)
                    }
                    Group {
                        if message.isError {
                            VStack(alignment: .leading, spacing: 8) {
                                Label {
                                    Text(message.content)
                                } icon: {
                                    Image(systemName: "exclamationmark.circle")
                                }
                                .foregroundStyle(Theme.danger)
                                if isLast, let flow = flowActions, flow.canRegenerate {
                                    Button("Try again") { flow.onRegenerate() }
                                        .buttonStyle(.pill)
                                }
                            }
                        } else if message.content.isEmpty {
                            TypingDots(thinkingSince: model.thinking[message.id], doing: model.nowDoing(forReply: message.id))
                        } else {
                            RichTextView(
                                text: message.content,
                                style: MessageBubble.mentionStyle(teammates, person: person, root: fileRoot)
                            ) {
                                MessageBubble.markdown($0, mentioning: teammates, person: person, root: fileRoot)
                            }.equatable()
                        }
                    }
                    .font(Theme.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    // Still waiting for words: the status line sits loose, without a bubble.
                    .padding(.horizontal, message.content.isEmpty && !message.isError ? 4 : 15)
                    .padding(.vertical, 10)
                    .background(
                        message.content.isEmpty && !message.isError ? Color.clear : Theme.raised,
                        in: RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
                    )
                    // No wider than the cards around it, so the right edges agree.
                    .frame(maxWidth: Theme.cardWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .mentionsYou(!message.isError && PersonMention.found(in: message.content, name: person))
                    .overlay(alignment: .topTrailing) {
                        if message.isPinned {
                            Image(systemName: "pin.fill")
                                .font(Theme.Glyph.forwarded)
                                .foregroundStyle(Theme.tint(.amber))
                                .padding(6)
                                .help("Pinned message")
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if message.reactions != nil {
                            ReactionBadges(message: message).offset(x: 10, y: 16)
                        }
                    }
                    .padding(.bottom, message.reactions == nil ? 0 : Theme.reactionRoom)
                    // The actions and the time sit in a row under the bubble that is always kept,
                    // so showing them moves nothing and never covers the words. The row is
                    // empty until the pointer comes: a hidden one under every bubble was rebuilt
                    // with each piece of a streaming reply.
                    if !message.isError, !message.content.isEmpty {
                        Color.clear
                            .frame(height: Theme.actionRow)
                            .overlay(alignment: .leading) {
                                if (hovering || picking) && !isStreaming {
                                    MessageActions(message: message, isLast: isLast, picking: $picking)
                                        .fixedSize()
                                        .transition(.opacity)
                                }
                            }
                    }
                }
                Spacer(minLength: 40)
            }
            .lingeringHover($hovering)
            .animation(Theme.quick, value: hovering)
            .animation(Theme.settle, value: message.reactions)
        }
    }

    /// The person's own text with each @mention and /command set in the reference style.
    /// Teammate names are matched whole, so "@Equipo de Marketing" lights up as one.
    /// A teammate's @mention also links to it, so resting on it opens its card as in replies.
    static func highlightingReferences(_ text: String, teammates: [Agent] = [], root: URL? = nil) -> AttributedString {
        // Asked for on every redraw of the bubble, hover included: kept like the replies' Markdown.
        let key = "you\u{3}" + mentionStyle(teammates) + teammates.map(\.id.uuidString).joined() + rootKey(root)
        return RenderCache.inline(text, key: key) {
            referencesMarked(text, teammates: teammates).linkingFiles(in: root)
        }
    }

    private static func referencesMarked(_ text: String, teammates: [Agent]) -> AttributedString {
        var string = AttributedString(text)
        func mark(_ range: Range<String.Index>, link: URL? = nil) {
            guard let lower = AttributedString.Index(range.lowerBound, within: string),
                  let upper = AttributedString.Index(range.upperBound, within: string) else { return }
            string[lower..<upper].font = Theme.bodyEmphasis
            string[lower..<upper].foregroundColor = Theme.referenceOnUser
            if let link { string[lower..<upper].link = link }
        }
        var covered: [Range<String.Index>] = []
        // Longest names first, so "@Equipo de Marketing" wins over a shorter "@Equipo".
        for agent in teammates.sorted(by: { $0.name.count > $1.name.count }) {
            var start = text.startIndex
            while let found = text.range(of: "@" + agent.name, options: .caseInsensitive, range: start..<text.endIndex) {
                if !covered.contains(where: { $0.overlaps(found) }) {
                    covered.append(found)
                    mark(found, link: TeammateLink.url(for: agent.id))
                }
                start = found.upperBound
            }
        }
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            let word = start..<end
            if text[word].count > 1, let first = text[word].first, first == "@" || first == "/",
               !covered.contains(where: { $0.overlaps(word) }) {
                mark(word)
            }
            start = end < text.endIndex ? text.index(after: end) : end
        }
        return string
    }

    static func markdown(_ text: String) -> AttributedString {
        RenderCache.inline(text, key: "") {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            var string = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
            for run in string.runs where run.inlinePresentationIntent?.contains(.code) == true {
                string[run.range].font = Theme.codeFont
                string[run.range].backgroundColor = Theme.inlineCode
            }
            return string
        }
    }

    /// Markdown with each @Name of a teammate in bold and in the teammate's color, so a report
    /// from the crew reads at a glance as who did what.
    static func markdown(_ text: String, mentioning agents: [Agent], person: String = "", root: URL? = nil) -> AttributedString {
        // Skip building the full crew mention key when there is no `@` in this block.
        let key = text.contains("@") ? (mentionStyle(agents, person: person) + rootKey(root)) : rootKey(root)
        return RenderCache.inline(text, key: key) {
            mentions(in: text, agents: agents, person: person).linkingFiles(in: root)
        }
    }

    /// What `markdown(_:mentioning:)` depends on: each teammate's name and color, the person's,
    /// and the folder its file paths resolve inside.
    static func mentionStyle(_ agents: [Agent], person: String = "", root: URL? = nil) -> String {
        agents.map { "\($0.name)\u{1}\($0.tint.rawValue)" }.joined(separator: "\u{2}") + "\u{3}" + person + rootKey(root)
    }

    private static func rootKey(_ root: URL?) -> String {
        root.map { "\u{4}" + $0.standardizedFileURL.path } ?? ""
    }

    private static func mentions(in text: String, agents: [Agent], person: String = "") -> AttributedString {
        var string = markdown(text)
        // Fast path: most paragraphs in 1-on-1 chats have no `@` mention at all.
        guard text.contains("@") else { return string }
        // The person, in the system accent: what is yours, as macOS marks it.
        for name in PersonMention.names(for: person) {
            var searchRange = string.startIndex..<string.endIndex
            while let found = string[searchRange].range(of: "@\(name)", options: [.caseInsensitive, .diacriticInsensitive]) {
                if string[found].foregroundColor == nil {
                    string[found].font = Theme.bodyEmphasis
                    string[found].foregroundColor = Theme.mentionedYou
                }
                searchRange = found.upperBound..<string.endIndex
            }
        }
        // Longest names first, so "@Inbox Keeper" is not taken for "@Inbox".
        for agent in agents.sorted(by: { $0.name.count > $1.name.count }) {
            var searchRange = string.startIndex..<string.endIndex
            while let found = string[searchRange].range(of: "@\(agent.name)", options: [.caseInsensitive, .diacriticInsensitive]) {
                if string[found].foregroundColor == nil {
                    string[found].font = Theme.bodyEmphasis
                    string[found].foregroundColor = Theme.tint(agent.tint)
                    // A click opens that teammate's chat, with who it is beside it.
                    string[found].link = TeammateLink.url(for: agent.id)
                }
                searchRange = found.upperBound..<string.endIndex
            }
        }
        return string
    }
}

extension View {
    /// A teammate's words that name the person: a line in the system accent beside them, as Mail
    /// marks a message that is yours.
    func mentionsYou(_ on: Bool) -> some View {
        overlay(alignment: .leading) {
            if on {
                Capsule()
                    .fill(Theme.mentionedYou)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                    .offset(x: -9)
                    .accessibilityLabel("Mentions you")
            }
        }
    }
}

/// A message's time in the person's own clock, the hour always in two digits: "03:08" in Spain,
/// "03:08 AM" where the clock has twelve hours.
enum MessageClock {
    static func text(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
    }
}

/// Under the person's own message: when it went, copy, and edit & resend.
private struct SentActions: View {
    @Environment(\.messageFlowActions) private var flowActions
    let message: ChatMessage
    @State private var copied = false

    var body: some View {
        HStack(spacing: 2) {
            Text(MessageClock.text(message.createdAt))
                .font(Theme.meta.monospacedDigit())
                .foregroundStyle(Theme.tertiary)
            Text("·").font(Theme.meta).foregroundStyle(Theme.tertiary).padding(.horizontal, 2)
            ActionIcon(symbol: copied ? "checkmark" : "doc.on.doc", help: copied ? "Copied" : "Copy the message") {
                Pasteboard.copy(message.content)
                copied = true
            }
            .settles($copied, to: false, after: 1.4)
            if let flow = flowActions, !flow.isStreaming {
                ActionIcon(symbol: "pencil", help: "Edit and resend") {
                    flow.onEdit(message)
                }
            }
        }
    }
}

/// One of a reply's actions: a quiet glyph that brightens on a soft round ground under the pointer.
private struct ActionIcon: View {
    let symbol: String
    let help: String
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(Theme.Glyph.messageAction)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 26, height: 26)
                .background(hovering ? Theme.hover : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Quiet actions beside a reply, shown on hover: copy, react, reply, its timeline.
extension View {
    /// Hover over the whole row, margins included, that lets go only after the pointer has been
    /// away a moment: the actions beside a bubble sit past its edge, and crossing to them must
    /// not hide them.
    func lingeringHover(_ hovering: Binding<Bool>) -> some View {
        modifier(LingeringHover(hovering: hovering))
    }
}

private struct LingeringHover: ViewModifier {
    @Binding var hovering: Bool
    @State private var leaving: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onHover { inside in
                leaving?.cancel()
                if inside {
                    hovering = true
                } else {
                    leaving = Task { @MainActor in
                        try? await Task.sleep(for: Theme.hoverLinger)
                        if !Task.isCancelled { hovering = false }
                    }
                }
            }
    }
}

struct MessageActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.replyToMessage) private var reply
    @Environment(\.messageFlowActions) private var flowActions
    let message: ChatMessage
    var isLast = false
    @Binding var picking: Bool
    @State private var copied = false

    var body: some View {
        HStack(spacing: 0) {
            action(copied ? "checkmark" : "doc.on.doc", help: copied ? "Copied" : "Copy the reply") {
                Pasteboard.copy(message.content)
                copied = true
            }
            .settles($copied, to: false, after: 1.4)
            action("face.smiling", help: "React") { picking.toggle() }
                .popover(isPresented: $picking, arrowEdge: .top) {
                    EmojiPicker { emoji in
                        model.react(emoji, to: message.id)
                        picking = false
                    }
                }
            if let reply {
                action("arrowshape.turn.up.left", help: "Reply") { reply(message) }
            }
            action(message.isPinned ? "pin.slash" : "pin", help: message.isPinned ? "Unpin" : "Pin message") {
                model.togglePinMessage(message.id)
            }
            ForwardMessageMenu(message: message)
            if isLast, let flow = flowActions, flow.canRegenerate {
                action("arrow.clockwise", help: "Try again") { flow.onRegenerate() }
            }
            // Kept for this session's latest answers only (ADR 0046).
            if let timeline = model.timelines.timeline(containing: message.id) {
                action("chart.bar.xaxis", help: "How this answer went") { model.shownTimelineID = timeline.id }
            }
            // When it was said, in the person's own clock, only while the pointer is here.
            Text(MessageClock.text(message.createdAt))
                .font(Theme.meta.monospacedDigit())
                .foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 6)
        }
        .padding(.leading, 4)
    }

    private func action(_ symbol: String, help: String, perform: @escaping () -> Void) -> some View {
        ActionIcon(symbol: symbol, help: help, perform: perform)
        .accessibilityLabel(help)
    }
}

/// Forwards a reply into another teammate's chat or room as a clean attributed quote in its draft.
private struct ForwardMessageMenu: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    @State private var hovering = false

    private var sourceName: String {
        if let author = message.author, let agent = model.agent(author) { return agent.name }
        if let selected = model.selectedAgentID, let agent = model.agent(selected) { return agent.name }
        if let roomID = model.selectedRoomID, let room = model.room(roomID) { return room.name }
        return "Teammate"
    }

    var body: some View {
        let targets = model.agents.filter { !$0.isHidden && $0.id != model.selectedAgentID }
        let rooms = model.roomList.filter { $0.id != model.selectedRoomID }
        if !targets.isEmpty || !rooms.isEmpty {
            Menu {
                if !targets.isEmpty {
                    Section("Teammates") {
                        ForEach(targets) { target in
                            Button(target.name) {
                                model.forwardMessage(message, from: sourceName, toAgent: target.id)
                            }
                        }
                    }
                }
                if !rooms.isEmpty {
                    Section("Rooms") {
                        ForEach(rooms) { room in
                            Button(room.name) {
                                model.forwardMessage(message, from: sourceName, toRoom: room.id)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "arrowshape.turn.up.right")
                    .font(Theme.Glyph.messageAction)
                    .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                    .frame(width: 26, height: 26)
                    .background(hovering ? Theme.hover : .clear, in: Circle())
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.quiet)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
            .clickable()
            .help("Forward to another teammate or room")
            .accessibilityLabel("Forward message")
        }
    }
}

/// A message another teammate sent to this one: on the asking side, signed with its face and
/// the time. The signature opens the sender's chat, where the whole exchange is.
struct TeammateMessage: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let author: Agent?

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 120)
            VStack(alignment: .trailing, spacing: 4) {
                Button {
                    if let author { model.selectedAgentID = author.id }
                } label: {
                    HStack(spacing: 4) {
                        Text(author.map { "From \($0.name)" } ?? "From a teammate")
                        Text("·")
                        Text(MessageClock.text(message.createdAt))
                        if author != nil { Image(systemName: "arrow.up.forward").font(Theme.Glyph.forwarded) }
                    }
                    .font(Theme.meta)
                    .foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(PressableStyle())
                .disabled(author == nil)
                .help(author.map { "Open \($0.name)'s chat" } ?? "")
                Text(message.content)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
                            .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                    )
            }
            if let author {
                AgentAvatar(agent: author, size: 22)
                    .padding(.bottom, 4)
            }
        }
    }
}
