import Foundation

/// Daily-flow ergonomics: regenerate the last reply, rewind to edit a sent message, and resolve
/// pending approvals straight from the keyboard or menu bar.
extension AppModel {
    /// A live approval or held handoff card waiting in a teammate's chat that can be acted on with
    /// a single yes/no (excludes `.loginRequest`, which needs the inline credential form).
    public struct PendingApproval: Equatable, Sendable {
        public let messageID: UUID
        public let subject: String
        public let approveLabel: String
        public let denyLabel: String

        public init(messageID: UUID, subject: String, approveLabel: String, denyLabel: String) {
            self.messageID = messageID
            self.subject = subject
            self.approveLabel = approveLabel
            self.denyLabel = denyLabel
        }
    }

    /// The latest pending approval, held handoff, or Ship PR card in `agentID`'s chat that can be
    /// resolved with one click or shortcut.
    public func pendingApproval(in agentID: UUID) -> PendingApproval? {
        if isWaitingForApproval(agentID) {
            for message in messages(for: agentID).reversed() {
                if let activity = message.activity, activity.status == .waiting, activity.kind != .loginRequest {
                    return PendingApproval(
                        messageID: message.id,
                        subject: activity.subject,
                        approveLabel: Self.approvalLabel(for: activity),
                        denyLabel: activity.kind == .handOver ? "Not now" : "Deny"
                    )
                }
                if let handoff = message.handoff, handoff.hold == .waiting {
                    let target = agent(handoff.teammateID)?.name ?? "Teammate"
                    return PendingApproval(
                        messageID: message.id,
                        subject: "\(target)’s answer waits",
                        approveLabel: "Pass it on",
                        denyLabel: "Keep it"
                    )
                }
            }
        }
        let all = messages(for: agentID)
        let tailStart = max(0, all.count - ShipPR.typedApprovalWindow)
        for message in all[tailStart...].reversed() {
            if let shipPR = message.shipPR, shipPR.isWaiting {
                return PendingApproval(
                    messageID: message.id,
                    subject: "Ship \(shipPR.slug)",
                    approveLabel: "Approve",
                    denyLabel: "Deny"
                )
            }
        }
        return nil
    }

    /// Approves or denies the active pending card in `agentID`'s chat. Returns `true` if one was
    /// waiting and resolved.
    @discardableResult
    public func resolvePendingApproval(in agentID: UUID, approve: Bool) -> Bool {
        guard let pending = pendingApproval(in: agentID) else { return false }
        if message(pending.messageID, in: agentID)?.shipPR?.isWaiting == true {
            resolveShipPR(pending.messageID, of: agentID, approve: approve)
            return true
        }
        answerApproval(pending.messageID, of: agentID, approve: approve)
        return true
    }

    /// True when the chat is idle and has a user prompt whose trailing reply (or error) can be
    /// cleanly regenerated.
    public func canRegenerateLastReply(in agentID: UUID) -> Bool {
        guard !isStreaming(agentID), agent(agentID) != nil else { return false }
        let history = messages(for: agentID)
        guard let lastUserIndex = history.lastIndex(where: { $0.role == .user && $0.author == nil }) else {
            return false
        }
        return lastUserIndex < history.count - 1
    }

    /// Drops everything after the last message from the person and asks the teammate to answer it
    /// again — ideal after an error or after switching brains in the header.
    public func regenerateLastReply(in agentID: UUID) {
        guard canRegenerateLastReply(in: agentID) else { return }
        state.updateConversation(for: agentID) { conversation in
            guard let lastUserIndex = conversation.messages.lastIndex(where: { $0.role == .user && $0.author == nil }) else {
                return
            }
            let keepCount = lastUserIndex + 1
            if conversation.messages.count > keepCount {
                conversation.messages.removeSubrange(keepCount...)
            }
        }
        save()
        streamingAgentIDs.insert(agentID)
        runs[agentID] = Task { [weak self] in
            repeat {
                _ = await self?.respond(agentID, depth: 0)
            } while !Task.isCancelled && !(self?.steering[agentID]?.isEmpty ?? true)
            self?.finish(agentID)
        }
    }

    /// Editing never mutates the chat until the person confirms the replacement.
    public struct PromptEdit: Identifiable {
        public let id: UUID
        public let agentID: UUID
        fileprivate let tail: ArraySlice<ChatMessage>
        public var original: ChatMessage { tail[tail.startIndex] }
        public var laterCount: Int { tail.count - 1 }
    }

    public func prepareEdit(_ messageID: UUID, in agentID: UUID) -> PromptEdit? {
        guard !isStreaming(agentID), agent(agentID) != nil else { return nil }
        let history = messages(for: agentID)
        guard let index = Conversation.messageIndex(messageID, in: history),
              history[index].role == .user, history[index].author == nil, history[index].routineID == nil
        else { return nil }
        return PromptEdit(id: messageID, agentID: agentID, tail: history[index...])
    }

    /// Reject changes made while the editor was open, including a new reply or a posting card.
    public func resendEdit(_ edit: PromptEdit, text: String, retaining files: [Reference]) -> String? {
        guard let current = prepareEdit(edit.id, in: edit.agentID),
              current.tail.elementsEqual(edit.tail),
              !current.tail.contains(where: { publishingXDraftIDs.contains($0.id) }) else {
            return "Chat changed. Reopen this message."
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else {
            return "Add a message or file."
        }
        let originalFiles = edit.original.attachments ?? []
        guard files.allSatisfy({ originalFiles.contains($0) && fileURL(for: $0) != nil }) else {
            return "Remove missing files to resend."
        }
        let replyID = edit.original.replyTo?.messageID
        if let replyID, message(replyID, in: edit.agentID) == nil {
            return "Original reply unavailable."
        }
        state.updateConversation(for: edit.agentID) { conversation in
            conversation.messages.removeSubrange(current.tail.startIndex...)
        }
        send(text, to: edit.agentID, references: files, replyingTo: replyID)
        save()
        return nil
    }

    // MARK: Draft persistence & prompt history

    /// Returns any unsent composer draft for a teammate or room.
    public func draft(for id: UUID) -> String {
        drafts[id] ?? ""
    }

    /// Saves or clears a composer draft for a teammate or room without firing unnecessary updates.
    public func setDraft(_ text: String, for id: UUID) {
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasText {
            if drafts[id] != text { drafts[id] = text }
        } else if drafts[id] != nil {
            drafts.removeValue(forKey: id)
        }
    }

    /// Compact one-line preview of a saved draft for the sidebar row, or nil when empty.
    public func draftPreview(for id: UUID) -> String? {
        guard let raw = drafts[id] else {
            let chips = composerSelections[.chat(id)]?.chips ?? composerSelections[.room(id)]?.chips ?? []
            guard let first = chips.first else { return nil }
            return chips.count == 1 ? first.title : "\(first.title) +\(chips.count - 1)"
        }
        let compact = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return compact.isEmpty ? nil : compact
    }

    /// The person's previously sent prompts in a chat or room, newest first, deduplicating adjacent repeats.
    public func sentPromptHistory(in place: ComposerPlace, limit: Int = 50) -> [String] {
        let source: [ChatMessage] = switch place {
        case let .chat(id): messages(for: id)
        case let .room(id): room(id)?.messages ?? []
        }
        var results: [String] = []
        for message in source.reversed() where message.role == .user && message.author == nil {
            let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if results.last != trimmed { results.append(trimmed) }
            if results.count >= limit { break }
        }
        return results
    }

    // MARK: Global crew controls

    /// Total teammates currently streaming plus rooms currently busy.
    public var workingCount: Int {
        streamingAgentIDs.count + busyRoomIDs.count
    }

    /// Stops every streaming teammate and every busy room in one shot.
    public func stopAllWorking() {
        for agentID in Array(streamingAgentIDs) { stop(agentID) }
        for roomID in Array(busyRoomIDs) { stopRoom(roomID) }
    }

    /// How many routines are currently enabled across the crew.
    public var enabledRoutineCount: Int {
        rest.routines.filter(\.enabled).count
    }

    /// Whether a global pause currently holds routines that can be resumed together.
    public var hasGloballyPausedRoutines: Bool {
        !globallyPausedRoutineIDs.isEmpty
    }

    /// Pauses every currently enabled routine and remembers which ones were active so resuming
    /// restores only those.
    @discardableResult
    public func pauseAllRoutines() -> Int {
        var paused: Set<UUID> = []
        for index in state.routines.indices where state.routines[index].enabled {
            state.routines[index].enabled = false
            paused.insert(state.routines[index].id)
        }
        guard !paused.isEmpty else { return 0 }
        globallyPausedRoutineIDs.formUnion(paused)
        save()
        return paused.count
    }

    /// Re-enables routines previously paused via `pauseAllRoutines()`.
    @discardableResult
    public func resumePausedRoutines() -> Int {
        guard !globallyPausedRoutineIDs.isEmpty else { return 0 }
        var resumed = 0
        for index in state.routines.indices where globallyPausedRoutineIDs.contains(state.routines[index].id) {
            state.routines[index].enabled = true
            resumed += 1
        }
        globallyPausedRoutineIDs.removeAll()
        if resumed > 0 { save() }
        return resumed
    }

    // MARK: Pinning & forwarding messages

    /// Toggles the pin marker on any message in a teammate chat or room.
    public func togglePinMessage(_ messageID: UUID) {
        for index in stored.conversations.indices {
            if let mIndex = stored.conversations[index].messages.firstIndex(where: { $0.id == messageID }) {
                changeConversations { state in
                    let wasPinned = state.conversations[index].messages[mIndex].pinned == true
                    state.conversations[index].messages[mIndex].pinned = wasPinned ? nil : true
                }
                save()
                return
            }
        }
        for index in stored.rooms.indices {
            if let mIndex = stored.rooms[index].messages.firstIndex(where: { $0.id == messageID }) {
                changeRooms { rooms in
                    let wasPinned = rooms[index].messages[mIndex].pinned == true
                    rooms[index].messages[mIndex].pinned = wasPinned ? nil : true
                }
                save()
                return
            }
        }
    }

    /// Pinned messages in a teammate's chat, newest first.
    public func pinnedMessages(in agentID: UUID) -> [ChatMessage] {
        messages(for: agentID).filter(\.isPinned).reversed()
    }

    /// Pinned messages in a room, newest first.
    public func pinnedMessages(inRoom roomID: UUID) -> [ChatMessage] {
        (room(roomID)?.messages ?? []).filter(\.isPinned).reversed()
    }

    /// Formats a forwarded reply as an attributed quote ready to review and send in another chat.
    public static func formattedForwardQuote(_ content: String, from sourceName: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = trimmed
            .components(separatedBy: "\n")
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
        return "From \(sourceName):\n\(quoted)\n\n"
    }

    /// Opens another teammate's chat with a clean attributed quote of `message` pre-filled in its draft.
    public func forwardMessage(_ message: ChatMessage, from sourceName: String, toAgent targetID: UUID) {
        guard agent(targetID) != nil else { return }
        let block = Self.formattedForwardQuote(message.content, from: sourceName)
        let existing = draft(for: targetID)
        let combined = existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? block
            : existing + "\n\n" + block
        setDraft(combined, for: targetID)
        selectedAgentID = targetID
    }

    /// Opens a room with a clean attributed quote of `message` pre-filled in its draft.
    public func forwardMessage(_ message: ChatMessage, from sourceName: String, toRoom roomID: UUID) {
        guard room(roomID) != nil else { return }
        let block = Self.formattedForwardQuote(message.content, from: sourceName)
        let existing = draft(for: roomID)
        let combined = existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? block
            : existing + "\n\n" + block
        setDraft(combined, for: roomID)
        selectedRoomID = roomID
    }

    /// Matches `ActivityCard`'s primary button title so the menu bar, shortcuts, and chat card agree.
    private static func approvalLabel(for activity: Activity) -> String {
        if activity.kind == .handOver { return "I’m done" }
        if activity.remote != nil { return "Review" }
        if activity.kind == .cloudComputer {
            let subject = activity.subject.lowercased()
            if subject.hasPrefix("create") { return "Create" }
            if subject.hasPrefix("reserve") { return "Reserve" }
            if subject.hasPrefix("delete") { return "Delete" }
            if subject.hasPrefix("run") { return "Run" }
        }
        if activity.kind == .picture { return "Make" }
        return [.command, .operate, .fillLogin, .fillCard, .fillAddress].contains(activity.kind) ? "Run" : "Allow"
    }
}
