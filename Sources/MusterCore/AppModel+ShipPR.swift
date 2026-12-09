import Foundation

/// Pull-request ship approval cards: ask to merge, settle via buttons or typed messages,
/// and sync live merged/closed status from GitHub when viewing a chat.
extension AppModel {
    static let shipPRTool = ToolSpec(
        name: "request_ship_pr",
        description: "Ask the person to approve shipping/merging a GitHub pull request with a compact card. Once they approve, check that the head commit matches before merging. Merged PRs update to Shipped automatically.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "repo": .object(["type": .string("string"), "description": .string("Repository as owner/name (optional when inferred from project origin or pr URL).")]),
                "pr": .object(["type": .string("string"), "description": .string("Pull request number, #123, owner/name#123, or GitHub PR URL.")]),
                "number": .object(["type": .string("integer"), "description": .string("Pull request number.")]),
                "title": .object(["type": .string("string"), "description": .string("Pull request title.")]),
                "summary": .object(["type": .string("string"), "description": .string("One sentence describing what shipping it does.")]),
                "sha": .object(["type": .string("string"), "description": .string("Head commit SHA (7 to 40 hex chars) being approved.")]),
            ]),
        ])
    )

    func useShipPR(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable {
            let repo: String?
            let pr: String?
            let number: Int?
            let title: String?
            let summary: String?
            let sha: String?
        }
        guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "request_ship_pr needs a pull request reference (repo + number, or a GitHub PR URL)."
        }

        let defaultRepo: (owner: String, repo: String)? = await {
            if let explicit = args.repo?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                let parts = explicit.split(separator: "/")
                if parts.count == 2 { return (String(parts[0]), String(parts[1])) }
                if let parsed = GitHubPR.parseGitHubRemote(explicit) { return parsed }
            }
            if let projectURL = agent.projectURL {
                return await GitHubPR.remoteRepository(in: projectURL)
            }
            return nil
        }()

        let resolved: GitHubPR.Reference? = {
            if let prText = args.pr, let ref = GitHubPR.parse(prText, defaultRepo: defaultRepo) {
                return ref
            }
            if let number = args.number, number > 0, let defaultRepo {
                return GitHubPR.Reference(owner: defaultRepo.owner, repo: defaultRepo.repo, number: number)
            }
            return nil
        }()

        guard let ref = resolved else {
            return "Could not identify the pull request. Pass `repo` as `owner/name` and `number`, or a full GitHub PR URL."
        }

        let repoSlug = "\(ref.owner)/\(ref.repo)"
        let cleanSHA = ShipPR.cleanSHA(args.sha)

        // Supersede any earlier pending ShipPR card for the same repo#number.
        supersedeOpenShipPR(repo: repoSlug, number: ref.number, newSHA: cleanSHA, in: agent.id)

        let card = ShipPR(
            repo: repoSlug,
            number: ref.number,
            title: args.title,
            summary: args.summary,
            sha: cleanSHA
        )
        append(ChatMessage(role: .assistant, content: "", shipPR: card), to: agent.id)
        return "\(userName) now sees the Ship PR card for \(card.slug). Wait for their Approve or Deny before merging."
    }

    func supersedeOpenShipPR(repo: String, number: Int, newSHA: String?, in agentID: UUID) {
        var changed = false
        changeConversations { state in
            state.updateConversation(for: agentID) { conversation in
                for index in conversation.messages.indices {
                    guard var existing = conversation.messages[index].shipPR,
                          existing.isWaiting,
                          existing.repo.caseInsensitiveCompare(repo) == .orderedSame,
                          existing.number == number
                    else { continue }
                    existing.status = .superseded
                    if let newSHA, existing.sha != newSHA {
                        existing.note = "New head \(String(newSHA.prefix(7))) below"
                    }
                    conversation.messages[index].shipPR = existing
                    changed = true
                }
            }
        }
        if changed { save() }
    }

    /// Approves or denies a Ship PR card and sends the explicit decision message to the teammate.
    public func resolveShipPR(_ messageID: UUID, of agentID: UUID, approve: Bool) {
        guard let ship = message(messageID, in: agentID)?.shipPR, ship.isWaiting else { return }
        updateMessage(messageID, in: agentID) {
            $0.shipPR?.status = approve ? .approved : .denied
        }
        let reply = approve ? "ship it on \(ship.slug)" : "no on \(ship.slug)"
        send(reply, to: agentID, references: [], replyingTo: nil, spoken: false, settleCards: false)
    }

    /// Quietly dismisses a pending Ship PR card without sending a message to the teammate.
    public func dismissShipPR(_ messageID: UUID, of agentID: UUID) {
        guard let ship = message(messageID, in: agentID)?.shipPR, ship.isWaiting else { return }
        updateMessage(messageID, in: agentID) {
            $0.shipPR?.status = .closed
        }
        save()
    }

    /// Force-checks GitHub status for one Ship PR card right now, bypassing the 2-minute throttle.
    public func refreshShipPR(_ messageID: UUID, in agentID: UUID) async {
        guard let ship = message(messageID, in: agentID)?.shipPR, !ship.isTerminal, let ref = ship.reference else { return }
        guard let liveState = try? await fetchGitHubPRStatus(ref) else { return }
        let checkedAt = clock()
        updateMessage(messageID, in: agentID) { message in
            guard var current = message.shipPR, !current.isTerminal else { return }
            current.lastCheckedAt = checkedAt
            switch liveState {
            case .merged:
                current.status = .shipped
            case .closed:
                if current.status == .pending || current.status == .approved {
                    current.status = .closed
                }
            case .open:
                break
            }
            message.shipPR = current
        }
        save()
    }

    /// Settles pending ShipPR cards when the person types a natural-language approval, denial, or feedback.
    func settleOpenShipPRsForTypedReply(_ text: String, in agentID: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let messages = conversations.conversation(for: agentID).messages
        let pendingIndices = messages.indices.filter { messages[$0].shipPR?.isWaiting == true }
        guard !pendingIndices.isEmpty else { return }

        let clip = trimmed.count > 100 ? String(trimmed.prefix(100)) + "…" : trimmed
        // A reply without a PR number reaches only the cards "Waiting for you" shows.
        let windowStart = max(0, messages.count - ShipPR.typedApprovalWindow)
        let reachable = pendingIndices.filter { $0 >= windowStart }

        // 1. Batch approval: the whole reply is "ship all", "approve them all"…
        if ShipPR.isBatchApproval(trimmed) {
            changeConversations { state in
                state.updateConversation(for: agentID) { conversation in
                    for idx in reachable {
                        conversation.messages[idx].shipPR?.status = .approved
                    }
                }
            }
            return
        }

        // 2. Explicit PR number mentions ("ship #244", "no on owner/repo#244", or feedback naming
        // #244). Anything that says no or not yet anywhere never approves: it denies when it
        // refuses outright and otherwise asks for changes with the person's words.
        let mentionedNumbers = ShipPR.mentionedPRNumbers(in: trimmed)
        if !mentionedNumbers.isEmpty {
            let isDenial = ShipPR.isExplicitDenial(trimmed)
            let isApproval = !isDenial && ShipPR.isNamedApproval(trimmed)
            var matchedAny = false
            changeConversations { state in
                state.updateConversation(for: agentID) { conversation in
                    for idx in pendingIndices {
                        guard var ship = conversation.messages[idx].shipPR, mentionedNumbers.contains(ship.number) else { continue }
                        if isDenial {
                            ship.status = .denied
                        } else if isApproval {
                            ship.status = .approved
                        } else {
                            ship.status = .changesRequested
                            ship.note = clip
                        }
                        conversation.messages[idx].shipPR = ship
                        matchedAny = true
                    }
                }
            }
            if matchedAny { return }
        }

        // 3. Bare approval ("ship it", "lgtm", "approve") when exactly one pending Ship PR is in reach.
        if reachable.count == 1, ShipPR.isBareApproval(trimmed) {
            let idx = reachable[0]
            changeConversations { state in
                state.updateConversation(for: agentID) { conversation in
                    conversation.messages[idx].shipPR?.status = .approved
                }
            }
            return
        }

        // 4. First typed feedback sharing >= 2 topic words strictly more than any other trailing Ship PR.
        let lastPerson = messages.lastIndex { $0.role == .user && $0.author == nil && $0.routineID == nil }
        let trailingStart = lastPerson.map { $0 + 1 } ?? 0
        let trailingPending = pendingIndices.filter { $0 >= trailingStart }
        let replyWords = ShipPR.topicWords(in: trimmed)
        guard replyWords.count >= 2, !trailingPending.isEmpty else { return }
        var bestIndex: Int?
        var bestScore = 0
        var tied = false
        for idx in trailingPending {
            guard let ship = messages[idx].shipPR else { continue }
            let cardWords = ShipPR.topicWords(in: "\(ship.title) \(ship.summary ?? "")")
            let overlap = replyWords.intersection(cardWords).count
            if overlap > bestScore {
                bestScore = overlap
                bestIndex = idx
                tied = false
            } else if overlap == bestScore && overlap > 0 {
                tied = true
            }
        }
        if bestScore >= 2, !tied, let idx = bestIndex {
            changeConversations { state in
                state.updateConversation(for: agentID) { conversation in
                    conversation.messages[idx].shipPR?.status = .changesRequested
                    conversation.messages[idx].shipPR?.note = clip
                }
            }
        }
    }

    /// Refreshes live GitHub status for up to 8 non-terminal Ship PR cards in `agentID`'s chat,
    /// throttled to at most once every 2 minutes per card. Merged PRs automatically fold to Shipped.
    public func refreshShipPRStatuses(in agentID: UUID) async {
        let now = clock()
        let messages = conversations.conversation(for: agentID).messages
        let candidates: [(messageID: UUID, ref: GitHubPR.Reference)] = messages.reversed().compactMap { message in
            guard let ship = message.shipPR, !ship.isTerminal, let ref = ship.reference else { return nil }
            if let last = ship.lastCheckedAt, now.timeIntervalSince(last) < 120 { return nil }
            return (message.id, ref)
        }
        let batch = Array(candidates.prefix(8))
        guard !batch.isEmpty else { return }

        let fetcher = fetchGitHubPRStatus
        var updates: [(UUID, GitHubPR.LiveState)] = []
        for item in batch {
            if let state = try? await fetcher(item.ref) {
                updates.append((item.messageID, state))
            }
        }
        guard !updates.isEmpty else { return }
        let checkedAt = clock()
        var changed = false
        for (messageID, liveState) in updates {
            updateMessage(messageID, in: agentID) { message in
                guard var ship = message.shipPR, !ship.isTerminal else { return }
                ship.lastCheckedAt = checkedAt
                switch liveState {
                case .merged:
                    ship.status = .shipped
                case .closed:
                    if ship.status == .pending || ship.status == .approved {
                        ship.status = .closed
                    }
                case .open:
                    break
                }
                message.shipPR = ship
                changed = true
            }
        }
        if changed { save() }
    }
}
