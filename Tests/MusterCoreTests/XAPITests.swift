import Foundation
import Testing
@testable import MusterCore

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        items.append(request)
        lock.unlock()
    }

    var last: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return items.last
    }
}

@Suite("X API v2")
struct XAPITests {
    @Test @MainActor func disconnectWhileWaitingCancelsApprovedRead() async throws {
        let requests = RequestLog()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel.offline(store: StateStore(fileURL: dir.appendingPathComponent("state.json")), secrets: MemorySecrets(), xFetch: { request in
            requests.append(request)
            throw XAPIError.invalidResponse
        })
        try model.saveXCredentials(bearerToken: "test")
        var agent = try #require(model.agents.first)
        agent.trustsWeb = false
        agent.fullAccess = false
        model.updateAgent(agent)
        let call = ToolCall(id: "read", name: "x_get_post", arguments: #"{"url_or_id":"123"}"#)
        let read = Task { await model.useXTool(call, as: agent) }
        defer { read.cancel() }
        await eventually { model.pendingApproval(of: agent.id) != nil }
        let card = try #require(model.pendingApproval(of: agent.id))
        model.disconnectX()
        model.resolveApproval(card.id, approve: true)
        _ = await read.value
        #expect(requests.last == nil)
        #expect(model.message(card.id, in: agent.id)?.activity?.status == .failed)
    }

    @Test @MainActor func onlyMatchedXReadsDecorateDrafts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel.offline(
            store: StateStore(fileURL: dir.appendingPathComponent("state.json")), secrets: MemorySecrets(),
            xFetch: { request in
                let url = try #require(request.url)
                let photo = url.host == "pbs.twimg.com"
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": photo ? "image/jpeg" : "application/json"])!
                if photo {
                    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                    return (Data([1, 2, 3]), response)
                }
                #expect(url.absoluteString.contains("profile_image_url"))
                let json = """
                {"data":{"id":"123","text":"Original","created_at":"2026-12-26T10:00:00.000Z","author_id":"7"},
                "includes":{"users":[{"id":"7","username":"studio","name":"The Studio","verified":true,
                "profile_image_url":"https://pbs.twimg.com/profile_images/123/photo_normal.jpg"}]}}
                """
                return (Data(json.utf8), response)
            }
        )
        try model.saveXCredentials(bearerToken: "test")
        var agent = try #require(model.agents.first)
        agent.trustsWeb = true
        model.updateAgent(agent)
        _ = await model.useXTool(ToolCall(id: "get", name: "x_get_post", arguments: #"{"url_or_id":"123"}"#), as: agent)
        func reply(_ handle: String) -> Draft.XPost? {
            let args = #"{"body":"Reply","reply_to_url":"https://x.com/\#(handle)/status/123","source_excerpt":"Guess"}"#
            _ = model.useDraft(ToolCall(id: "draft", name: "draft_message", arguments: args), as: agent)
            return model.messages(for: agent.id).last?.draft?.replyToPost
        }
        #expect(reply("other")?.verified == nil)
        let post = try #require(reply("studio"))
        #expect(post.verified == true)
        #expect(post.displayName == "The Studio")
        #expect(post.excerpt == "Original")
        let created = try #require(post.postedAt)
        #expect(post.age(at: created.addingTimeInterval(28800)) == "8h")
        await eventually {
            model.messages(for: agent.id).last?.draft?.replyToPost?.photo == Data([1, 2, 3])
        }
        model.disconnectX()
        #expect(reply("studio")?.verified == nil)
    }

    @Test(.needsAMac) func oauth1HeaderIsDeterministicForFixedInputs() {
        let creds = XCredentials(
            apiKey: "test-apikey",
            apiSecret: "test-apisecret",
            accessToken: "test-accesstoken",
            accessSecret: "test-accesssecret"
        )
        let header = XAPI.oauth1AuthorizationHeader(
            method: "POST",
            baseURL: "https://api.x.com/2/tweets",
            queryItems: [],
            credentials: creds,
            timestamp: "1318622958",
            nonce: "test-nonce"
        )
        #expect(header != nil)
        #expect(header?.hasPrefix("OAuth ") == true)
        #expect(header?.contains("oauth_consumer_key=\"test-apikey\"") == true)
        #expect(header?.contains("oauth_signature_method=\"HMAC-SHA1\"") == true)
        #expect(header?.contains("oauth_token=\"test-accesstoken\"") == true)
        #expect(header?.contains("oauth_version=\"1.0\"") == true)

        let second = XAPI.oauth1AuthorizationHeader(
            method: "POST",
            baseURL: "https://api.x.com/2/tweets",
            queryItems: [],
            credentials: creds,
            timestamp: "1318622958",
            nonce: "test-nonce"
        )
        #expect(header == second)
    }

    @Test func extractPostIDAcceptsRawIDAndStatusURLs() {
        #expect(XAPI.extractPostID(from: "1876543210987654321") == "1876543210987654321")
        #expect(XAPI.extractPostID(from: "https://x.com/sample_team/status/1876543210987654321") == "1876543210987654321")
        #expect(XAPI.extractPostID(from: "https://twitter.com/sample_host/status/1876543210987654321") == "1876543210987654321")
        #expect(XAPI.extractPostID(from: "https://evil.example/a/status/1876543210987654321") == nil)
        #expect(XAPI.extractPostID(from: "not-a-post") == nil)
    }

    @Test(.needsAMac) @MainActor func credentialsStayInKeychainAndPublishUpdatesDraftCard() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-x-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateURL = dir.appendingPathComponent("state.json")
        let store = StateStore(fileURL: stateURL)
        let secrets = MemorySecrets()

        let requests = RequestLog()
        let fetch: HTTPFetch = { request in
            requests.append(request)
            let url = request.url!.absoluteString
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.contains("/users/me") {
                let json = #"{"data":{"id":"42","username":"sample_team","name":"Sample","public_metrics":{"followers_count":120,"tweet_count":8}}}"#
                return (Data(json.utf8), http)
            }
            if request.httpMethod == "POST", url.hasSuffix("/2/tweets") {
                let json = #"{"data":{"id":"999888777666555","text":"Reply body"}}"#
                return (Data(json.utf8), http)
            }
            return (Data("{}".utf8), http)
        }

        let model = AppModel.offline(store: store, secrets: secrets, xFetch: fetch)
        let agent = try #require(model.agents.first)

        _ = try model.saveXCredentials(
            apiKey: "ck-secret-value", apiSecret: "cs-secret-value",
            accessToken: "at-secret-value", accessSecret: "as-secret-value"
        )
        #expect(model.hasXReadAccess)
        // Posting stays locked until credentials are verified against api.x.com/2.
        #expect(!model.hasXPostAccess)

        // Secrets must never appear in encoded AppState.
        let encodedState = String(decoding: try JSONEncoder().encode(model.state), as: UTF8.self)
        #expect(!encodedState.contains("cs-secret-value"))
        #expect(!encodedState.contains("as-secret-value"))

        let verifyResult = await model.verifyXAccount()
        let verified = try verifyResult.get()
        #expect(verified.handle == "sample_team")
        #expect(verified.canPost)
        #expect(verified.isVerified)
        #expect(model.hasXPostAccess)
        #expect(model.verifiedXHandle == "sample_team")

        // Create a reply draft card and publish via explicit user click.
        var draft = Draft(kind: .message, body: "En Nochevieja: rechazo educado.", channel: "X")
        draft.replyToPost = Draft.XPost(url: "https://x.com/sample_host/status/1876543210987654321", excerpt: "Petición de Nochevieja")
        let card = ChatMessage(role: .assistant, content: "", draft: draft)
        model.append(card, to: agent.id)

        let error = await model.publishXDraft(card.id, of: agent.id)
        #expect(error == nil)

        let updated = try #require(model.message(card.id, in: agent.id)?.draft)
        #expect(updated.status == Draft.Status.sent)
        #expect(updated.sentFrom == "@sample_team")
        #expect(updated.publishedURL == "https://x.com/sample_team/status/999888777666555")

        let postRequest = try #require(requests.last)
        #expect(postRequest.httpMethod == "POST")
        #expect(postRequest.value(forHTTPHeaderField: "Authorization")?.hasPrefix("OAuth ") == true)
        let bodyText = String(decoding: postRequest.httpBody ?? Data(), as: UTF8.self)
        #expect(bodyText.contains("1876543210987654321"))
        #expect(bodyText.contains("En Nochevieja"))

        // Disconnect clears Keychain secrets and state.xAccount.
        model.disconnectX()
        #expect(model.xAccount == nil)
        #expect(!model.hasXReadAccess)
        #expect(!model.hasXPostAccess)
    }

    @Test @MainActor func readToolsSearchAndReadUserTimelineAndExposeBridgeTools() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-x-tools-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let secrets = MemorySecrets()

        let fetch: HTTPFetch = { request in
            let url = request.url!.absoluteString
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.contains("/tweets/search/recent") {
                let json = """
                {
                  "data": [
                    {
                      "id": "1900000000000000001",
                      "text": "Os llega una petición de Nochevieja con 1 reseña muy negativa.",
                      "created_at": "2026-12-26T10:00:00Z",
                      "author_id": "u1",
                      "public_metrics": {"impression_count": 25200, "like_count": 140, "reply_count": 32, "retweet_count": 8}
                    }
                  ],
                  "includes": {
                    "users": [
                      {"id": "u1", "username": "sample_host", "name": "Sample Host"},
                      {"id": "u1", "username": "sample_host", "name": "Sample Host", "public_metrics": {"followers_count": 5196}}
                    ]
                  }
                }
                """
                return (Data(json.utf8), http)
            }
            if url.contains("/users/by/username/sample_team") {
                let json = #"{"data":{"id":"u99","username":"sample_team","name":"Sample","description":"Guías digitales","public_metrics":{"followers_count":2,"tweet_count":8}}}"#
                return (Data(json.utf8), http)
            }
            if url.contains("/users/u99/tweets") {
                let json = #"{"data":[{"id":"1900000000000000002","text":"Primer post de prueba","created_at":"2026-12-25T09:00:00Z","public_metrics":{"impression_count":410,"like_count":12,"reply_count":1,"retweet_count":0}}]}"#
                return (Data(json.utf8), http)
            }
            return (Data("{}".utf8), http)
        }

        let model = AppModel.offline(store: store, secrets: secrets, xFetch: fetch)
        var agent = try #require(model.agents.first)
        agent.trustsWeb = true
        model.updateAgent(agent)

        _ = try model.saveXCredentials(bearerToken: "bt-123", handle: "sample_team")

        // Search tool formats metrics + verified URL ready for draft_message.
        let searchCall = ToolCall(id: "t1", name: "x_search_posts", arguments: #"{"query":"alquiler vacacional lang:es","max_results":10}"#)
        let searchOutput = await model.useXTool(searchCall, as: agent)
        #expect(searchOutput.contains("@sample_host"))
        #expect(searchOutput.contains("25.2k views"))
        #expect(searchOutput.contains("https://x.com/sample_host/status/1900000000000000001"))

        // User timeline defaults to connected @sample_team when username is omitted.
        let timelineCall = ToolCall(id: "t2", name: "x_user_posts", arguments: "{}")
        let timelineOutput = await model.useXTool(timelineCall, as: agent)
        #expect(timelineOutput.contains("@sample_team"))
        #expect(timelineOutput.contains("Primer post de prueba"))

        // MCP bridge exposes read-only X tools to local coding CLIs when X is connected.
        let bridgeNames = Set(model.bridgeToolSpecs(for: agent.id).map(\.name))
        #expect(bridgeNames.contains("muster_x_search_posts"))
        #expect(bridgeNames.contains("muster_x_user_posts"))
        #expect(bridgeNames.contains("muster_x_get_post"))

        model.activeDryRunRoutine[agent.id] = UUID()
        let (output, failed) = await model.performBridgeTool(
            callingID: agent.id, name: "muster_x_search_posts", arguments: ["query": .string("demo")]
        )
        #expect(!failed)
        #expect(output.contains("@sample_host"))

        // Instructions tell the teammate how to use X tools and draft_message.
        let note = model.xNote(for: agent) ?? ""
        #expect(note.contains("x_search_posts"))
    }

    @Test(.needsAMac) @MainActor func terminalPublishedAndInFlightDraftsCannotBeDoublePosted() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-x-double-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let secrets = MemorySecrets()

        let requests = RequestLog()
        let fetch: HTTPFetch = { request in
            requests.append(request)
            let url = request.url!.absoluteString
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.contains("/users/me") {
                return (Data(#"{"data":{"id":"42","username":"sample_team","name":"Sample"}}"#.utf8), http)
            }
            if request.httpMethod == "POST" {
                try? await Task.sleep(for: .milliseconds(80))
                return (Data(#"{"data":{"id":"99","text":"Hello"}}"#.utf8), http)
            }
            return (Data("{}".utf8), http)
        }

        let model = AppModel.offline(store: store, secrets: secrets, xFetch: fetch)
        _ = try model.saveXCredentials(apiKey: "ck", apiSecret: "cs", accessToken: "at", accessSecret: "as")
        _ = try await model.verifyXAccount().get()
        let agent = try #require(model.agents.first)

        // Sent, discarded, or already carrying publishedURL must be rejected before any POST.
        for status in [Draft.Status.sent, .discarded] {
            let item = ChatMessage(role: .assistant, content: "", draft: Draft(kind: .message, body: "Hello", channel: "X", status: status))
            model.append(item, to: agent.id)
            #expect(await model.publishXDraft(item.id, of: agent.id) != nil)
        }
        var withURL = Draft(kind: .message, body: "Hello", channel: "X", status: .copied)
        withURL.publishedURL = "https://x.com/sample_team/status/123"
        let alreadyLinked = ChatMessage(role: .assistant, content: "", draft: withURL)
        model.append(alreadyLinked, to: agent.id)
        #expect(await model.publishXDraft(alreadyLinked.id, of: agent.id) != nil)
        #expect(requests.last?.httpMethod == "GET")

        // Concurrent clicks on the same ready draft send at most one POST.
        let live = ChatMessage(role: .assistant, content: "", draft: Draft(kind: .message, body: "Once only", channel: "X"))
        model.append(live, to: agent.id)
        async let first = model.publishXDraft(live.id, of: agent.id)
        await eventually { model.publishingXDraftIDs.contains(live.id) }
        model.updateDraft(live.id, of: agent.id) { $0.body = "Changed" }
        #expect(model.message(live.id, in: agent.id)?.draft?.body == "Once only")
        let second = await model.publishXDraft(live.id, of: agent.id)
        let firstResult = await first
        #expect(firstResult == nil)
        #expect(second != nil)
        model.updateDraft(live.id, of: agent.id) { $0.status = .ready }
        #expect(model.message(live.id, in: agent.id)?.draft?.status == .sent)
    }

    @Test(.needsAMac) @MainActor func failedOrModifiedCredentialsInvalidatePostingAccess() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-x-verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let secrets = MemorySecrets()

        let failingModel = AppModel.offline(store: store, secrets: secrets, xFetch: { _ in
            throw URLError(.notConnectedToInternet)
        })
        _ = try failingModel.saveXCredentials(apiKey: "ck", apiSecret: "cs", accessToken: "at", accessSecret: "as", handle: "example")
        if case .success = await failingModel.verifyXAccount() { Issue.record("Expected verification failure") }
        #expect(!failingModel.hasXPostAccess)
        #expect(failingModel.verifiedXHandle == nil)

        // Modifying credentials after a successful verify invalidates posting immediately.
        let okModel = AppModel.offline(store: store, secrets: MemorySecrets(), xFetch: { req in
            let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"data":{"id":"42","username":"sample_team","name":"Sample"}}"#.utf8), http)
        })
        _ = try okModel.saveXCredentials(apiKey: "ck1", apiSecret: "cs1", accessToken: "at1", accessSecret: "as1")
        _ = try await okModel.verifyXAccount().get()
        #expect(okModel.hasXPostAccess)
        #expect(okModel.verifiedXHandle == "sample_team")

        _ = try okModel.saveXCredentials(apiKey: "ck2", apiSecret: "cs2", accessToken: "at2", accessSecret: "as2")
        #expect(!okModel.hasXPostAccess)
        #expect(okModel.verifiedXHandle == nil)
        #expect(okModel.xAccount?.userID == nil)
    }

    @Test @MainActor func xResearchDoesNotBlockDryRunRoutineRehearsal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-x-dryrun-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let provider = ScriptedProvider([[call("x_search_posts", #"{"query":"demo"}"#)], [.text("Done")]])
        let model = AppModel.offline(
            store: StateStore(fileURL: dir.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider }
        )
        _ = try model.saveXCredentials(bearerToken: "demo")
        let agent = try #require(model.agents.first)
        let job = model.addRoutine(for: agent.id, title: "Demo", instructions: "Review posts", schedule: .daily(hour: 9), dryRun: true)
        model.runRoutineNow(job.id)
        for _ in 0..<100 where model.isStreaming(agent.id) && !model.isWaitingForApproval(agent.id) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let waiting = model.isWaitingForApproval(agent.id)
        #expect(!waiting)
        if waiting { model.stop(agent.id) }
        await model.waitForReply(agent.id)
    }

    @Test @MainActor func latestShipPRCardWinsOverOlderCardAndProseMentions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-pr-order-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel.offline(store: StateStore(fileURL: dir.appendingPathComponent("state.json")), secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)

        let old = ShipPR(repo: "example/one", number: 3, title: "Old", status: .superseded)
        let newer = ShipPR(repo: "example/one", number: 3, title: "New", status: .shipped)
        model.append(ChatMessage(role: .assistant, content: "", shipPR: old), to: agent.id)
        model.append(ChatMessage(role: .assistant, content: "", shipPR: newer), to: agent.id)
        model.append(ChatMessage(role: .assistant, content: "Check https://github.com/example/one/pull/3"), to: agent.id)

        let panel = try #require(model.pullRequests(in: agent.id).first)
        #expect(panel.title == "New")
        #expect(panel.status == .merged)
        #expect(panel.status == model.pullRequestStatus(owner: "example", repo: "one", number: 3, in: agent.id))
    }
}
