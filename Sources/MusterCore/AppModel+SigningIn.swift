import Foundation

/// Brains and sign-in: model lists, provider clients, Sign in with ChatGPT and OAuth for connectors
/// (ADR 0013, ADR 0020).
extension AppModel {
    // MARK: Signing in


    /// Fetches and caches live models from any configured provider (ChatGPT plan, Anthropic, OpenAI,
    /// xAI, Gemini, DeepSeek, OpenRouter, Mistral, Groq, Kimi, Ollama, Codex, OpenCode, Claude Code).
    /// Passing `refresh: true` forces a fresh query; otherwise a non-empty list stays cached for 5 min.
    public func loadModels(for providerID: UUID, refresh: Bool = false) async {
        guard let config = provider(providerID) else { return }
        if providerID == ChatGPTPlan.providerID, !isChatGPTSignedIn { return }
        let cached = offeredModels[providerID] ?? []
        let recent = offeredModelsFetchedAt[providerID].map { clock().timeIntervalSince($0) < 300 } ?? false
        guard cached.isEmpty || refresh || !recent else { return }
        if config.requiresKey || providerID == ChatGPTPlan.providerID {
            await waitForKeys()
            if config.requiresKey, apiKey(for: providerID).isEmpty { return }
        }
        if providerID == ChatGPTPlan.providerID {
            let planClient = ChatGPTPlanProvider { [weak self] in
                guard let self else { throw ChatGPTPlanError.notSignedIn }
                return try await self.chatGPTAccessToken()
            }
            let listed = (try? await planClient.listedModels()) ?? []
            let names = listed.map(\.id)
            if !names.isEmpty {
                offeredModels[providerID] = names
                offeredModelsFetchedAt[providerID] = clock()
                if state.chatGPT?.availableModels != listed {
                    state.chatGPT?.availableModels = listed
                    if let first = listed.first?.id, state.chatGPT?.model == nil {
                        state.chatGPT?.model = first
                    }
                    save()
                }
            } else if offeredModels[providerID] == nil {
                // Keep any persisted catalog from sign-in rather than wiping it on a transient error.
                offeredModels[providerID] = rest.chatGPT?.availableModels?.map(\.id) ?? []
                offeredModelsFetchedAt[providerID] = nil
            }
            return
        }
        let offered = (try? await client(for: config).models()) ?? []
        var names = offered
            .map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
            .filter(ProviderModels.isChatModel)
        if providerID == LocalBrain.openCode.providerID {
            names.removeAll { retiredOpenCodeFreeModels.contains($0) }
        }
        if !names.isEmpty {
            offeredModels[providerID] = names
            offeredModelsFetchedAt[providerID] = clock()
        } else if offeredModels[providerID] == nil {
            offeredModels[providerID] = []
            offeredModelsFetchedAt[providerID] = nil
        }
    }

    /// Remembers a free replacement OpenCode itself recommended, so the next answer does not
    /// first retry the deprecated model. Teammates in auto-free mode inherit the working choice.
    func repairOpenCodeFreeModel(_ expired: String) {
        retireOpenCodeFreeModel(expired)
        let providerID = LocalBrain.openCode.providerID
        if let config = provider(providerID), config.defaultModel == expired {
            var changed = config
            changed.defaultModel = LocalBrain.openCodeAutoFreeModel
            updateProvider(changed)
        }
        for teammate in rest.agents where teammate.providerID == providerID
            && teammate.model == expired {
            var changed = teammate
            changed.model = LocalBrain.openCodeAutoFreeModel
            updateAgent(changed)
        }
    }

    func retireOpenCodeFreeModel(_ model: String) {
        guard retiredOpenCodeFreeModels.insert(model).inserted else { return }
        UserDefaults.standard.set(retiredOpenCodeFreeModels.sorted(), forKey: "retiredOpenCodeFreeModels")
        offeredModels[LocalBrain.openCode.providerID]?.removeAll { $0 == model }
    }

    /// Every model known for a provider (live catalog + suggestions + default), without repeats.
    /// Used when searching by name; default pickers show `frontierModelChoices(for:including:)`.
    public func modelChoices(for providerID: UUID) -> [String] {
        if providerID == ChatGPTPlan.providerID {
            var names: [String] = [ChatGPTPlan.latestModel]
            let live = offeredModels[providerID] ?? []
            if !live.isEmpty {
                names += live
            } else if let cached = rest.chatGPT?.availableModels, !cached.isEmpty {
                names += cached.map(\.id)
            }
            names += ChatGPTPlan.knownModels.map(\.id)
            var seen = Set<String>()
            return names.filter { seen.insert($0).inserted }
        }
        if providerID == LocalBrain.claudeCode.providerID {
            let live = offeredModels[providerID] ?? []
            var names = live.isEmpty ? LocalBrain.claudeCode.suggestedModels : live
            if let def = provider(providerID)?.defaultModel,
               !def.isEmpty, !LocalBrain.isClaudeCodeFamilyAlias(def) {
                names.insert(def, at: 0)
            }
            var seen = Set<String>()
            return names.filter { seen.insert($0).inserted }
        }
        let live = offeredModels[providerID] ?? []
        var names = LocalBrain(providerID: providerID)?.suggestedModels ?? []
        if let config = provider(providerID) {
            // OpenAI keeps its own list: the plan and the API share the names, so both offer them
            // even before either has answered with what the account actually has.
            names += OpenAIModels.suggestions(for: config)
            if live.isEmpty {
                names += FrontierModels.fallbackSuggestions(for: config)
            }
            if !config.defaultModel.isEmpty { names.insert(config.defaultModel, at: 0) }
        }
        names += live
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// Current top frontier models for default menus and pickers, hiding older generations and
    /// dated snapshots unless searched. Always preserves `currentModel` if the teammate runs one.
    public func frontierModelChoices(for providerID: UUID, including currentModel: String? = nil) -> [String] {
        let config = provider(providerID)
        if providerID == ChatGPTPlan.providerID {
            let live = offeredModels[providerID] ?? []
            let cached = rest.chatGPT?.availableModels?.map(\.id) ?? []
            let source = !live.isEmpty ? live : (!cached.isEmpty ? cached : ChatGPTPlan.knownModels.map(\.id))
            return FrontierModels.filter([ChatGPTPlan.latestModel] + source, provider: config, including: currentModel)
        }
        if providerID == LocalBrain.openCode.providerID {
            let live = offeredModels[providerID] ?? []
            return FrontierModels.filter([LocalBrain.openCodeAutoFreeModel] + live, provider: config, including: currentModel)
        }
        if providerID == LocalBrain.claudeCode.providerID {
            let live = offeredModels[providerID] ?? []
            let source = live.isEmpty ? LocalBrain.claudeCode.suggestedModels : live
            return FrontierModels.filter(source, provider: config, including: currentModel)
        }
        let live = offeredModels[providerID] ?? []
        if !live.isEmpty {
            var source = live
            if let def = config?.defaultModel, def == "openrouter/auto", !source.contains(def) {
                source.insert(def, at: 0)
            }
            return FrontierModels.filter(source, provider: config, including: currentModel)
        }
        return FrontierModels.filter(modelChoices(for: providerID), provider: config, including: currentModel)
    }

    /// The exact model ID to assign when switching a teammate to `providerID`, avoiding empty
    /// "Default" or bare family aliases whenever a concrete model is known.
    public func preferredModel(for providerID: UUID) -> String {
        if providerID == LocalBrain.claudeCode.providerID {
            let live = offeredModels[providerID] ?? []
            let raw = provider(providerID)?.defaultModel ?? LocalBrain.claudeCode.defaultModel
            return LocalBrain.resolveClaudeCodeExactModel(raw, available: live)
        }
        if providerID == LocalBrain.codex.providerID {
            if let def = provider(providerID)?.defaultModel, !def.isEmpty { return def }
            return frontierModelChoices(for: providerID).first ?? offeredModels[providerID]?.first ?? ""
        }
        if providerID == LocalBrain.gemini.providerID {
            if let def = provider(providerID)?.defaultModel, !def.isEmpty { return def }
            return frontierModelChoices(for: providerID).first ?? offeredModels[providerID]?.first ?? ""
        }
        let live = offeredModels[providerID] ?? []
        if !live.isEmpty {
            let frontier = frontierModelChoices(for: providerID)
            if let def = provider(providerID)?.defaultModel, !def.isEmpty, frontier.contains(def) {
                return def
            }
            if let top = frontier.first, !top.isEmpty { return top }
        }
        if let def = provider(providerID)?.defaultModel, !def.isEmpty { return def }
        return frontierModelChoices(for: providerID).first ?? ""
    }

    /// Exact human-readable model label for a `(model, providerID)` pair so the UI never hides
    /// which version is running behind bare aliases ("Opus", "Fable") or "Default".
    public func displayModel(for modelID: String, providerID: UUID) -> String {
        if providerID == LocalBrain.claudeCode.providerID {
            if modelID.isEmpty || LocalBrain.isClaudeCodeFamilyAlias(modelID) {
                let exact = LocalBrain.resolveClaudeCodeExactModel(modelID, available: offeredModels[providerID] ?? [])
                return ModelName.display(exact)
            }
            return ModelName.display(modelID)
        }
        if providerID == LocalBrain.codex.providerID, modelID.isEmpty {
            if let exact = offeredModels[providerID]?.first, !exact.isEmpty {
                return ModelName.display(exact)
            }
            return provider(providerID)?.name ?? "Codex"
        }
        if providerID == ChatGPTPlan.providerID {
            if modelID.isEmpty || modelID == ChatGPTPlan.latestModel {
                if let first = offeredModels[providerID]?.first
                    ?? rest.chatGPT?.availableModels?.first?.id {
                    let name = chatGPTModelName(for: first) ?? ModelName.display(first)
                    return "\(name) (Latest)"
                }
                return ModelName.display(ChatGPTPlan.latestModel)
            }
            return chatGPTModelName(for: modelID) ?? ModelName.display(modelID)
        }
        if providerID == LocalBrain.openCode.providerID, modelID == LocalBrain.openCodeAutoFreeModel {
            if let first = offeredModels[providerID]?.first, !first.isEmpty {
                return "\(ModelName.display(first)) (Free)"
            }
            return ModelName.display(modelID)
        }
        if modelID.isEmpty {
            return provider(providerID)?.name ?? "Default"
        }
        return ModelName.display(modelID)
    }

    /// Convenience overload for an agent's current brain.
    public func displayModel(for agent: Agent) -> String {
        displayModel(for: agent.model, providerID: agent.providerID)
    }

    /// Preloads local CLI model catalogs (Claude Code & Codex read local cache files in <1ms with
    /// no network or subprocess) and upgrades any empty Codex model or legacy bare Claude alias.
    public func preloadLocalBrainModels() async {
        // A build without these brains never reads their folders (~/.claude, ~/.codex).
        guard LocalBrain.claudeCode.isEnabledInBuild || LocalBrain.codex.isEnabledInBuild else { return }
        if LocalBrain.claudeCode.isEnabledInBuild { await loadModels(for: LocalBrain.claudeCode.providerID) }
        if LocalBrain.codex.isEnabledInBuild { await loadModels(for: LocalBrain.codex.providerID) }

        let claudeID = LocalBrain.claudeCode.providerID
        let claudeCatalog = offeredModels[claudeID] ?? []
        let codexID = LocalBrain.codex.providerID
        let codexDefault = offeredModels[codexID]?.first

        var changed = false
        for index in rest.agents.indices {
            let agent = rest.agents[index]
            if agent.providerID == claudeID,
               agent.model.isEmpty || LocalBrain.isClaudeCodeFamilyAlias(agent.model) {
                let exact = LocalBrain.resolveClaudeCodeExactModel(agent.model, available: claudeCatalog)
                if exact != agent.model {
                    state.agents[index].model = exact
                    changed = true
                }
            } else if agent.providerID == codexID, agent.model.isEmpty, let codexDefault, !codexDefault.isEmpty {
                state.agents[index].model = codexDefault
                changed = true
            }
        }
        if changed { save() }
    }

    /// The exact models detected as available on the signed-in ChatGPT plan (live or cached from sign-in),
    /// or nil when not signed in / no live list has been fetched yet.
    public var chatGPTAvailableModelIDs: Set<String>? {
        guard isChatGPTSignedIn else { return nil }
        let live = offeredModels[ChatGPTPlan.providerID] ?? []
        let source = !live.isEmpty ? live : (rest.chatGPT?.availableModels?.map(\.id) ?? [])
        guard !source.isEmpty else { return nil }
        var available = Set(source)
        available.insert(ChatGPTPlan.latestModel)
        return available
    }

    /// Human-readable display name for a ChatGPT plan model, preferring the live `display_name`
    /// OpenAI returned for the user's account.
    public func chatGPTModelName(for id: String) -> String? {
        if let live = rest.chatGPT?.availableModels?.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
            return live.name
        }
        return ChatGPTPlan.knownModelName(for: id)
    }

    func client(for config: ProviderConfig) -> any ChatProvider {
        if config.id == ChatGPTPlan.providerID {
            return ChatGPTPlanProvider { [weak self] in
                guard let self else { throw ChatGPTPlanError.notSignedIn }
                return try await self.chatGPTAccessToken()
            }
        }
        // Turns wait for the launch preload (see `waitForKeys`), so this never reads the Keychain
        // while a dialog could be waiting.
        return makeProvider(config, apiKey(for: config.id))
    }

    public var isChatGPTSignedIn: Bool { rest.chatGPT?.isSignedIn == true }

    /// Sends the person to ChatGPT in the browser. Tokens land in the Keychain. Answers what went wrong, or nil.
    public func signInToChatGPT(open: @escaping @Sendable (URL) -> Void) async -> String? {
        let host = rest.chatGPT?.hostID ?? ChatGPTLink.newHostID()
        if rest.chatGPT == nil {
            state.chatGPT = ChatGPTLink(hostID: host)
            save()
        }
        do {
            let receiver = try await LoopbackReceiver.start(path: ChatGPTPlan.callbackPath)
            let current = rest.chatGPT
            let result = try await ChatGPTSignIn(fetch: oauthFetch).run(
                redirect: receiver.redirect,
                hostID: host,
                existing: current?.isSignedIn == true ? current : nil,
                idToken: loadChatGPTSecrets()?.idToken,
                open: { open($0) },
                waitForCallback: { try await receiver.waitForCallback() },
                now: clock()
            )
            try store(result.secrets)
            state.chatGPT = result.link
            if let listed = result.link.availableModels, !listed.isEmpty {
                offeredModels[ChatGPTPlan.providerID] = listed.map(\.id)
                offeredModelsFetchedAt[ChatGPTPlan.providerID] = clock()
            }
            if let index = rest.providers.firstIndex(where: { $0.id == ChatGPTPlan.providerID }) {
                state.providers[index].defaultModel = ChatGPTPlan.latestModel
            }
            for index in rest.agents.indices
            where rest.agents[index].providerID == ChatGPTPlan.providerID
                && (rest.agents[index].model.isEmpty || rest.agents[index].model == current?.model) {
                state.agents[index].model = ChatGPTPlan.latestModel
            }
            save()
            return nil
        } catch is CancellationError {
            return "Sign-in was cancelled."
        } catch {
            diagnostics.record(.signIn, redactedSecrets(error.localizedDescription), at: clock())
            return error.localizedDescription
        }
    }

    /// Forgets the ChatGPT plan tokens. The host id stays, so the next sign-in is the same Mac.
    public func signOutOfChatGPT() {
        chatGPTRefreshTask?.cancel()
        chatGPTRefreshTask = nil
        try? rememberSecret(nil, for: ChatGPTPlan.secretKey)
        offeredModels[ChatGPTPlan.providerID] = nil
        offeredModelsFetchedAt[ChatGPTPlan.providerID] = nil
        if let host = rest.chatGPT?.hostID {
            state.chatGPT = ChatGPTLink(hostID: host)
            save()
        }
    }

    /// Who, if anyone, is signed in with Google in the Antigravity CLI that backs Gemini plan.
    public func geminiLoginStatus() async -> GeminiLoginStatus {
        await LocalBrainLocator().geminiLoginStatus()
    }

    /// Opens the Antigravity CLI's browser sign-in for the person's Google AI plan. The CLI keeps
    /// the session; Muster stores no token. Answers what went wrong, or nil.
    public func signInToGeminiPlan() async -> String? {
        let failure = await LocalBrainLocator().signInToGemini()
        if let failure {
            diagnostics.record(.signIn, redactedSecrets(failure), at: clock())
        } else {
            await loadModels(for: LocalBrain.gemini.providerID, refresh: true)
        }
        return failure
    }

    private func chatGPTAccessToken() async throws -> String {
        if let existing = chatGPTRefreshTask { return try await existing.value }
        guard let clientID = rest.chatGPT?.clientID, rest.chatGPT?.isSignedIn == true else {
            throw ChatGPTPlanError.notSignedIn
        }
        guard let stored = loadChatGPTSecrets() else { throw ChatGPTPlanError.notSignedIn }
        if stored.expiresAt.timeIntervalSince(clock()) < 60 {
            let task = Task<String, Error> { @MainActor in
                let renewed = try await ChatGPTSignIn(fetch: oauthFetch).refresh(stored, clientID: clientID, now: clock())
                try store(renewed)
                return renewed.accessToken
            }
            chatGPTRefreshTask = task
            defer { chatGPTRefreshTask = nil }
            return try await task.value
        }
        return stored.accessToken
    }

    private func loadChatGPTSecrets() -> ChatGPTSecrets? {
        guard let text = cachedSecret(ChatGPTPlan.secretKey), let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatGPTSecrets.self, from: data)
    }

    func store(_ secrets: ChatGPTSecrets) throws {
        let data = try JSONEncoder().encode(secrets)
        try rememberSecret(String(data: data, encoding: .utf8), for: ChatGPTPlan.secretKey)
    }

    /// Whether a signed-in connector has tokens in the Keychain.
    public func isSignedIn(_ connectorID: UUID) -> Bool {
        storedTokens(connectorID) != nil
    }

    /// Signs a connector in through the browser: `open` shows the service's page, the person
    /// approves, and the tokens go to the Keychain. Answers what went wrong, or nil.
    public func signIn(_ connectorID: UUID, open: @escaping @Sendable (URL) -> Void) async -> String? {
        guard let connector = connector(connectorID), case let .http(url) = connector.transport else {
            return "Only connectors with an https address can sign in."
        }
        do {
            let receiver = try await LoopbackReceiver.start()
            let tokens = try await OAuthSignIn(server: url, fetch: oauthFetch).run(
                redirect: receiver.redirect,
                open: { open($0) },
                waitForCallback: { try await receiver.waitForCallback() },
                now: clock()
            )
            try store(tokens, for: connectorID)
            stopConnector(connectorID)
            connectorProblems[connectorID] = nil
            connectorStatus[connectorID] = .idle
            return nil
        } catch is CancellationError {
            return "Sign-in was cancelled."
        } catch {
            diagnostics.record(.signIn, redactedSecrets(error.localizedDescription), at: clock())
            return error.localizedDescription
        }
    }

    /// Whether an https connector's server offers browser sign-in Muster can use.
    public func serverSignsIn(_ connectorID: UUID) async -> Bool {
        guard let connector = connector(connectorID), case let .http(url) = connector.transport else { return false }
        return await OAuthSignIn(server: url, fetch: oauthFetch).canSignIn()
    }

    /// Forgets a connector's tokens and stops it.
    public func signOut(_ connectorID: UUID) {
        try? rememberSecret(nil, for: Connector.tokensKey(connectorID: connectorID))
        stopConnector(connectorID)
        connectorStatus[connectorID] = .idle
    }

    func storedTokens(_ connectorID: UUID) -> OAuthTokens? {
        cachedSecret(Connector.tokensKey(connectorID: connectorID))
            .flatMap { try? JSONDecoder().decode(OAuthTokens.self, from: Data($0.utf8)) }
    }

    func store(_ tokens: OAuthTokens, for connectorID: UUID) throws {
        let data = try JSONEncoder().encode(tokens)
        try rememberSecret(String(decoding: data, as: UTF8.self), for: Connector.tokensKey(connectorID: connectorID))
    }

    /// A current access token: the stored one, refreshed first when it is about to expire.
    /// Nil when the connector is not signed in or the refresh was refused.
    func accessToken(for connector: Connector) async -> String? {
        if let existing = connectorRefreshTasks[connector.id] { return await existing.value }
        guard let tokens = storedTokens(connector.id) else { return nil }
        if tokens.needsRefresh(at: clock()) {
            let connectorID = connector.id
            let task = Task<String?, Never> { @MainActor in
                guard let fresh = try? await OAuthSignIn.refresh(tokens, fetch: oauthFetch, now: clock()) else { return nil }
                try? store(fresh, for: connectorID)
                return fresh.accessToken
            }
            connectorRefreshTasks[connectorID] = task
            defer { connectorRefreshTasks[connectorID] = nil }
            return await task.value
        }
        return tokens.accessToken
    }

    /// Signs a token connector in through GitHub's device flow with the person's own OAuth app:
    /// `show` gets the code to enter, the token lands in the connector's token field. Nil when
    /// it worked and the connector started, else what went wrong.
    public func signInToGitHub(
        connectorID: UUID, clientID: String, show: @escaping @Sendable (GitHubDeviceFlow.Code) async -> Void
    ) async -> String? {
        guard let connector = connector(connectorID),
              let field = connector.fields.first(where: { $0.kind == .header && $0.bearer })
        else { return "This connector takes no token." }
        let client = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !client.isEmpty else { return "Paste your GitHub OAuth app's Client ID first." }
        do {
            let code = try await GitHubDeviceFlow.start(clientID: client, fetch: oauthFetch)
            await show(code)
            let token = try await GitHubDeviceFlow.poll(clientID: client, code: code, fetch: oauthFetch)
            try setConnectorValue(token, for: connectorID, field: field)
            return await testConnector(connectorID)
        } catch is CancellationError {
            return "Sign-in was cancelled."
        } catch {
            let problem = redacted(error.localizedDescription, connector: connector)
            diagnostics.record(.signIn, "GitHub: \(problem)", at: clock())
            return problem
        }
    }

}
