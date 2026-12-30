import Foundation

/// Drafts: emails and messages a teammate writes for the person to send (ADR 0012).
extension AppModel {
    // MARK: Drafts

    func useDraft(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable {
            let to: [String]?
            let cc: [String]?
            let subject: String?
            let body: String?
            let channel: String?
            let reply_to_url: String?
            let source_excerpt: String?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)),
              let body = arguments.body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return "A draft needs a body." }
        var draft = Draft(
            kind: call.name == "draft_email" ? .email : .message,
            to: arguments.to ?? [], cc: arguments.cc ?? [],
            subject: arguments.subject ?? "", body: body, channel: arguments.channel
        )
        var photoURL: String?
        if let source = arguments.reply_to_url {
            guard draft.kind == .message, let post = Draft.XPost(url: source, excerpt: arguments.source_excerpt) else {
                return "Error: use the original HTTPS post URL, including its author and status ID."
            }
            draft.channel = "X"
            // Only a matching API read can supply identity, verification and the original text.
            if let original = xSources[agent.id]?.last(where: {
                $0.id == post.id && $0.authorHandle.caseInsensitiveCompare(post.handle) == .orderedSame
            }) {
                draft.replyToPost = Draft.XPost(url: source, excerpt: original.text)
                draft.replyToPost?.displayName = original.authorName
                draft.replyToPost?.verified = original.authorVerified
                if let stamp = original.createdAt {
                    draft.replyToPost?.postedAt = try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: stamp.contains(".")))
                }
                photoURL = original.authorPhotoURL
            } else {
                draft.replyToPost = post
            }
        }
        let card = ChatMessage(role: .assistant, content: "", draft: draft)
        append(card, to: agent.id)
        if let photoURL {
            let generation = xVerificationGeneration
            Task { [weak self, xFetch] in
                guard let self, self.xVerificationGeneration == generation,
                      let photo = await XAPI.profilePhoto(photoURL, fetch: xFetch),
                      self.xVerificationGeneration == generation else { return }
                self.updateMessage(card.id, in: agent.id) { $0.draft?.replyToPost?.photo = photo }
                self.save()
            }
        }
        // Work taken on from a room: the draft shows there too, where the person is looking.
        if let roomID = workingFor[agent.id], room(roomID) != nil {
            // Words too: the others read the room as text, and an empty line is swept away.
            let what = draft.kind == .email
                ? "Drafted an email\(draft.to.isEmpty ? "" : " to \(draft.to.joined(separator: ", "))")\(draft.subject.isEmpty ? "" : ": \(draft.subject)")"
                : "Drafted a message\(draft.channel.map { " for \($0)" } ?? "")"
            var line = ChatMessage(role: .assistant, content: what, createdAt: clock(), author: agent.id)
            line.shows = card.id
            updateRoom(roomID) { $0.messages.append(line) }
        }
        return "\(userName) now sees the draft as a card and will edit, send or discard it. It has not been sent."
    }

    func askChoices(_ call: ToolCall, as agent: Agent) -> String {
        struct MediaArg: Decodable {
            let path: String
            let caption: String?

            init(from decoder: Decoder) throws {
                if let single = try? decoder.singleValueContainer(), let bare = try? single.decode(String.self) {
                    path = bare
                    caption = nil
                } else {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    path = try container.decode(String.self, forKey: .path)
                    caption = try container.decodeIfPresent(String.self, forKey: .caption)
                }
            }
            private enum CodingKeys: String, CodingKey { case path, caption }
        }
        struct Arguments: Decodable {
            let id: String?
            let question: String
            let summary: String?
            let options: [String]
            let multiple: Bool?
            let other: Bool?
            let images: [MediaArg]?
            let option_images: [MediaArg?]?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "ask_choices needs a question and options."
        }
        let question = arguments.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = arguments.options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !question.isEmpty, (2...8).contains(options.count) else { return "Offer between 2 and 8 options." }

        let cleanID = arguments.id?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (cleanID?.isEmpty == false) ? cleanID : nil
        let cleanSummary = arguments.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = (cleanSummary?.isEmpty == false) ? cleanSummary : nil

        // Pictures are resolved once, here, and only inside the teammate's folder: the card shows
        // what the teammate can already read, never any other file on the Mac.
        let root = agent.projectURL ?? workspace(for: agent.id).root
        func preview(_ item: MediaArg?) -> MediaPreview? {
            guard let item else { return nil }
            return MediaPreview.resolved(path: item.path, caption: item.caption, in: root)
        }
        func named(_ item: MediaArg?) -> Bool {
            item.map { !$0.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        }
        let images: [MediaPreview]? = arguments.images.flatMap { list in
            let parsed = list.prefix(6).compactMap { preview($0) }
            return parsed.isEmpty ? nil : parsed
        }
        let optionImages: [MediaPreview?]? = arguments.option_images.flatMap { list in
            let mapped = list.prefix(options.count).map { preview($0) }
            return mapped.contains(where: { $0 != nil }) ? mapped : nil
        }

        // If the teammate re-asks the same decision id or question, fold the earlier open card.
        supersedeOpenChoices(matchingID: id, question: question, in: agent.id)

        append(ChatMessage(role: .assistant, content: "", choice: Choice(
            id: id,
            question: question,
            summary: summary,
            options: options,
            multiple: arguments.multiple ?? false,
            allowOther: arguments.other ?? false,
            images: images,
            optionImages: optionImages
        )), to: agent.id)
        let asked = (arguments.images ?? []).prefix(6).filter(named).count
            + (arguments.option_images ?? []).prefix(options.count).filter(named).count
        let shown = (images?.count ?? 0) + (optionImages ?? []).compactMap { $0 }.count
        let skippedPictures = asked - shown
        let skippedNote = skippedPictures > 0
            ? " \(skippedPictures) picture(s) were left out: only image files inside your folder can be shown."
            : ""
        return "\(userName) sees the options as a card.\(skippedNote) Say one short line if useful, then stop and wait: their pick arrives as their next message."
    }

    /// Marks earlier unsettled choices with the same id or question as superseded.
    func supersedeOpenChoices(matchingID id: String?, question: String, in agentID: UUID) {
        let normalizedQuestion = question.lowercased()
        let normalizedID = id?.lowercased()
        var changed = false
        changeConversations { state in
            state.updateConversation(for: agentID) { conversation in
                for index in conversation.messages.indices {
                    guard var choice = conversation.messages[index].choice, !choice.isSettled else { continue }
                    let sameID = normalizedID != nil && choice.id?.lowercased() == normalizedID
                    let sameQuestion = choice.question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedQuestion
                    if sameID || sameQuestion {
                        choice.status = .superseded
                        conversation.messages[index].choice = choice
                        changed = true
                    }
                }
            }
        }
        if changed { save() }
    }

    /// The person answers a choice card by picking option(s). A card answers once.
    public func answerChoice(_ messageID: UUID, of agentID: UUID, picks: [Int]) {
        guard let choice = message(messageID, in: agentID)?.choice, !choice.isSettled, !picks.isEmpty else { return }
        let picks = choice.multiple ? Array(Set(picks)).sorted() : [picks[0]]
        updateMessage(messageID, in: agentID) {
            $0.choice?.picked = picks
            $0.choice?.status = .answered
        }
        send(choice.answer(for: picks), to: agentID, references: [], replyingTo: nil, spoken: false, settleCards: false)
    }

    /// The person answers a choice card with free text via "Other…".
    public func answerChoiceCustom(_ messageID: UUID, of agentID: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let choice = message(messageID, in: agentID)?.choice, !choice.isSettled else { return }
        updateMessage(messageID, in: agentID) {
            $0.choice?.customAnswer = trimmed
            $0.choice?.status = .answered
        }
        let reply = choice.id.map { "\($0): \(trimmed)" } ?? trimmed
        send(reply, to: agentID, references: [], replyingTo: nil, spoken: false, settleCards: false)
    }

    /// Quietly dismisses an open choice card without sending a message to the teammate.
    public func dismissChoice(_ messageID: UUID, of agentID: UUID) {
        guard let choice = message(messageID, in: agentID)?.choice, !choice.isSettled else { return }
        updateMessage(messageID, in: agentID) {
            $0.choice?.status = .closed
        }
        save()
    }

    /// Settles open Choice cards in the trailing turn when the person replies directly in the composer.
    /// A single open choice settles automatically; with multiple open choices, only those named by id,
    /// option label, or question lead words settle so sibling decisions stay open.
    func settleOpenChoicesForTypedReply(_ text: String, in agentID: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let messages = conversations.conversation(for: agentID).messages
        let lastPerson = messages.lastIndex { $0.role == .user && $0.author == nil && $0.routineID == nil }
        let start = lastPerson.map { $0 + 1 } ?? 0
        guard start < messages.count else { return }

        let openIndices = (start..<messages.count).filter { idx in
            if let choice = messages[idx].choice, !choice.isSettled { return true }
            return false
        }
        guard !openIndices.isEmpty else { return }

        let lower = trimmed.lowercased()
        let clip = trimmed.count > 100 ? String(trimmed.prefix(100)) + "…" : trimmed

        let targets: [Int]
        if openIndices.count == 1 {
            targets = openIndices
        } else {
            targets = openIndices.filter { idx in
                guard let choice = messages[idx].choice else { return false }
                if let id = choice.id?.lowercased(), !id.isEmpty, lower.contains(id) { return true }
                if choice.options.contains(where: { !$0.isEmpty && lower == $0.lowercased() }) { return true }
                let words: [Substring] = choice.question.lowercased()
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                let lead = words.prefix(3).filter { $0.count >= 3 }
                if lead.count >= 2 && lead.allSatisfy({ lower.contains($0) }) { return true }
                return false
            }
        }
        guard !targets.isEmpty else { return }
        changeConversations { state in
            state.updateConversation(for: agentID) { conversation in
                for idx in targets {
                    guard var choice = conversation.messages[idx].choice, !choice.isSettled else { continue }
                    if let matched = choice.options.firstIndex(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                        choice.picked = [matched]
                    } else {
                        choice.customAnswer = clip
                    }
                    choice.status = .answered
                    conversation.messages[idx].choice = choice
                }
            }
        }
    }

    static let choiceTool = ToolSpec(
        name: "ask_choices",
        description: "Ask the person a question with 2 to 8 short options to pick from, when that is faster for them than typing. Optionally include local workspace image paths as visual previews and allow a free-text Other option. Then wait for their pick.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "id": .object(["type": .string("string"), "description": .string("Optional short id so re-asking the same question replaces the earlier card.")]),
                "question": .object(["type": .string("string")]),
                "summary": .object(["type": .string("string"), "description": .string("Optional one-sentence context under the question.")]),
                "options": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "multiple": .object(["type": .string("boolean"), "description": .string("True when several may be picked.")]),
                "other": .object(["type": .string("boolean"), "description": .string("True to offer a free-text Other… option.")]),
                "images": .object([
                    "type": .string("array"),
                    "description": .string("Optional up to 6 local workspace image previews ({path, caption})."),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "path": .object(["type": .string("string")]),
                            "caption": .object(["type": .string("string")]),
                        ]),
                        "required": .array([.string("path")]),
                    ]),
                ]),
                "option_images": .object([
                    "type": .string("array"),
                    "description": .string("Optional picture per option, in the same order as options ({path, caption}); an empty path leaves that option without one."),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "path": .object(["type": .string("string")]),
                            "caption": .object(["type": .string("string")]),
                        ]),
                        "required": .array([.string("path")]),
                    ]),
                ]),
            ]),
            "required": .array([.string("question"), .string("options")]),
        ])
    )

    /// The person edits a draft card, or opens, copies or discards it.
    public func updateDraft(_ messageID: UUID, of agentID: UUID, _ change: (inout Draft) -> Void) {
        updateMessage(messageID, in: agentID) { message in
            guard var draft = message.draft,
                  !publishingXDraftIDs.contains(messageID),
                  !draft.isXDraft || (draft.status != .sent && draft.publishedURL == nil) else { return }
            change(&draft)
            message.draft = draft
        }
        save()
    }
}
