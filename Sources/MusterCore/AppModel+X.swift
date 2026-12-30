import Foundation

/// X (Twitter) API v2 integration: Keychain-backed credentials, read-only research tools for
/// teammates, and explicit click-to-publish on `DraftCard` (teammates never post without the
/// person's click, and posting unlocks only after live credential verification).
extension AppModel {
    // MARK: - X Account & Credentials

    public var xAccount: XAccount? { rest.xAccount }

    public var xCredentials: XCredentials {
        XCredentials(
            bearerToken: cachedSecret(XAPI.SecretKey.bearerToken),
            apiKey: cachedSecret(XAPI.SecretKey.apiKey),
            apiSecret: cachedSecret(XAPI.SecretKey.apiSecret),
            accessToken: cachedSecret(XAPI.SecretKey.accessToken),
            accessSecret: cachedSecret(XAPI.SecretKey.accessSecret)
        )
    }

    public var hasXReadAccess: Bool {
        xCredentials.canRead
    }

    /// True only when OAuth 1.0a credentials are present AND verified for this exact credential set.
    public var hasXPostAccess: Bool {
        let creds = xCredentials
        guard creds.canPost,
              let account = rest.xAccount,
              account.isVerified,
              account.canPost, !account.handle.isEmpty, account.userID?.isEmpty == false,
              account.credentialFingerprint == creds.fingerprint else { return false }
        return true
    }

    /// The API-verified X handle for the active credential set, or `nil` when unverified.
    public var verifiedXHandle: String? {
        guard hasXPostAccess, let handle = rest.xAccount?.handle, !handle.isEmpty else { return nil }
        return handle
    }

    /// Saves non-empty X API credentials into Keychain (never `state.json`). Any credential change
    /// invalidates prior verification and clears previous account identity until `verifyXAccount()`
    /// confirms the new credential set against `api.x.com/2`.
    @discardableResult
    public func saveXCredentials(
        bearerToken: String? = nil,
        apiKey: String? = nil,
        apiSecret: String? = nil,
        accessToken: String? = nil,
        accessSecret: String? = nil,
        handle: String? = nil
    ) throws -> XAccount {
        let beforeFingerprint = xCredentials.fingerprint
        let updates: [(String, String?)] = [
            (XAPI.SecretKey.bearerToken, bearerToken),
            (XAPI.SecretKey.apiKey, apiKey),
            (XAPI.SecretKey.apiSecret, apiSecret),
            (XAPI.SecretKey.accessToken, accessToken),
            (XAPI.SecretKey.accessSecret, accessSecret),
        ]
        for (key, raw) in updates {
            if let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                try rememberSecret(value, for: key)
            }
        }
        let creds = xCredentials
        guard creds.canRead else {
            throw XAPIError.invalidInput("Add either a Bearer Token (read-only) or all four OAuth 1.0a keys (read & post).")
        }

        let credentialsChanged = creds.fingerprint != beforeFingerprint
        if credentialsChanged {
            xVerificationGeneration += 1
            xSources.removeAll()
        }

        // Never trust an unverified handle or carry over a previous account's ID/verified status
        // across credential changes; posting stays disabled until `verifyXAccount()` succeeds.
        let cleanHandle = handle.map(XAccount.cleanHandle) ?? ""
        let stillVerified = !credentialsChanged
            && rest.xAccount?.isVerified == true
            && rest.xAccount?.credentialFingerprint == creds.fingerprint
        let account: XAccount
        if stillVerified, var existing = rest.xAccount {
            if !creds.canPost, !cleanHandle.isEmpty { existing.handle = cleanHandle }
            account = existing
        } else {
            account = XAccount(
                handle: creds.canPost ? "" : cleanHandle,
                displayName: nil,
                userID: nil,
                canRead: creds.canRead,
                canPost: false,
                isVerified: false,
                credentialFingerprint: nil
            )
        }
        state.xAccount = account
        save()
        return account
    }

    /// Marks an X account verified for demo/snapshot setups without network calls.
    public func seedDemoVerifiedXAccount(handle: String, displayName: String? = nil, photo: Data? = nil) {
        let creds = xCredentials
        guard creds.canRead else { return }
        xVerificationGeneration += 1
        state.xAccount = XAccount(
            handle: handle,
            displayName: displayName,
            userID: "demo",
            canRead: creds.canRead,
            canPost: creds.canPost,
            isVerified: true,
            credentialFingerprint: creds.fingerprint
        )
        state.xAccount?.photo = photo
        save()
    }

    /// Verifies stored X credentials against `api.x.com/2`. Discards stale responses if credentials
    /// changed or disconnected while the request was in flight, and clears posting access on failure.
    public func verifyXAccount() async -> Result<XAccount, Error> {
        let creds = xCredentials
        guard creds.canRead else { return .failure(XAPIError.notConfigured) }
        xVerificationGeneration += 1
        let generation = xVerificationGeneration
        let fingerprint = creds.fingerprint
        let fallbackHandle = rest.xAccount?.handle ?? ""
        do {
            let verified = try await XAPI.verify(
                credentials: creds,
                fallbackHandle: fallbackHandle,
                fetch: xFetch
            )
            guard generation == xVerificationGeneration, xCredentials.fingerprint == fingerprint else {
                return .failure(XAPIError.invalidInput("X credentials changed while verifying. Verify again."))
            }
            state.xAccount = verified
            save()
            return .success(verified)
        } catch {
            if generation == xVerificationGeneration, xCredentials.fingerprint == fingerprint {
                state.xAccount = XAccount(
                    handle: creds.canPost ? "" : fallbackHandle,
                    displayName: nil,
                    userID: nil,
                    canRead: creds.canRead,
                    canPost: false,
                    isVerified: false,
                    credentialFingerprint: nil
                )
                save()
            }
            diagnostics.record(.connector, "X API verify: \(error.localizedDescription)", at: clock())
            return .failure(error)
        }
    }

    /// Removes all X secrets from Keychain, invalidates in-flight verifications, and clears `state.xAccount`.
    public func disconnectX() {
        xVerificationGeneration += 1
        xSources.removeAll()
        for key in XAPI.SecretKey.all {
            try? rememberSecret(nil, for: key)
        }
        state.xAccount = nil
        save()
    }

    // MARK: - Publishing from DraftCard (Explicit User Click)

    /// Publishes an X draft card (`draft.isXDraft`) via `POST /2/tweets`. Called ONLY from the
    /// person's click on "Post on X" in `DraftCard`. Refuses terminal states (`sent`, `discarded`),
    /// drafts that already carry a `publishedURL`, concurrent in-flight publishes, and unverified credentials.
    public func publishXDraft(_ messageID: UUID, of agentID: UUID) async -> String? {
        guard let draft = message(messageID, in: agentID)?.draft, draft.isXDraft else {
            return "There is no X draft to publish."
        }
        if draft.status == .sent || draft.publishedURL != nil {
            return "This draft was already posted on X."
        }
        if draft.status == .discarded {
            return "Restore this draft before posting it on X."
        }
        guard !publishingXDraftIDs.contains(messageID) else {
            return "This draft is already being posted to X."
        }
        guard hasXPostAccess, let verifiedAccount = rest.xAccount else {
            return XAPIError.postingNotConfigured.localizedDescription
        }
        let creds = xCredentials
        let handle = verifiedAccount.handle

        publishingXDraftIDs.insert(messageID)
        defer { publishingXDraftIDs.remove(messageID) }

        do {
            let published = try await XAPI.publishPost(
                text: draft.body,
                replyToID: draft.replyToPost?.id,
                handle: handle,
                credentials: creds,
                fetch: xFetch
            )
            updateMessage(messageID, in: agentID) { message in
                message.draft?.status = .sent
                message.draft?.sentPhoto = verifiedAccount.photo
                message.draft?.sentFrom = "@\(handle)"
                message.draft?.publishedURL = published.url
            }
            save()
            return nil
        } catch {
            diagnostics.record(.connector, "X API publish: \(error.localizedDescription)", at: clock())
            return error.localizedDescription
        }
    }

    // MARK: - Read-only X Tools for Teammates

    /// X read tools. Only marked `mayRunInParallel` when the teammate may read the web without
    /// approval (`trustsWeb` or `fullAccess`), so dry-run routines (ADR 0056) and parallel tool
    /// waves never stall on an approval card.
    static func xTools(for agent: Agent) -> [ToolSpec] {
        let runsWithoutApproval = agent.trustsWeb || agent.fullAccess
        return [
            ToolSpec(
                name: "x_search_posts",
                description: "Search recent posts on X (last 7 days) using X API v2 search syntax (e.g. '\"vacation rental\" lang:es -is:retweet'). Returns text, metrics (views, likes, replies), author info, and verified x.com URLs you can pass to draft_message.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query": .object(["type": .string("string"), "description": .string("X API v2 search query.")]),
                        "max_results": .object(["type": .string("integer"), "description": .string("Number of posts to return (10 to 50, default 15).")]),
                        "sort_order": .object(["type": .string("string"), "enum": .array([.string("relevancy"), .string("recency")]), "description": .string("Sort by relevancy (default) or recency.")]),
                    ]),
                    "required": .array([.string("query")]),
                ]),
                mayRunInParallel: runsWithoutApproval
            ),
            ToolSpec(
                name: "x_user_posts",
                description: "Read recent posts and profile stats for an X username (e.g. 'sample_team' or '@sample_host'). Omit username to read the person's own connected X account.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "username": .object(["type": .string("string"), "description": .string("X handle with or without @. Defaults to the connected X account.")]),
                        "max_results": .object(["type": .string("integer"), "description": .string("Number of posts to return (5 to 30, default 10).")]),
                        "exclude_replies": .object(["type": .string("boolean"), "description": .string("Skip replies (default true).")]),
                        "exclude_retweets": .object(["type": .string("boolean"), "description": .string("Skip reposts (default true).")]),
                    ]),
                ]),
                mayRunInParallel: runsWithoutApproval
            ),
            ToolSpec(
                name: "x_get_post",
                description: "Read one X post by its https://x.com/handle/status/ID URL or numeric ID, including full text, author and engagement metrics.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "url_or_id": .object(["type": .string("string"), "description": .string("Post URL or numeric status ID.")]),
                    ]),
                    "required": .array([.string("url_or_id")]),
                ]),
                mayRunInParallel: runsWithoutApproval
            ),
        ]
    }

    func xNote(for agent: Agent) -> String? {
        guard hasXReadAccess else { return nil }
        let handle = verifiedXHandle ?? (rest.xAccount?.isVerified == true ? rest.xAccount?.handle : nil) ?? ""
        let who = handle.isEmpty ? "the person's X account" : "@\(handle)"
        let publishNote = hasXPostAccess
            ? "To propose a post or reply, call draft_message with channel \"X\" (and reply_to_url + source_excerpt for replies): \(userName) reviews the card and clicks Post on X to publish directly from \(who). Never claim you posted it yourself."
            : "To propose a post or reply, call draft_message with channel \"X\" (and reply_to_url + source_excerpt for replies): \(userName) sees a card to edit and copy."
        return """
        X API is connected for \(who). Use x_search_posts, x_user_posts and x_get_post to research \
        niche posts, monitor target accounts and inspect recent posts on \(who) before writing. \
        \(publishNote)
        """
    }

    func useXTool(_ call: ToolCall, as agent: Agent) async -> String {
        let creds = xCredentials
        guard creds.canRead else { return "Error: \(XAPIError.notConfigured.localizedDescription)" }
        let current = rest.agents.first { $0.id == agent.id } ?? agent
        let needsApproval = !current.fullAccess && !current.trustsWeb

        // Defense in depth: a dry-run routine must never stall waiting on an approval card (ADR 0056).
        if activeDryRunRoutine[agent.id] != nil && needsApproval {
            return "Error: X research needs web approval and is skipped during a dry-run rehearsal."
        }

        // The account may have changed while the approval card was waiting.
        func approvedCard(_ subject: String) async -> ChatMessage? {
            guard let card = await showCard(Activity(kind: .web, subject: subject), to: agent.id, asking: needsApproval) else {
                return nil
            }
            guard !Task.isCancelled, xCredentials.fingerprint == creds.fingerprint else {
                finishActivity(card.id, in: agent.id, output: "X request cancelled.", failed: true)
                return nil
            }
            return card
        }

        func remember(_ posts: [XTimelinePost]) {
            guard xCredentials.fingerprint == creds.fingerprint, !Task.isCancelled else { return }
            xSources[agent.id] = Array(((xSources[agent.id] ?? []) + posts).suffix(150))
        }

        switch call.name {
        case "x_search_posts":
            struct Arguments: Decodable {
                let query: String
                let max_results: Int?
                let sort_order: String?
            }
            guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
                return "Error: x_search_posts needs a `query` string."
            }
            let subject = "X search: \(args.query)"
            guard let card = await approvedCard(subject) else {
                return saidNo
            }
            do {
                let posts = try await XAPI.searchRecentPosts(
                    query: args.query,
                    maxResults: args.max_results ?? 15,
                    sortOrder: args.sort_order ?? "relevancy",
                    credentials: creds,
                    fetch: xFetch
                )
                remember(posts)
                let output = XAPI.formatPosts(posts, heading: "X search results for `\(args.query)` (\(posts.count)):")
                finishActivity(card.id, in: agent.id, output: output, failed: false)
                return output
            } catch {
                let message = "Error: \(error.localizedDescription)"
                finishActivity(card.id, in: agent.id, output: message, failed: true)
                return message
            }

        case "x_user_posts":
            struct Arguments: Decodable {
                let username: String?
                let max_results: Int?
                let exclude_replies: Bool?
                let exclude_retweets: Bool?
            }
            let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))
            let handle = XAccount.cleanHandle(args?.username ?? rest.xAccount?.handle ?? "")
            guard !handle.isEmpty else {
                return "Error: pass a `username` (or set the connected X handle in Settings → X)."
            }
            let subject = "X posts: @\(handle)"
            guard let card = await approvedCard(subject) else {
                return saidNo
            }
            do {
                let result = try await XAPI.userPosts(
                    username: handle,
                    maxResults: args?.max_results ?? 10,
                    excludeReplies: args?.exclude_replies ?? true,
                    excludeRetweets: args?.exclude_retweets ?? true,
                    credentials: creds,
                    fetch: xFetch
                )
                remember(result.posts)
                let output = XAPI.formatUserTimeline(user: result.user, posts: result.posts)
                finishActivity(card.id, in: agent.id, output: output, failed: false)
                return output
            } catch {
                let message = "Error: \(error.localizedDescription)"
                finishActivity(card.id, in: agent.id, output: message, failed: true)
                return message
            }

        case "x_get_post":
            struct Arguments: Decodable {
                let url_or_id: String
            }
            guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
                return "Error: x_get_post needs `url_or_id`."
            }
            let subject = "X post: \(args.url_or_id)"
            guard let card = await approvedCard(subject) else {
                return saidNo
            }
            do {
                let post = try await XAPI.getPost(urlOrID: args.url_or_id, credentials: creds, fetch: xFetch)
                remember([post])
                let output = XAPI.formatPosts([post], heading: "X post \(post.id):")
                finishActivity(card.id, in: agent.id, output: output, failed: false)
                return output
            } catch {
                let message = "Error: \(error.localizedDescription)"
                finishActivity(card.id, in: agent.id, output: message, failed: true)
                return message
            }

        default:
            return "Error: unknown X tool `\(call.name)`."
        }
    }

    private func finishActivity(_ id: UUID, in agentID: UUID, output: String, failed: Bool) {
        updateMessage(id, in: agentID) { message in
            message.activity?.output = String(output.prefix(2_000))
            message.activity?.status = failed ? .failed : .done
        }
    }
}
