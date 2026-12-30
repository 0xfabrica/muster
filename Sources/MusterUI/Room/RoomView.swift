import AppKit
import MusterCore
import SwiftUI

/// A group thread: you and several teammates, each on its own brain, passing the floor with @mentions.
struct RoomView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The room as the window listed it; the thread is read from the model here, so only this
    /// view, not the window around it, follows a reply streaming in.
    let listed: Room
    var now: Date?
    var initialDraft: String?
    let onEdit: () -> Void
    var onEditMember: (Agent) -> Void = { _ in }

    @State private var draft = ""
    /// The latest page of lines; Show earlier adds a page (see `ConversationPage`).
    @State private var shownLines = ConversationPage.initial
    /// The message the next one answers. Its author takes the floor unless someone else is named.
    private var replyingTo: ChatMessage? { model.replyTarget(in: .room(listed.id)) }
    @State private var showingPRSheet = false
    @State private var showingMemorySheet = false
    @State private var showingFind = false
    @State private var findQuery = ""
    @State private var findMatchIndex = 0
    @State private var revealingMessageID: UUID?
    @State private var isAtBottom = true
    @State private var isDroppingFiles = false
    /// Non-observable scroll tracker so scrolling never re-evaluates `RoomView.body`.
    @State private var scrollTracker = ScrollPositionTracker()
    /// Checked once off the main thread whenever the room's project folder changes.
    @State private var hasGitRepo = false

    private var room: Room { model.room(listed.id) ?? listed }
    private var members: [Agent] { room.memberIDs.compactMap { model.agent($0) } }
    private var isBusy: Bool { model.isBusy(room: room.id) }
    private var speakerIDs: [UUID] {
        let writing = model.roomWriters[room.id] ?? []
        return writing.isEmpty ? model.roomSpeakers[room.id].map { [$0] } ?? [] : writing
    }
    private var missingKeys: [Agent] { members.filter { model.needsKey($0) } }
    private var findMatches: [UUID] {
        guard showingFind, !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return ConversationSearch.matchingMessageIDs(for: findQuery, in: room.messages)
    }
    private var activeFindMatchID: UUID? {
        let matches = findMatches
        guard !matches.isEmpty else { return nil }
        return matches[min(max(findMatchIndex, 0), matches.count - 1)]
    }

    private var activeMemoryCount: Int {
        model.memories(in: room.id).count + model.crewMemories.count
    }

    var body: some View {
        VStack(spacing: 0) {
            RoomHeader(
                room: room, hasGitRepo: hasGitRepo, members: members, speakerIDs: speakerIDs, isBusy: isBusy,
                canSynthesize: model.canSynthesizeRoom(room.id),
                hasMessages: !room.messages.isEmpty,
                memoryCount: activeMemoryCount,
                onQuickReview: startQuickReview,
                onReviewPR: { showingPRSheet = true },
                onSynthesize: { model.synthesizeRoom(room.id) },
                onHandOffFixes: { model.handOffRoomFixes(room.id, to: $0) },
                onCompact: { model.compactRoom(room.id) },
                onClear: { Removal.conversation(in: room, of: model).ask() },
                onMemories: { showingMemorySheet = true },
                onCopyMarkdown: { TranscriptSharing.copy(room, from: model) },
                onExportMarkdown: { TranscriptSharing.export(room, from: model) },
                onEdit: onEdit,
                onEditMember: onEditMember
            )
            .equatable()

            if room.messages.isEmpty {
                RoomIntro(room: room, members: members, onMemories: { showingMemorySheet = true })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                composerBlock
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        threadTimeline(proxy: proxy)
                    }
                    .conversationAnchor(startAtBottom: model.scrollPlaces[room.id]?.atBottom ?? true)
                    .followsBottom(startAtBottom: model.scrollPlaces[room.id]?.atBottom ?? true, isAtBottom: $isAtBottom)
                    .tracksTopVisibleID { topID in
                        scrollTracker.topVisibleID = topID
                        guard !scrollTracker.restoringScroll else { return }
                        if !isAtBottom, let topID {
                            model.scrollPlaces[room.id] = ChatScrollPlace(topMessageID: topID, atBottom: false, shownCount: shownLines)
                        }
                    }
                    .onChange(of: isAtBottom) { _, bottom in
                        guard !scrollTracker.restoringScroll else { return }
                        if bottom {
                            model.scrollPlaces[room.id] = .bottom
                        } else if let topVisibleID = scrollTracker.topVisibleID {
                            model.scrollPlaces[room.id] = ChatScrollPlace(topMessageID: topVisibleID, atBottom: false, shownCount: shownLines)
                        }
                    }
                    .onAppear {
                        if let saved = model.scrollPlaces[room.id], !saved.atBottom, let targetID = saved.topMessageID {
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
                    .onChange(of: room.messages.last?.content) {
                        guard isAtBottom else { return }
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onChange(of: room.messages.count) {
                        let shouldFollow = isAtBottom || room.messages.last?.role == .user
                        guard shouldFollow else { return }
                        DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onChange(of: revealingMessageID) { _, id in
                        guard let id else { return }
                        revealingMessageID = nil
                        guard let index = room.messages.firstIndex(where: { $0.id == id }) else { return }
                        shownLines = max(shownLines, room.messages.count - index)
                        DispatchQueue.main.async {
                            withAnimation(reduceMotion ? nil : Theme.settle) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .musterRevealMessage)) { note in
                        guard let roomID = note.userInfo?["roomID"] as? UUID, roomID == room.id,
                              let messageID = note.userInfo?["messageID"] as? UUID
                        else { return }
                        revealingMessageID = messageID
                    }
                    // As in a chat: the thread scrolls on under the floating field.
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 8) {
                            if !isAtBottom {
                                JumpToLatestButton {
                                    scrollTracker.restoringScroll = false
                                    model.scrollPlaces[room.id] = .bottom
                                    withAnimation(reduceMotion ? nil : Theme.settle) {
                                        proxy.scrollTo("bottom", anchor: .bottom)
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
                            .padding(.top, 10)
                            .padding(.trailing, 14)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.settle, value: room.messages.count)
        .animation(Theme.quick, value: showingFind)
        .animation(Theme.quick, value: isDroppingFiles)
        .overlay {
            if isDroppingFiles {
                FileDropOverlay()
                    .transition(.opacity)
            }
        }
        .dropDestination(for: URL.self) { items, _ in
            handleDroppedFiles(items)
        } isTargeted: { targeted in
            isDroppingFiles = targeted
        }
        .onAppear {
            restoreDraft()
            if let saved = model.scrollPlaces[room.id], !saved.atBottom {
                shownLines = max(ConversationPage.initial, saved.shownCount)
                isAtBottom = false
            }
        }
        .onDisappear {
            model.setDraft(draft, for: room.id)
            guard !scrollTracker.restoringScroll else { return }
            if isAtBottom {
                model.scrollPlaces[room.id] = .bottom
            } else if let topVisibleID = scrollTracker.topVisibleID {
                model.scrollPlaces[room.id] = ChatScrollPlace(topMessageID: topVisibleID, atBottom: false, shownCount: shownLines)
            }
        }
        .task(id: room.projectURL) {
            let folder = room.projectURL
            let isRepo = await Task.detached(priority: .utility) {
                folder.map(Git.isRepository) == true
            }.value
            hasGitRepo = isRepo
        }
        .onChange(of: draft) { old, next in
            let wasEmpty = old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isEmpty = next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if wasEmpty != isEmpty { model.setDraft(next, for: room.id) }
        }
        .onChange(of: findQuery) {
            let matches = findMatches
            findMatchIndex = max(0, matches.count - 1)
            if let target = matches.last { revealingMessageID = target }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterFindInConversation)) { _ in
            guard model.selectedRoomID == room.id else { return }
            showingFind = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterFindNext)) { _ in
            guard model.selectedRoomID == room.id, showingFind else { return }
            stepFind(1)
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterFindPrevious)) { _ in
            guard model.selectedRoomID == room.id, showingFind else { return }
            stepFind(-1)
        }
        .sheet(isPresented: $showingPRSheet) {
            GitHubPRSheet(room: room)
        }
        .sheet(isPresented: $showingMemorySheet) {
            RoomMemorySheet(room: room, members: members)
        }
    }

    // MARK: - Subviews

    private func threadTimeline(proxy: ScrollViewProxy) -> some View {
        // Not lazy, like the chat: a lazy stack lands past tall replies on blank space.
        VStack(alignment: .leading, spacing: Theme.Conversation.timelineGap) {
            let first = max(0, room.messages.count - shownLines)
            if first > 0 {
                ShowEarlierButton(hidden: first) { shownLines += ConversationPage.size }
            }
            // Slice before enumerating so a long room does not walk its hidden prefix
            // every time a streamed line changes.
            ForEach(Array(room.messages.suffix(shownLines).enumerated()), id: \.element.id) { offset, message in
                let index = first + offset
                let previous = index > 0 ? room.messages[index - 1] : nil
                let separated = TimeLabels.needsSeparator(before: message, after: previous)
                if separated {
                    TimeSeparator(date: message.createdAt, now: now ?? .now, isFirst: previous == nil)
                }
                // A new speaker, or the same one after a time separator, says who it is again.
                let opensRun = previous?.author != message.author || previous?.role != message.role || separated
                Group {
                    if let note = message.contextNote {
                        ContextNoteLine(note: note)
                            .padding(.vertical, 4)
                    } else if let activity = message.activity,
                              activity.kind == .remember || activity.kind == .forget {
                        RoomMemoryActivityLine(activity: activity)
                            .padding(.vertical, 2)
                    } else if let author = message.author.flatMap({ model.agent($0) }) {
                        let isCurrent = isBusy && model.roomActiveLines[room.id]?.contains(message.id) == true
                        RoomLine(
                            roomID: room.id,
                            message: message, author: author, showsName: opensRun,
                            members: members, isSpeaking: isCurrent,
                            activity: isCurrent ? (model.roomLineActivity[message.id] ?? model.roomActivity[room.id]) : nil,
                            projectRoot: room.projectURL
                        )
                        .equatable()
                    } else {
                        PersonLine(message: message)
                            .equatable()
                    }
                }
                .padding(.top, opensRun && previous != nil ? 8 : 0)
                .padding(.bottom, message.reactions == nil ? 0 : 12)
                .overlay {
                    if activeFindMatchID == message.id {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.5)
                            .padding(-4)
                            .allowsHitTesting(false)
                    }
                }
                .id(message.id)
                .transition(reduceMotion ? .opacity : .messageArrival)
            }
            Color.clear.frame(height: 1).id("bottom")
        }
        .timelineScrollTargets()
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: Theme.readingWidth + 56)
        .frame(maxWidth: .infinity)
        .tellsNarrow()
        // Values compared by the room, not closures, so the rows can be skipped.
        .environment(\.replyToMessage, ReplyAction(place: .room(listed.id), model: model))
        .environment(\.conversationScroller, ConversationScroller(conversation: room.id, proxy: proxy, target: $revealingMessageID))
    }

    /// The message field with what sits around it: missing keys, live PR fetch notice, and a reply.
    private var composerBlock: some View {
        VStack(spacing: 8) {
            if isBusy, (model.roomActiveLines[room.id]?.isEmpty ?? true),
               let status = model.roomActivity[room.id], !status.isEmpty {
                HStack(spacing: 8) {
                    TypingDots(thinkingSince: nil)
                    Text(status)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Theme.raised, in: Capsule())
                .transition(.opacity)
            }
            if let first = missingKeys.first {
                KeyNotice(text: missingKeys.count == 1
                    ? "Add your \(model.provider(first.providerID)?.name ?? "") key so \(first.name) can join in."
                    : "\(missingKeys.map(\.name).joined(separator: ", ")) need keys before they can join in.")
            }
            VStack(spacing: 0) {
                if let replyingTo {
                    ReplyBanner(quote: model.quote(replyingTo, speaker: nil), reveal: {
                        revealingMessageID = replyingTo.id
                    }, onClose: {
                        model[composer: .room(listed.id)].replyID = nil
                    })
                        .transition(.opacity.combined(with: .offset(y: 10)))
                }
                Composer(
                    placeholder: replyingTo == nil ? "Message \(room.name)" : "Reply…",
                    text: $draft,
                    place: .room(room.id),
                    isStreaming: isBusy,
                    queuesWhileBusy: false,
                    onSend: sendDraft,
                    onStop: { model.stopRoom(room.id) },
                    onSlashCommand: runSlashCommand
                )
                .equatable()
                .zIndex(1)
            }
            .animation(reduceMotion ? nil : Theme.settle, value: replyingTo?.id)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
        .padding(.top, 4)
        .frame(maxWidth: Theme.readingWidth + 48)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions

    private func startQuickReview(_ prompt: String) {
        guard !isBusy else { return }
        model.post(prompt, to: room.id)
    }

    private func sendDraft(_ references: [Reference]) {
        guard !isBusy else { return }
        model.post(draft, to: room.id, references: references, replyingTo: replyingTo?.id)
        draft = ""
    }

    private func restoreDraft() {
        if let initialDraft, !initialDraft.isEmpty {
            draft = initialDraft
        } else if draft.isEmpty {
            draft = model.draft(for: room.id)
        }
    }

    private func handleDroppedFiles(_ items: [URL]) -> Bool {
        let files = items.filter(\.isFileURL)
        guard !files.isEmpty else { return false }
        model.attachFiles(files, in: .room(room.id))
        return true
    }

    private func stepFind(_ delta: Int) {
        let matches = findMatches
        guard !matches.isEmpty else { return }
        findMatchIndex = (findMatchIndex + delta + matches.count) % matches.count
        revealingMessageID = matches[findMatchIndex]
    }

    private func closeFind() {
        showingFind = false
        findQuery = ""
        findMatchIndex = 0
    }

    private func runSlashCommand(_ command: SlashCommand) {
        switch command {
        case .synthesize: model.synthesizeRoom(room.id)
        case .review: showingPRSheet = true
        case .compact: model.compactRoom(room.id)
        case .copy: TranscriptSharing.copy(room, from: model)
        case .export: TranscriptSharing.export(room, from: model)
        case .clear: Removal.conversation(in: room, of: model).ask()
        case .retry: break
        }
    }
}
