import MusterCore
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let agent: Agent
    var now: Date?
    var initialDraft: String?
    var initialReply = false
    let onEdit: () -> Void
    @State private var draft = ""
    @State private var edit: AppModel.PromptEdit?
    /// How many rows are drawn, from the end. A long chat draws its latest page; Show earlier
    /// adds a page. Drawing dozens of tall bubbles at once is what makes switching chats lag.
    @State private var shownRows = ConversationPage.initial
    /// A message the panel's Work asked to see, until the chat has brought it into view.
    @State private var revealing: UUID?
    /// The message the next one answers, shown above the composer until it is sent or dismissed.
    private var replyingTo: ChatMessage? { model.replyTarget(in: .chat(agent.id)) }
    /// The teammate panel stays open or closed across teammates and launches.
    @AppStorage("showsTeammatePanel") private var showsPanel = false
    /// As wide as the person last dragged it.
    @AppStorage("teammatePanelWidth") private var panelWidth: Double?
    /// The first reply that arrived while the person was elsewhere, taken as the chat opens: the
    /// "New" line sits above it until they write.
    @State private var firstNew: UUID?
    /// In-conversation find bar (`⌘F`).
    @State private var showingFind = false
    @State private var findQuery = ""
    @State private var findMatchIndex = 0
    @State private var isAtBottom = true
    @State private var isDroppingFiles = false
    /// Non-observable scroll tracker so scrolling never re-evaluates `ChatView.body`.
    @State private var scrollTracker = ScrollPositionTracker()

    private var messages: [ChatMessage] { model.messages(for: agent.id) }
    private var findMatches: [UUID] {
        guard showingFind, !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return ConversationSearch.matchingMessageIDs(for: findQuery, in: messages)
    }
    private var activeFindMatchID: UUID? {
        let matches = findMatches
        guard !matches.isEmpty else { return nil }
        return matches[min(max(findMatchIndex, 0), matches.count - 1)]
    }
    /// Where this chat's file paths are relative to: its project, else its own workspace. Nil for a
    /// remote one, whose paths are not files here.
    private var fileRoot: URL? { model.localWorkspace(for: agent.id)?.root }
    private var isStreaming: Bool { model.isStreaming(agent.id) }

    var body: some View {
        GeometryReader { area in
            let panel = PanelLayout(available: area.size.width, preferred: panelWidth)
            let floating = showsPanel && panel.overlaysChat
            ZStack(alignment: .trailing) {
                conversation
                    .overlay(alignment: .topTrailing) {
                        if showingFind {
                            ConversationFindBar(
                                query: $findQuery,
                                matchCount: findMatches.count,
                                activeIndex: findMatches.isEmpty ? 0 : min(findMatchIndex, findMatches.count - 1),
                                onPrevious: { stepFind(-1) },
                                onNext: { stepFind(1) },
                                onClose: closeFind
                            )
                            .padding(.top, Theme.titleBand + 4)
                            .padding(.trailing, 14)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .overlay(alignment: .top) {
                        ChatHeader(agent: agent, isWorking: isStreaming, toolsBesideTitle: true)
                    }
                    .overlay(alignment: .topTrailing) {
                        ChatTools(agent: agent, showsPanel: $showsPanel, floating: floating, onEdit: onEdit)
                    }
                    .padding(.trailing, showsPanel && !floating ? panel.width + Theme.panelDivider : 0)
                    .disabled(floating)
                    .accessibilityHidden(floating)
                if floating {
                    Theme.panelScrim
                        .onTapGesture { showsPanel = false }
                        .accessibilityHidden(true)
                }
                if showsPanel {
                    HStack(spacing: 0) {
                        if !floating {
                            PanelEdge(layout: panel, preferred: $panelWidth)
                        }
                        TeammatePanel(
                            agent: agent,
                            isWorking: isStreaming,
                            width: panel.width,
                            now: now,
                            onEdit: onEdit,
                            onClose: { showsPanel = false }
                        ) {
                            revealing = $0
                            if floating { showsPanel = false }
                        }
                        .background {
                            Theme.sidebar
                                .shadow(color: Theme.panelShadow.shown(when: floating), radius: Theme.panelBlur)
                        }
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : Theme.settle, value: showsPanel)
        }
        .animation(reduceMotion ? nil : Theme.settle, value: messages.count)
        .animation(Theme.quick, value: showingFind)
        .onChange(of: messages.count) { model.markRead(agent.id) }
        .onChange(of: draft) { old, next in
            // Only notify the observable `drafts` map when crossing empty <-> non-empty so typing
            // every letter does not invalidate the Sidebar; full text is flushed on disappear.
            let wasEmpty = old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isEmpty = next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if wasEmpty != isEmpty { model.setDraft(next, for: agent.id) }
        }
        .onChange(of: findQuery) {
            let matches = findMatches
            findMatchIndex = max(0, matches.count - 1)
            if let target = matches.last { revealing = target }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterFindInConversation)) { _ in
            guard model.selectedAgentID == agent.id else { return }
            showingFind = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterFindNext)) { _ in
            guard model.selectedAgentID == agent.id, showingFind else { return }
            stepFind(1)
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterFindPrevious)) { _ in
            guard model.selectedAgentID == agent.id, showingFind else { return }
            stepFind(-1)
        }
        .sheet(item: $edit) { revision in
            PromptEditor(edit: revision)
        }
        .onAppear(perform: open)
        .onDisappear(perform: saveScrollPlace)
        .task(id: agent.id) {
            await model.refreshShipPRStatuses(in: agent.id)
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if messages.isEmpty {
                if model.call?.agentID == agent.id {
                    CallBar(agent: agent)
                        .padding(.top, Theme.titleBand)
                }
                AgentIntro(agent: agent) { draft = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { DotField(light: Theme.Dots.corner, ink: Theme.text.opacity(0.35)) }
                composerBlock
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        timeline
                            .environment(\.conversationScroller, ConversationScroller(conversation: agent.id, proxy: proxy, target: $revealing))
                            .environment(\.messageFlowActions, MessageFlowActions(
                                owner: agent.id,
                                canRegenerate: model.canRegenerateLastReply(in: agent.id),
                                isStreaming: isStreaming,
                                onEdit: editMessage,
                                onRegenerate: { model.regenerateLastReply(in: agent.id) }
                            ))
                    }
                    .scrollIndicators(.automatic)
                    .conversationAnchor(startAtBottom: model.scrollPlaces[agent.id]?.atBottom ?? true)
                    .followsBottom(startAtBottom: model.scrollPlaces[agent.id]?.atBottom ?? true, isAtBottom: $isAtBottom)
                    .tracksTopVisibleID { topID in
                        scrollTracker.topVisibleID = topID
                        guard !scrollTracker.restoringScroll else { return }
                        if !isAtBottom, let topID {
                            model.scrollPlaces[agent.id] = ChatScrollPlace(topMessageID: topID, atBottom: false, shownCount: shownRows)
                        }
                    }
                    .onChange(of: isAtBottom) { _, bottom in
                        guard !scrollTracker.restoringScroll else { return }
                        if bottom {
                            model.scrollPlaces[agent.id] = .bottom
                        } else if let topVisibleID = scrollTracker.topVisibleID {
                            model.scrollPlaces[agent.id] = ChatScrollPlace(topMessageID: topVisibleID, atBottom: false, shownCount: shownRows)
                        }
                    }
                    .onAppear {
                        if let saved = model.scrollPlaces[agent.id], !saved.atBottom, let targetID = saved.topMessageID {
                            scrollTracker.restoringScroll = true
                            isAtBottom = false
                            DispatchQueue.main.async {
                                proxy.scrollTo(targetID, anchor: .top)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    scrollTracker.restoringScroll = false
                                }
                            }
                        }
                    }
                    .onChange(of: messages.last?.content) {
                        guard isAtBottom else { return }
                        proxy.scrollTo(BottomAnchor.id, anchor: .bottom)
                    }
                    .onChange(of: messages.last?.handoff) {
                        guard isAtBottom else { return }
                        proxy.scrollTo(BottomAnchor.id, anchor: .bottom)
                    }
                    // The panel's Work or Command Palette asks for one of this chat's messages.
                    .onChange(of: revealing) { _, id in
                        guard let id else { return }
                        revealing = nil
                        reveal(id, with: proxy)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .musterRevealMessage)) { note in
                        guard let targetAgent = note.userInfo?["agentID"] as? UUID, targetAgent == agent.id,
                              let messageID = note.userInfo?["messageID"] as? UUID
                        else { return }
                        reveal(messageID, with: proxy)
                    }
                    .onChange(of: messages.count) {
                        let shouldFollow = isAtBottom || messages.last?.role == .user
                        guard shouldFollow else { return }
                        // After the insertion animation has laid the new row out.
                        DispatchQueue.main.async { proxy.scrollTo(BottomAnchor.id, anchor: .bottom) }
                    }
                    // The conversation starts under the name and scrolls on behind it.
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: Theme.titleBand)
                            if model.call?.agentID == agent.id {
                                CallBar(agent: agent)
                                    .padding(.bottom, 6)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    // The field floats over the end of the conversation, which scrolls on under
                    // it: through its glass on macOS 26, softened at the edge so words stay clear.
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 8) {
                            if !isAtBottom {
                                JumpToLatestButton {
                                    scrollTracker.restoringScroll = false
                                    model.scrollPlaces[agent.id] = .bottom
                                    withAnimation(reduceMotion ? nil : Theme.settle) {
                                        proxy.scrollTo(BottomAnchor.id, anchor: .bottom)
                                    }
                                }
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                            }
                            composerBlock
                        }
                        .animation(reduceMotion ? nil : Theme.quick, value: isAtBottom)
                        .modifier(UnderGlass())
                    }
                    .modifier(SoftBottomEdge())
                    .modifier(PlainTopEdge())
                }
            }
        }
        .overlay {
            if isDroppingFiles {
                FileDropOverlay()
                    .transition(.opacity)
            }
        }
        .animation(Theme.quick, value: isDroppingFiles)
        .dropDestination(for: URL.self) { items, _ in
            let files = items.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            model.attachFiles(files, in: .chat(agent.id))
            return true
        } isTargeted: { targeted in
            isDroppingFiles = targeted
        }
    }

    /// The conversation's rows, its latest page of them, with the time between them and the line
    /// where the person left off.
    private var timeline: some View {
        // Not lazy: a lazy stack guesses the height of rows it has not drawn, and with tall replies
        // near the end the bottom anchor lands past them on blank space.
        VStack(alignment: .leading, spacing: Theme.Conversation.timelineGap) {
            let page = TimelineRow.page(messages, limit: shownRows, live: isStreaming)
            let rows = page.rows
            let tail = foldTail(rows)
            let liveIndex = rows.count - (tail == nil ? 1 : 2)
            if page.total > rows.count {
                ShowEarlierButton(hidden: page.total - rows.count) { shownRows += ConversationPage.size }
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                let message = item.first
                let previous = index > 0 ? rows[index - 1].last : nil
                if TimeLabels.needsSeparator(before: message, after: previous) {
                    TimeSeparator(date: message.createdAt, now: now ?? .now, isFirst: previous == nil)
                }
                if let firstNew, item.contains(firstNew) {
                    NewLine()
                        .transition(.opacity)
                }
                let isLive = isStreaming && index == liveIndex
                ConversationRow(
                    item: item, agentID: agent.id, tint: agent.tint, isStreaming: isStreaming,
                    isLast: index == rows.count - 1, isLive: isLive, tail: tail,
                    thinkingSince: isLive ? tail.flatMap { model.thinking[$0] } : nil,
                    reply: ReplyAction(place: .chat(agent.id), model: model)
                )
                .equatable()
                .environment(\.localFileRoot, fileRoot)
                .padding(.top, startsNewSpeaker(message, after: previous) ? 8 : 0)
                .padding(.bottom, item.last.reactions == nil ? 0 : 12)
                .overlay {
                    if let active = activeFindMatchID, item.contains(active) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.5)
                            .padding(-4)
                            .allowsHitTesting(false)
                    }
                }
                .id(message.id)
                .transition(reduceMotion ? .opacity : .messageArrival)
            }
            Color.clear.frame(height: 1).id(BottomAnchor.id)
        }
        .timelineScrollTargets()
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: Theme.readingWidth + 56)
        .frame(maxWidth: .infinity)
        .tellsNarrow()
    }

    /// The message field with what sits around it: a missing key, a reply, the footer.
    private var composerBlock: some View {
            VStack(spacing: 8) {
                if model.needsKey(agent) {
                    MissingKeyNotice(agent: agent, providerName: model.provider(agent.providerID)?.name ?? "")
                }
                if let use = model.contextWarning(for: agent.id) {
                    ContextWarning(use: use, agentID: agent.id, isStreaming: isStreaming)
                        .transition(.opacity)
                }
                VStack(spacing: 0) {
                    if let replyingTo {
                        ReplyBanner(quote: model.quote(replyingTo, speaker: agent.id), reveal: {
                            revealing = replyingTo.id
                        }, onClose: {
                            model[composer: .chat(agent.id)].replyID = nil
                        })
                            .transition(.opacity.combined(with: .offset(y: 10)))
                    }
                    Composer(
                        placeholder: replyingTo == nil ? "Message \(agent.name)" : "Reply…",
                        text: $draft,
                        place: .chat(agent.id),
                        isStreaming: isStreaming,
                        accentTint: agent.tint,
                        onSend: send,
                        onStop: { model.stop(agent.id) },
                        onSlashCommand: runSlashCommand
                    )
                    .equatable()
                    .zIndex(1)
                }
                .animation(reduceMotion ? nil : Theme.settle, value: replyingTo?.id)
                ComposerFooter(agent: agent)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
            .padding(.top, 4)
            .frame(maxWidth: Theme.readingWidth + 48)
            .frame(maxWidth: .infinity)
    }

    /// While a teammate works, the reply it has not started writing yet, right after a fold: the
    /// fold is the line at work, so the reply keeps out of sight until its words come.
    private func foldTail(_ rows: [TimelineRow]) -> UUID? {
        guard isStreaming, rows.count >= 2, case let .message(reply) = rows[rows.count - 1],
              case .steps = rows[rows.count - 2], reply.role == .assistant, reply.isBlank,
              model.liveText(for: reply.id) != nil else { return nil }
        return reply.id
    }

    /// The chat opens: the "New" line goes above what came while the person was away, then it is
    /// all read; a draft or a reply handed in starts the field.
    private func open() {
        firstNew = model.firstUnread(in: agent.id)
        if let saved = model.scrollPlaces[agent.id], !saved.atBottom {
            shownRows = max(ConversationPage.initial, saved.shownCount)
            isAtBottom = false
        }
        if let initialDraft, !initialDraft.isEmpty {
            draft = initialDraft
        } else if draft.isEmpty {
            draft = model.draft(for: agent.id)
        }
        if initialReply {
            model[composer: .chat(agent.id)].replyID = messages.last { $0.role == .assistant && !$0.content.isEmpty }?.id
        }
        // Defer markRead one runloop tick so opening an unread chat never triggers a synchronous
        // second layout pass of Sidebar + ChatView on the very same click.
        let targetID = agent.id
        DispatchQueue.main.async { model.markRead(targetID) }
    }

    private func saveScrollPlace() {
        model.setDraft(draft, for: agent.id)
        guard !scrollTracker.restoringScroll else { return }
        if isAtBottom {
            model.scrollPlaces[agent.id] = .bottom
        } else if let topVisibleID = scrollTracker.topVisibleID {
            model.scrollPlaces[agent.id] = ChatScrollPlace(topMessageID: topVisibleID, atBottom: false, shownCount: shownRows)
        }
    }

    private func stepFind(_ delta: Int) {
        let matches = findMatches
        guard !matches.isEmpty else { return }
        findMatchIndex = (findMatchIndex + delta + matches.count) % matches.count
        revealing = matches[findMatchIndex]
    }

    private func closeFind() {
        showingFind = false
        findQuery = ""
        findMatchIndex = 0
    }

    /// Draws back far enough to hold the message, then brings it to the middle of the view.
    private func reveal(_ id: UUID, with proxy: ScrollViewProxy) {
        let all = TimelineRow.rows(messages, live: isStreaming)
        guard let index = all.firstIndex(where: { $0.contains(id) }) else { return }
        shownRows = max(shownRows, all.count - index)
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : Theme.settle) { proxy.scrollTo(all[index].first.id, anchor: .center) }
        }
    }

    private func startsNewSpeaker(_ message: ChatMessage, after previous: ChatMessage?) -> Bool {
        guard let previous else { return false }
        return previous.role != message.role || previous.author != message.author
    }

    /// Mid-answer the message still goes: it joins the teammate's next step.
    private func send(_ references: [Reference]) {
        // Writing back means the new part has been read.
        withAnimation(Theme.quick) { firstNew = nil }
        model.scrollPlaces[agent.id] = .bottom
        model.send(draft, to: agent.id, references: references, replyingTo: replyingTo?.id)
        draft = ""
    }

    private func editMessage(_ message: ChatMessage) {
        edit = model.prepareEdit(message.id, in: agent.id)
    }

    private func runSlashCommand(_ command: SlashCommand) {
        switch command {
        case .compact: model.compactNow(agent.id)
        case .retry: model.regenerateLastReply(in: agent.id)
        case .copy: TranscriptSharing.copy(agent, from: model)
        case .export: TranscriptSharing.export(agent, from: model)
        case .clear: Removal.conversation(with: agent, in: model).ask()
        case .synthesize, .review: break
        }
    }
}

private extension TimelineRow {
    /// The message the row ends on, for the speaker and time of what follows.
    var last: ChatMessage {
        switch self {
        case let .message(message): message
        case let .steps(steps), let .chain(steps), let .postDrafts(steps): steps[steps.count - 1]
        }
    }
}

private enum BottomAnchor {
    static let id = "bottom"
}

/// Where the person left off: a hairline in the accent color with "New" in its middle.
private struct NewLine: View {
    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color.accentColor.opacity(0.55)).frame(height: 1)
            Text("New")
                .font(Theme.marker)
                .tracking(0.6)
                .foregroundStyle(Color.accentColor)
            Rectangle().fill(Color.accentColor.opacity(0.55)).frame(height: 1)
        }
        .padding(.vertical, 8)
        .accessibilityLabel("New messages start here")
    }
}

/// The time between two stretches of a conversation, a chat's or a room's, centred and quiet.
struct TimeSeparator: View {
    let date: Date
    let now: Date
    /// The conversation's first row: less room above it.
    let isFirst: Bool

    var body: some View {
        Text(TimeLabels().separator(date, now: now))
            .font(Theme.meta)
            .foregroundStyle(Theme.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, isFirst ? 4 : 18)
            .padding(.bottom, 6)
    }
}
