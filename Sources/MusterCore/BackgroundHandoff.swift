import Foundation

/// A handoff whose teammate keeps working after the asker has moved on (ADR 0065). The card in the
/// asker's chat is the handoff; its reply fields fill in when the teammate answers.
@MainActor
struct BackgroundHandoff {
    let cardID: UUID
    let askerID: UUID
    let targetID: UUID
    let task: Task<Void, Never>
}

extension AppModel {
    /// How many background handoffs one team can have in flight at once.
    static let maxBackgroundHandoffs = 4
    /// How many a teammate can start for one request. Each answer wakes its asker, which could start
    /// another: without this, one message could keep two teammates going for ever.
    static let maxBackgroundHandoffsPerRequest = 8

    /// What a teammate is working on: the last message that is not a teammate's. A new message
    /// from the person, or a routine's run, starts the count again.
    private func backgroundRequest(of agentID: UUID) -> UUID? {
        messages(for: agentID).last { $0.role == .user && $0.author == nil }?.id
    }

    static let stopHandoffTool = ToolSpec(
        name: "stop_handoff",
        description: """
        Stop a background handoff you started: cancel the teammate's work and leave its card saying \
        it was stopped. Pass the id the background ask_teammate call returned.
        """,
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "handoffId": .object([
                    "type": .string("string"),
                    "description": .string("The handoff id from ask_teammate with background: true."),
                ]),
            ]),
            "required": .array([.string("handoffId")]),
        ])
    )

    /// `ask_teammate` with `background: true`: the card and the teammate's message exist at once,
    /// this returns a receipt, and the answer comes back later as a message in the asker's chat.
    @discardableResult
    func startBackgroundHandoff(asker: Agent, target: Agent, message: String, depth: Int) -> String {
        guard depth == 0 else {
            return "Error: background handoffs are only available in your direct chat, not inside a handoff."
        }
        guard backgroundHandoffs.count < Self.maxBackgroundHandoffs else {
            return "Error: \(Self.maxBackgroundHandoffs) background handoffs are already running. Wait for one, or stop one with stop_handoff."
        }
        let request = backgroundRequest(of: asker.id)
        let started = backgroundStarts[asker.id].flatMap { $0.request == request ? $0.count : nil } ?? 0
        guard started < Self.maxBackgroundHandoffsPerRequest else {
            return """
            Error: you have already started \(started) background handoffs for this request. Work with \
            the answers you have, and tell \(userName) where things stand and what is left.
            """
        }
        backgroundStarts[asker.id] = (request, started + 1)
        let card = ChatMessage(
            role: .assistant, content: "",
            handoff: Handoff(teammateID: target.id, request: message)
        )
        append(card, to: asker.id)
        appendHandoffRequest(card, from: asker.id, to: target.id, context: outcomeRequest)
        streamingAgentIDs.insert(target.id)
        if let timeline = currentTimeline[asker.id] { currentTimeline[target.id] = (timeline.id, depth + 1) }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let answer = await self.respond(target.id, depth: depth + 1)
            await self.finishBackgroundHandoff(
                cardID: card.id, askerID: asker.id, targetID: target.id, answer: answer
            )
        }
        backgroundHandoffs[card.id] = BackgroundHandoff(
            cardID: card.id, askerID: asker.id, targetID: target.id, task: task
        )
        save()
        return """
        Started a background handoff to \(target.name); handoff id \(card.id.uuidString). Your own \
        answer goes on now. Their answer will arrive in this chat as a message and fill the card; \
        do not say it is done before that. Stop it with stop_handoff and the id if needed.
        """
    }

    /// The teammate finished (or was cancelled). Fill its card, pass the person's hold if it has
    /// one, and put the result in the asker's chat so the asker can continue.
    func finishBackgroundHandoff(cardID: UUID, askerID: UUID, targetID: UUID, answer: String) async {
        let target = agent(targetID)
        // The target's answer is complete: forget its per-answer context and temporary grants, as
        // the synchronous handoff path does.
        currentTimeline[targetID] = nil
        endDesktopSession(for: targetID, clearMode: true, dismissOverlay: true)
        streamingAgentIDs.remove(targetID)
        state.updateConversation(for: targetID) { conversation in
            conversation.messages.removeAll { $0.role == .assistant && $0.isBlank }
        }
        defer {
            backgroundHandoffs.removeValue(forKey: cardID)
            save()
        }
        answerWhatWaited(for: targetID)
        guard let target, self.agent(askerID) != nil else { return }
        if Task.isCancelled {
            updateMessage(cardID, in: askerID) {
                $0.handoff?.failed = true
                $0.handoff?.reply = "Stopped by you."
            }
            return
        }

        let failed = answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let holds = target.holdsWork && !failed
        var (reply, outcome) = HandoffOutcome.split(answer)
        if answer.hasSuffix(Self.stepLimitNote(target.name)) {
            (reply, outcome) = (answer, HandoffOutcome(.unfinished, detail: "ran out of steps"))
        }
        updateMessage(cardID, in: askerID) {
            $0.handoff?.reply = failed ? nil : reply
            $0.handoff?.failed = failed
            $0.handoff?.outcome = failed ? nil : outcome
            if holds { $0.handoff?.hold = .waiting }
        }
        save()

        var delivered = handoffResult(reply, outcome: outcome, from: target)
        if holds {
            // The teammate holds its work for the person (ADR 0028). Same card and yes/no as a
            // synchronous handoff; only after a pass does the asker hear the answer.
            let passed = await requestApproval(for: cardID, agentID: askerID)
            updateMessage(cardID, in: askerID) { $0.handoff?.hold = passed ? .passed : .kept }
            save()
            // Stopping either teammate also answers the card no; that is not a reason to wake the asker.
            guard !Task.isCancelled, self.agent(askerID) != nil else { return }
            if !passed {
                delivered = "\(userName) kept \(target.name)'s answer back. Do not use it or ask again; tell them where things stand and stop."
            }
        }
        if failed {
            delivered = "\(target.name) could not answer the background handoff (their model failed or returned nothing)."
        }
        let result = ChatMessage(
            role: .user,
            content: "Background handoff result from \(target.name):\n\(delivered)",
            author: targetID
        )
        state.updateConversation(for: askerID) { $0.messages.append(result) }
        if isStreaming(askerID) {
            // Same road as a message typed while the asker is answering: it joins the next step.
            steering[askerID, default: []].append(result)
        } else {
            startAnswerIfIdle(for: askerID)
        }
    }

    /// A teammate whose handoff just ended: what the person typed to it meanwhile, or a card they
    /// answered after a restart, still gets its own answer.
    func answerWhatWaited(for agentID: UUID) {
        if !(steering[agentID]?.isEmpty ?? true), runs[agentID] == nil {
            streamingAgentIDs.insert(agentID)
            runs[agentID] = Task { [weak self] in
                repeat {
                    _ = await self?.respond(agentID, depth: 0)
                } while !Task.isCancelled && !(self?.steering[agentID]?.isEmpty ?? true)
                self?.finish(agentID)
            }
        }
        continueAfterRestart(agentID)
    }

    func useStopHandoff(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable { let handoffId: String? }
        guard let raw = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.handoffId?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
        else { return "Error: stop_handoff takes the handoffId that ask_teammate returned." }
        let wanted = raw.lowercased()
        let mine = backgroundHandoffs.filter { $0.value.askerID == agent.id }
        let matches = mine.filter { $0.key.uuidString.lowercased().hasPrefix(wanted) }
        guard matches.count == 1, let match = matches.first else {
            let ids = mine.keys.map(\.uuidString).sorted()
            return "No single running background handoff has id \(raw)." + (ids.isEmpty ? " None are running." : " Running: \(ids.joined(separator: ", ")).")
        }
        match.value.task.cancel()
        return "Stopped background handoff \(match.key.uuidString) to \(self.agent(match.value.targetID)?.name ?? "the teammate")."
    }
}
