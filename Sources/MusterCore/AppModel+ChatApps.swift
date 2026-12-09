import Foundation

/// Telegram and Slack: pairing the person's own bot or app, and answering from it (ADR 0029, ADR
/// 0030).
extension AppModel {
    // MARK: Telegram

    public var telegram: TelegramLink? { rest.telegram }

    private var telegramAPI: TelegramAPI? {
        guard let token = cachedSecret(TelegramLink.tokenKey), !token.isEmpty else { return nil }
        return TelegramAPI(token: token, fetch: telegramFetch)
    }

    /// Checks the token with Telegram, keeps it in the Keychain and waits for the person to pair a chat.
    /// `listen` false leaves the polling to the caller (tests take it one round at a time).
    public func connectTelegram(token: String, agentID: UUID, listen: Bool = true) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TelegramAPI.looksLikeToken(token) else { throw TelegramError.badToken }
        let name = try await TelegramAPI(token: token, fetch: telegramFetch).me()
        telegramPoll?.cancel()
        telegramPoll = nil
        try rememberSecret(token, for: TelegramLink.tokenKey)
        state.telegram = TelegramLink(botName: name, agentID: agentID)
        telegramPairingCode = ChatAppPairing.code()
        save()
        if listen { startChatApps() }
    }

    public func setTelegramTeammate(_ agentID: UUID) {
        state.telegram?.agentID = agentID
        save()
    }

    public func disconnectTelegram() {
        telegramPoll?.cancel()
        telegramPoll = nil
        telegramPairingCode = nil
        try? rememberSecret(nil, for: TelegramLink.tokenKey)
        state.telegram = nil
        save()
    }

    /// Starts listening while Muster is open. Safe to call again.
    public func startChatApps() {
        startSlack()
        guard telegramPoll == nil, rest.telegram?.enabled == true, telegramAPI != nil else { return }
        if rest.telegram?.chatID == nil, telegramPairingCode == nil {
            telegramPairingCode = ChatAppPairing.code()
        }
        telegramPoll = keepListening { [weak self] in
            do { try await self?.pollTelegram() } catch TelegramError.badToken { throw ChatAppPairing.Gone() }
        }
    }

    /// One round: new messages, each answered in turn. Messages from any chat but the paired one
    /// are dropped unread; before pairing only the right code is listened to.
    public func pollTelegram(wait: Int = 25) async throws {
        guard let api = telegramAPI, rest.telegram != nil else { return }
        let updates = try await api.updates(after: telegramOffset, wait: wait)
        for update in updates {
            telegramOffset = max(telegramOffset, update.id + 1)
            guard let link = rest.telegram, update.isPrivate, let text = update.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            if link.chatID == nil {
                guard let code = telegramPairingCode, text == "/start \(code)" else { continue }
                state.telegram?.chatID = update.chatID
                telegramPairingCode = nil
                save()
                try await api.send(ChatAppPairing.paired(to: agent(link.agentID)), to: update.chatID)
                continue
            }
            guard update.chatID == link.chatID, !text.isEmpty, !text.hasPrefix("/") else { continue }
            let chatID = update.chatID
            let reply = await answerFromChat(text, agentID: link.agentID) { notice in try? await api.send(notice, to: chatID) }
            try await api.send(reply, to: chatID)
        }
    }

    /// Sends the text to the teammate and returns what it wrote back. Anything that needs the
    /// person is answered in Muster, never from the chat: the chat app only hears that it waits.
    private func answerFromChat(_ text: String, agentID: UUID, notify: (String) async -> Void) async -> String {
        guard let agent = agent(agentID) else { return "That teammate is no longer in Muster." }
        await waitForReply(agentID)
        let before = Set(messages(for: agentID).map(\.id))
        // A chat app only hears that something waits: its words never settle a card (approve a
        // PR, answer a choice). Those wait for the person in Muster.
        send(text, to: agentID, references: [], replyingTo: nil, spoken: false, settleCards: false)
        var told = false
        while isStreaming(agentID) {
            if Task.isCancelled { return "" }
            if isWaitingForApproval(agentID), !told {
                told = true
                await notify("\(agent.name) needs your OK in Muster before going on.")
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return "" }
        }
        let new = messages(for: agentID).filter { !before.contains($0.id) && $0.role == .assistant }
        if let error = new.last(where: \.isError) { return "\(agent.name) couldn't answer: \(error.content)" }
        let words = new.filter { $0.activity == nil && $0.handoff == nil && !$0.content.isEmpty }.map(\.content)
        let cards = new.contains {
            $0.draft != nil || $0.choice != nil || $0.table != nil || $0.chart != nil
                || $0.document != nil || $0.plan != nil
        }
        var reply = words.joined(separator: "\n\n")
        if cards { reply += (reply.isEmpty ? "" : "\n\n") + "There is more in Muster: open it to see the cards." }
        return reply.isEmpty ? "Done. The details are in Muster." : reply
    }

    /// Runs one round of a chat app's listening after another while Muster is open: a failure
    /// waits longer each time (2 s up to a minute), a refused token stops it for good.
    private func keepListening(_ round: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            var failures = 0
            while !Task.isCancelled, self != nil {
                do {
                    try await round()
                    failures = 0
                } catch is CancellationError {
                    return
                } catch is ChatAppPairing.Gone {
                    return
                } catch {
                    failures += 1
                    try? await self?.pause(.seconds(min(60, 2 << min(failures, 5))))
                }
            }
        }
    }

    // MARK: Slack

    public var slack: SlackLink? { rest.slack }

    private var slackAPI: SlackAPI? {
        guard let app = cachedSecret(SlackLink.appTokenKey), let bot = cachedSecret(SlackLink.botTokenKey),
              SlackAPI.looksRight(appToken: app, botToken: bot) else { return nil }
        return SlackAPI(appToken: app, botToken: bot, fetch: slackFetch)
    }

    /// Checks both tokens with Slack, keeps them in the Keychain and waits for the person to pair.
    public func connectSlack(appToken: String, botToken: String, agentID: UUID, listen: Bool = true) async throws {
        let app = appToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let bot = botToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SlackAPI.looksRight(appToken: app, botToken: bot) else {
            throw SlackError.failed("The app-level token starts with xapp-, the bot token with xoxb-.")
        }
        let api = SlackAPI(appToken: app, botToken: bot, fetch: slackFetch)
        let team = try await api.team()
        _ = try await api.socketURL()
        slackRun?.cancel()
        slackRun = nil
        slackWork?.cancel()
        slackWork = nil
        try rememberSecret(app, for: SlackLink.appTokenKey)
        try rememberSecret(bot, for: SlackLink.botTokenKey)
        state.slack = SlackLink(team: team, agentID: agentID)
        slackPairingCode = ChatAppPairing.code()
        save()
        if listen { startSlack() }
    }

    public func setSlackTeammate(_ agentID: UUID) {
        state.slack?.agentID = agentID
        save()
    }

    public func disconnectSlack() {
        slackRun?.cancel()
        slackRun = nil
        slackWork?.cancel()
        slackWork = nil
        slackPairingCode = nil
        try? rememberSecret(nil, for: SlackLink.appTokenKey)
        try? rememberSecret(nil, for: SlackLink.botTokenKey)
        state.slack = nil
        save()
    }

    private func startSlack() {
        guard slackRun == nil, rest.slack?.enabled == true, slackAPI != nil else { return }
        if rest.slack?.userID == nil, slackPairingCode == nil {
            slackPairingCode = ChatAppPairing.code()
        }
        slackRun = keepListening { [weak self] in
            do { try await self?.listenToSlack() } catch SlackError.badToken { throw ChatAppPairing.Gone() }
        }
    }

    /// One Socket Mode connection, until Slack closes it or asks for a new one. Every envelope is
    /// acknowledged at once, so Slack does not send it again while the teammate thinks.
    public func listenToSlack() async throws {
        guard let api = slackAPI else { return }
        let socket = makeSocket()
        try await socket.connect(to: api.socketURL())
        defer { socket.close() }
        while !Task.isCancelled {
            switch SlackAPI.envelope(try await socket.receive()) {
            case .ignore: continue
            case .reconnect: return
            case let .other(id):
                try await socket.send(SlackAPI.acknowledgement(id))
            case let .direct(id, user, channel, text):
                try await socket.send(SlackAPI.acknowledgement(id))
                let previous = slackWork
                slackWork = Task { [weak self] in
                    await previous?.value
                    guard !Task.isCancelled, let self else { return }
                    do {
                        try await self.handleSlack(text.trimmingCharacters(in: .whitespacesAndNewlines), from: user, in: channel, api: api)
                    } catch let SlackError.badToken(which) {
                        self.diagnostics.record(.chatApp, "Slack rejected \(which).", at: self.clock())
                        self.slackRun?.cancel()
                        self.slackRun = nil
                    } catch is CancellationError {
                        return
                    } catch {
                        self.diagnostics.record(.chatApp, "Slack: \(error.localizedDescription)", at: self.clock())
                    }
                }
            }
        }
    }

    /// Resolves when every Slack message received so far has been answered.
    public func waitForSlack() async {
        await slackWork?.value
    }

    private func handleSlack(_ text: String, from user: String, in channel: String, api: SlackAPI) async throws {
        guard let link = rest.slack else { return }
        if link.userID == nil {
            guard let code = slackPairingCode, text == "pair \(code)" else { return }
            state.slack?.userID = user
            slackPairingCode = nil
            save()
            try await api.post(ChatAppPairing.paired(to: agent(link.agentID)), to: channel)
            return
        }
        guard user == link.userID, !text.isEmpty else { return }
        let reply = await answerFromChat(text, agentID: link.agentID) { notice in try? await api.post(notice, to: channel) }
        try await api.post(reply, to: channel)
    }
}
