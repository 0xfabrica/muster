import Foundation
import MusterCore
import Testing

/// A hosted MCP server and its authorization server, answering the way the spec says.
final class FakeAuthServer: @unchecked Sendable {
    let mcp = URL(string: "https://mcp.example.com/mcp")!
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []
    var registrationAvailable = true
    var tokenStatus = 200
    var issued = "at-1"
    /// Like a strict server that refuses fields it does not know (Supabase answers 422).
    var rejectsResource = false
    /// Like a server that registers every client as confidential and then wants its secret.
    var issuesSecret = false

    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        let url = request.url!
        func reply(_ status: Int, _ json: String, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            (Data(json.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        switch (request.httpMethod ?? "GET", url.absoluteString) {
        case ("POST", mcp.absoluteString):
            return reply(401, "{}", headers: [
                "WWW-Authenticate": #"Bearer error="invalid_token", resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource/mcp""#,
            ])
        case ("GET", "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"):
            return reply(200, #"{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://auth.example.com"],"scopes_supported":["read","write"]}"#)
        case ("GET", "https://auth.example.com/.well-known/oauth-authorization-server"):
            let registration = registrationAvailable ? #","registration_endpoint":"https://auth.example.com/register""# : ""
            return reply(200, #"{"issuer":"https://auth.example.com","authorization_endpoint":"https://auth.example.com/authorize","token_endpoint":"https://auth.example.com/token","code_challenge_methods_supported":["S256"]"# + registration + "}")
        case ("POST", "https://auth.example.com/register"):
            return reply(201, issuesSecret ? #"{"client_id":"client-42","client_secret":"shh"}"# : #"{"client_id":"client-42"}"#)
        case ("POST", "https://auth.example.com/token"):
            if issuesSecret, form(of: request)["client_secret"] != "shh" {
                return reply(400, #"{"message":"Required parameter: client_secret"}"#)
            }
            if rejectsResource, form(of: request)["resource"] != nil {
                return reply(422, #"{"message":"Unrecognized key: resource"}"#)
            }
            return reply(tokenStatus, #"{"access_token":"\#(issued)","refresh_token":"rt-1","expires_in":3600,"token_type":"Bearer"}"#)
        default:
            return reply(404, "{}")
        }
    }

    func form(of request: URLRequest) -> [String: String] {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        var components = URLComponents()
        components.percentEncodedQuery = body
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }
}

/// The browser: remembers the page it was sent to and answers like the person approving.
final class FakeBrowser: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: URL?
    var answer: (URLComponents) -> String = { page in
        let state = page.queryItems?.first { $0.name == "state" }?.value ?? ""
        return "code=the-code&state=\(state)"
    }

    var page: URLComponents? { lock.withLock { opened.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) } } }

    func open(_ url: URL) { lock.withLock { opened = url } }

    func callback(redirect: URL) -> URL {
        URL(string: redirect.absoluteString + "?" + answer(page!))!
    }
}

@Suite("Sign-in")
struct OAuthTests {
    static let redirect = URL(string: "http://127.0.0.1:51234/callback")!
    static let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func pkceMatchesTheRFCExample() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let verifier = PKCE.makeVerifier()
        #expect((43...128).contains(verifier.count))
        #expect(verifier.allSatisfy { $0.isLetter || $0.isNumber || "-._~".contains($0) })
        #expect(PKCE.makeVerifier() != verifier)
    }

    @Test func signingInDiscoversRegistersAndTradesTheCodeForTokens() async throws {
        let server = FakeAuthServer()
        let browser = FakeBrowser()
        let tokens = try await OAuthSignIn(server: server.mcp, fetch: server.fetch).run(
            redirect: Self.redirect,
            open: { browser.open($0) },
            waitForCallback: { browser.callback(redirect: Self.redirect) },
            now: Self.now
        )

        #expect(tokens.clientID == "client-42")
        #expect(tokens.accessToken == "at-1")
        #expect(tokens.refreshToken == "rt-1")
        #expect(tokens.expiresAt == Self.now.addingTimeInterval(3600))

        // The page the person saw: our client, PKCE, the server as the resource, its scopes.
        let page = try #require(browser.page)
        let query = Dictionary(uniqueKeysWithValues: (page.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(page.host == "auth.example.com" && page.path == "/authorize")
        #expect(query["client_id"] == "client-42")
        #expect(query["response_type"] == "code")
        #expect(query["redirect_uri"] == Self.redirect.absoluteString)
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["resource"] == "https://mcp.example.com/mcp")
        #expect(query["scope"] == "read write")

        // The exchange proves it holds the verifier behind that challenge.
        let exchange = try #require(server.requests.last { $0.url?.path == "/token" })
        let form = server.form(of: exchange)
        #expect(form["grant_type"] == "authorization_code")
        #expect(form["code"] == "the-code")
        #expect(PKCE.challenge(for: form["code_verifier"] ?? "") == query["code_challenge"])

        // Registered as a public client that may refresh.
        let registration = try #require(server.requests.first { $0.url?.path == "/register" })
        let body = try JSONSerialization.jsonObject(with: registration.httpBody ?? Data()) as? [String: Any]
        #expect(body?["token_endpoint_auth_method"] as? String == "none")
        #expect(body?["redirect_uris"] as? [String] == [Self.redirect.absoluteString])
    }

    @Test func aForeignStateOrADenialStopsTheSignIn() async throws {
        let server = FakeAuthServer()
        let browser = FakeBrowser()
        browser.answer = { _ in "code=the-code&state=someone-else" }
        await #expect(throws: OAuthError.stateMismatch) {
            try await OAuthSignIn(server: server.mcp, fetch: server.fetch).run(
                redirect: Self.redirect, open: { browser.open($0) },
                waitForCallback: { browser.callback(redirect: Self.redirect) }, now: Self.now
            )
        }
        #expect(!server.requests.contains { $0.url?.path == "/token" })

        browser.answer = { _ in "error=access_denied&error_description=User%20said%20no" }
        await #expect(throws: OAuthError.denied("User said no")) {
            try await OAuthSignIn(server: server.mcp, fetch: server.fetch).run(
                redirect: Self.redirect, open: { browser.open($0) },
                waitForCallback: { browser.callback(redirect: Self.redirect) }, now: Self.now
            )
        }
    }

    @Test func aServerWithoutRegistrationSaysSo() async throws {
        let server = FakeAuthServer()
        server.registrationAvailable = false
        await #expect(throws: OAuthError.noRegistration) {
            try await OAuthSignIn(server: server.mcp, fetch: server.fetch).run(
                redirect: Self.redirect, open: { _ in }, waitForCallback: { Self.redirect }, now: Self.now
            )
        }
    }

    @Test func tokensRefreshWithTheRefreshToken() async throws {
        let server = FakeAuthServer()
        server.issued = "at-2"
        let old = OAuthTokens(
            clientID: "client-42", accessToken: "at-1", refreshToken: "rt-1",
            expiresAt: Self.now.addingTimeInterval(30), tokenEndpoint: URL(string: "https://auth.example.com/token")!,
            resource: "https://mcp.example.com/mcp"
        )
        #expect(old.needsRefresh(at: Self.now))
        #expect(!old.needsRefresh(at: Self.now.addingTimeInterval(-3600)))

        let fresh = try await OAuthSignIn.refresh(old, fetch: server.fetch, now: Self.now)
        #expect(fresh.accessToken == "at-2")
        #expect(fresh.refreshToken == "rt-1")
        let form = server.form(of: try #require(server.requests.last))
        #expect(form["grant_type"] == "refresh_token")
        #expect(form["refresh_token"] == "rt-1")
        #expect(form["client_id"] == "client-42")

        server.tokenStatus = 400
        await #expect(throws: OAuthError.self) { try await OAuthSignIn.refresh(old, fetch: server.fetch, now: Self.now) }
    }
}

@Suite("Loopback")
struct LoopbackTests {
    @Test(.needsAMac) func theBrowsersReturnIsCaughtOnceAndAnswered() async throws {
        let receiver = try await LoopbackReceiver.start()
        #expect(receiver.redirect.host == "127.0.0.1")
        #expect(receiver.redirect.path == "/callback")

        async let caught = receiver.waitForCallback(timeout: 5)
        var url = URLComponents(url: receiver.redirect, resolvingAgainstBaseURL: false)!
        url.query = "code=abc&state=xyz"
        let (data, response) = try await URLSession.shared.data(from: url.url!)
        let callback = try await caught

        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("Muster"))
        #expect(callback.query == "code=abc&state=xyz")
    }

    @Test(.needsAMac) func nobodyComingBackTimesOut() async throws {
        let receiver = try await LoopbackReceiver.start()
        await #expect(throws: OAuthError.timedOut) { try await receiver.waitForCallback(timeout: 0.3) }
    }
}

@MainActor
@Suite("Signed-in connectors", .serialized)
struct SignedInConnectorTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// The person in the browser: approves and is sent back to Muster's loopback address.
    static let approve: @Sendable (URL) -> Void = { page in
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        guard var back = query["redirect_uri"].flatMap({ URLComponents(string: $0) }) else { return }
        back.query = "code=the-code&state=\(query["state"] ?? "")"
        Task { _ = try? await URLSession.shared.data(from: back.url!) }
    }

    @Test(.needsAMac) func connectingStoresTokensInTheKeychainAndSendsThemAsBearer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeAuthServer()
        let secrets = MemorySecrets()
        let now = Locked(OAuthTests.now)
        let seen = Locked<[[String: String]]>([])
        var state = AppState.initial()
        let stripe = Connector(name: "Stripe", symbol: "creditcard", transport: .http(url: server.mcp), signIn: true)
        state.connectors = [stripe]
        try store.save(state)
        let model = AppModel.offline(
            store: store, secrets: secrets,
            clock: { now.value },
            makeConnectorClient: { _, values in
                seen.value.append(values)
                return FakeMCPClient(tools: [MCPTool(name: "list_customers")])
            },
            oauthFetch: server.fetch
        )

        // Not connected yet: nothing starts, and the problem says what to do.
        #expect(!model.isSignedIn(stripe.id))
        #expect(await model.testConnector(stripe.id)?.contains("Connect") == true)
        #expect(seen.value.isEmpty)

        #expect(await model.signIn(stripe.id, open: Self.approve) == nil)
        #expect(model.isSignedIn(stripe.id))
        #expect(await model.testConnector(stripe.id) == nil)
        #expect(seen.value.last?[Connector.accessTokenValue] == "at-1")
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!raw.contains("at-1") && !raw.contains("rt-1"))

        // Two hours later the token has expired: the next start refreshes it first.
        now.value = OAuthTests.now.addingTimeInterval(7200)
        server.issued = "at-2"
        model.stopConnector(stripe.id)
        #expect(await model.testConnector(stripe.id) == nil)
        #expect(seen.value.last?[Connector.accessTokenValue] == "at-2")

        // Disconnecting forgets the tokens; so does removing the connector.
        model.signOut(stripe.id)
        #expect(!model.isSignedIn(stripe.id))
        #expect(await model.signIn(stripe.id, open: Self.approve) == nil)
        model.deleteConnector(stripe.id)
        #expect(secrets.values.keys.allSatisfy { !$0.contains(stripe.id.uuidString) })
    }

    @Test(.needsAMac) func aDeniedSignInLeavesTheConnectorDisconnected() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeAuthServer()
        var state = AppState.initial()
        let linear = Connector(name: "Linear", symbol: "checklist", transport: .http(url: server.mcp), signIn: true)
        state.connectors = [linear]
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets(), oauthFetch: server.fetch)

        let problem = await model.signIn(linear.id) { page in
            let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            guard var back = query["redirect_uri"].flatMap({ URLComponents(string: $0) }) else { return }
            back.query = "error=access_denied"
            Task { _ = try? await URLSession.shared.data(from: back.url!) }
        }
        #expect(problem?.contains("declined") == true)
        #expect(!model.isSignedIn(linear.id))
    }
}

@Suite("Sign-in with strict servers")
struct StrictOAuthTests {
    @Test func aServerThatRefusesTheResourceGetsTheCodeWithoutIt() async throws {
        let server = FakeAuthServer()
        server.rejectsResource = true
        let browser = FakeBrowser()
        let redirect = URL(string: "http://127.0.0.1:51234/callback")!
        let tokens = try await OAuthSignIn(server: server.mcp, fetch: server.fetch).run(
            redirect: redirect, open: { browser.open($0) }, waitForCallback: { browser.callback(redirect: redirect) }
        )
        #expect(tokens.accessToken == "at-1")
        // The retry left the resource out, and so do the refreshes that follow.
        let last = try #require(server.requests.last { $0.url?.path == "/token" })
        #expect(server.form(of: last)["resource"] == nil)
        #expect(tokens.sendsResource == false)
    }

    @Test func theServersOwnWordsReachThePerson() async throws {
        let server = FakeAuthServer()
        server.tokenStatus = 500
        let browser = FakeBrowser()
        let redirect = URL(string: "http://127.0.0.1:51234/callback")!
        do {
            _ = try await OAuthSignIn(server: server.mcp, fetch: server.fetch).run(
                redirect: redirect, open: { browser.open($0) }, waitForCallback: { browser.callback(redirect: redirect) }
            )
            Issue.record("expected a failure")
        } catch {
            #expect(error.localizedDescription.contains("500"))
        }
    }
}

@Suite("Sign-in with a confidential client")
struct ConfidentialClientTests {
    @Test func theSecretFromRegistrationGoesWithTheCodeAndEveryRefresh() async throws {
        let server = FakeAuthServer()
        server.issuesSecret = true
        server.rejectsResource = true
        let browser = FakeBrowser()
        let redirect = URL(string: "http://127.0.0.1:51234/callback")!
        let tokens = try await OAuthSignIn(server: server.mcp, fetch: server.fetch).run(
            redirect: redirect, open: { browser.open($0) }, waitForCallback: { browser.callback(redirect: redirect) }
        )
        #expect(tokens.clientSecret == "shh")
        let renewed = try await OAuthSignIn.refresh(tokens, fetch: server.fetch)
        #expect(renewed.accessToken == "at-1")
        let last = try #require(server.requests.last { $0.url?.path == "/token" })
        #expect(server.form(of: last)["client_secret"] == "shh")
    }
}
