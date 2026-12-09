import Foundation
@testable import MusterCore
import Security
import Testing

@Suite("ChatGPT plan")
struct ChatGPTPlanTests {
    @Test func theFirstSignInRegistersAndAReturnVisitReusesTheClient() {
        let redirect = URL(string: "http://127.0.0.1:1455/auth/callback")!
        let first = ChatGPTPlan.authorizationURL(
            redirect: redirect, hostID: "urn:uuid:abc", clientID: nil,
            state: "state", nonce: "nonce", verifier: "verifier"
        )
        let items = query(first)
        #expect(items["client_id"] == ChatGPTPlan.registrationClient)
        #expect(items["agent_name_hint"] == "Muster")
        #expect(items["ext_agent_host_id"] == "urn:uuid:abc")
        #expect(items["redirect_uri"] == redirect.absoluteString)
        #expect(items["resource"] == ChatGPTPlan.resource)
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["id_token_hint"] == nil)

        let again = ChatGPTPlan.authorizationURL(
            redirect: redirect, hostID: "urn:uuid:abc", clientID: "oaiapp_1",
            state: "state", nonce: "nonce", verifier: "verifier",
            idToken: "old", email: "ada@example.com"
        )
        let returning = query(again)
        #expect(returning["client_id"] == "oaiapp_1")
        #expect(returning["agent_name_hint"] == nil)
        #expect(returning["id_token_hint"] == "old")
        #expect(returning["login_hint"] == "ada@example.com")
    }

    @Test func aModelsAnswerGivesThePlanItsIds() {
        let data = Data(#"{"data":[{"id":"gpt-6-luna"},{"id":"gpt-5.6-terra"},{"id":"text-embedding-3-small"},{"id":"whisper-1"}]}"#.utf8)
        #expect(ChatGPTPlan.modelIDs(from: data) == ["gpt-6-luna", "gpt-5.6-terra"])
        let planData = Data(#"{"models":[{"slug":"gpt-plan-new","display_name":"GPT Plan New","visibility":"list"},{"slug":"hidden","visibility":"hide"}]}"#.utf8)
        #expect(ChatGPTPlan.modelIDs(from: planData) == ["gpt-plan-new"])
        #expect(ChatGPTPlan.planModels(from: planData).first?.name == "GPT Plan New")
        #expect(ChatGPTPlan.modelIDs(from: Data("no".utf8)).isEmpty)
    }

    @Test func idTokenDetectsChatGPTPlanTierAndSignInSavesAvailableModels() async throws {
        let key = try RSAKey()
        let box = OpenedPage()
        let fetch: HTTPFetch = { request in
            let url = try #require(request.url)
            if url == ChatGPTPlan.tokenURL {
                let jwt = try key.sign(header: ["alg": "RS256", "kid": "k1"], claims: [
                    "iss": ChatGPTPlan.issuer, "aud": "oaiapp_1", "nonce": box.nonce,
                    "exp": 4_000_000_000, "sub": "user-plus", "email": "plus@example.com",
                    "https://api.openai.com/auth": ["chatgpt_plan_type": "plus"],
                ])
                let json = #"{"access_token":"access","refresh_token":"refresh","id_token":"\#(jwt)","expires_in":3600,"scope":"openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"}"#
                return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if url == ChatGPTPlan.jwksURL {
                return (key.jwks(kid: "k1"), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let models = Data(#"{"models":[{"slug":"gpt-5.4","display_name":"GPT-5.4","visibility":"list"},{"slug":"gpt-5.4-mini","display_name":"GPT-5.4 Mini","visibility":"list"}]}"#.utf8)
            return (models, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let result = try await ChatGPTSignIn(fetch: fetch).run(
            redirect: URL(string: "http://127.0.0.1:1455/auth/callback")!,
            hostID: "urn:uuid:abc", existing: nil, idToken: nil,
            open: { box.url = $0 },
            waitForCallback: {
                URL(string: "http://127.0.0.1:1455/auth/callback?code=abc&state=\(box.state)&client_id=oaiapp_1")!
            }
        )
        #expect(result.link.planTier == .plus)
        #expect(result.link.availableModels?.map(\.id) == ["gpt-5.4", "gpt-5.4-mini"])
        #expect(result.link.availableModels?.first?.name == "GPT-5.4")
    }

    @Test @MainActor func chatGPTPlanModelChoicesAlwaysOfferCatalogAndReflectLiveAvailability() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-chatgpt-choices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel.offline(store: StateStore(fileURL: dir.appendingPathComponent("state.json")), secrets: MemorySecrets.keyed)
        // Even before signing in, ChatGPT plan offers Latest + known plan models instead of an empty list.
        let beforeSignIn = model.modelChoices(for: ChatGPTPlan.providerID)
        #expect(beforeSignIn.first == ChatGPTPlan.latestModel)
        #expect(beforeSignIn.contains("gpt-5.4"))
        #expect(beforeSignIn.contains("gpt-5.4-pro"))
        #expect(model.chatGPTAvailableModelIDs == nil)

        // Once signed in with cached live models, available models lead and Pro-only models remain detectable as locked.
        model.state.chatGPT = ChatGPTLink(
            hostID: "urn:uuid:test", clientID: "oaiapp_1", subject: "user-1", email: "marta@example.com",
            model: "gpt-5.4", planTier: .plus,
            availableModels: [
                ChatGPTPlan.PlanModel(id: "gpt-5.4-live", name: "GPT-5.4 Live"),
                ChatGPTPlan.PlanModel(id: "gpt-5.4-mini", name: "GPT-5.4 Mini"),
            ]
        )
        let afterSignIn = model.modelChoices(for: ChatGPTPlan.providerID)
        #expect(afterSignIn.prefix(3) == [ChatGPTPlan.latestModel, "gpt-5.4-live", "gpt-5.4-mini"])
        #expect(model.chatGPTModelName(for: "gpt-5.4-live") == "GPT-5.4 Live")
        let available = try #require(model.chatGPTAvailableModelIDs)
        #expect(available.contains("gpt-5.4-live"))
        #expect(available.contains(ChatGPTPlan.latestModel))
        #expect(!available.contains("gpt-5.4-pro"))
    }

    @Test func latestPlanModelFollowsTheLiveListAndStaleModelsFallForward() {
        let available = ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6-luna"]
        #expect(ChatGPTPlan.resolveModel(ChatGPTPlan.latestModel, among: available) == "gpt-6.2-sol")
        #expect(ChatGPTPlan.resolveModel("gpt-6-luna", among: available) == "gpt-6-luna")
        #expect(ChatGPTPlan.resolveModel("retired-model", among: available) == "gpt-6.2-sol")
        #expect(ChatGPTPlan.resolveModel(ChatGPTPlan.latestModel, among: []) == nil)
    }

    @Test func aReplyKeepsHistoryOutOfASystemRole() throws {
        let body = try ChatGPTPlan.responsesBody(model: "gpt-test", turns: [
            ChatTurn(role: .system, content: "Be brief."),
            ChatTurn(role: .user, content: "Hello"),
            ChatTurn(role: .assistant, content: "", toolCalls: [ToolCall(id: "1", name: "read_file", arguments: "{}")]),
        ])
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["store"] as? Bool == false)
        #expect(json["stream"] as? Bool == true)
        #expect(json["instructions"] as? String == "Be brief.")
        #expect(json["temperature"] == nil)
        let input = try #require(json["input"] as? [[String: String]])
        #expect(input.map(\.["role"]) == ["user", "assistant"])
        #expect(input.contains { $0["role"] == "system" } == false)
        #expect(input[1]["content"] == "Asked to use read_file.")
    }

    @Test func onlyListedModelsAreOffered() throws {
        let data = Data(#"{"models":[{"slug":"gpt-a","display_name":"A","visibility":"list"},{"slug":"hidden","display_name":"H","visibility":"hide"}]}"#.utf8)
        #expect(ChatGPTPlan.listedModels(from: data).map(\.slug) == ["gpt-a"])
    }

    @Test func aStreamCountsOnlyWhenItCompletes() {
        #expect(ChatGPTEvents.parse(#"data: {"type":"response.output_text.delta","delta":"Hi"}"#) == .text("Hi"))
        #expect(ChatGPTEvents.parse("data: {\"type\":\"response.completed\"}") == .completed)
        #expect(ChatGPTEvents.parse("data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"message\":\"Limited.\"}}}") == .failed("Limited."))
        #expect(ChatGPTEvents.parse("event: response.created") == nil)
    }

    @Test func anIDTokenMustMatchThePublishedKey() throws {
        let key = try RSAKey()
        let nonce = "nonce-1"
        let jwt = try key.sign(header: ["alg": "RS256", "kid": "k1"], claims: [
            "iss": ChatGPTPlan.issuer,
            "aud": "oaiapp_1",
            "nonce": nonce,
            "exp": 2_000_000_000,
            "sub": "user-1",
            "email": "ada@example.com",
        ])
        let claims = try ChatGPTJWT.verify(jwt, jwks: key.jwks(kid: "k1"), nonce: nonce, audience: "oaiapp_1", now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(claims.subject == "user-1")
        #expect(claims.email == "ada@example.com")
        #expect(throws: ChatGPTPlanError.self) {
            try ChatGPTJWT.verify(jwt, jwks: key.jwks(kid: "k1"), nonce: "other", audience: "oaiapp_1", now: Date(timeIntervalSince1970: 1_800_000_000))
        }
    }

    @Test func signInStoresTheAccountTheBrowserApproved() async throws {
        let key = try RSAKey()
        let box = OpenedPage()
        let fetch: HTTPFetch = { request in
            let url = try #require(request.url)
            if url == ChatGPTPlan.tokenURL {
                let nonce = box.nonce
                let jwt = try key.sign(header: ["alg": "RS256", "kid": "k1"], claims: [
                    "iss": ChatGPTPlan.issuer, "aud": "oaiapp_1", "nonce": nonce,
                    "exp": 4_000_000_000, "sub": "user-1", "email": "ada@example.com",
                ])
                let json = #"{"access_token":"access","refresh_token":"refresh","id_token":"\#(jwt)","expires_in":3600,"scope":"openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"}"#
                return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if url == ChatGPTPlan.jwksURL {
                return (key.jwks(kid: "k1"), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let models = Data(#"{"models":[{"slug":"gpt-a","display_name":"A","visibility":"list"}]}"#.utf8)
            return (models, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let result = try await ChatGPTSignIn(fetch: fetch).run(
            redirect: URL(string: "http://127.0.0.1:1455/auth/callback")!,
            hostID: "urn:uuid:abc",
            existing: nil,
            idToken: nil,
            open: { box.url = $0 },
            waitForCallback: {
                let state = box.state
                return URL(string: "http://127.0.0.1:1455/auth/callback?code=abc&state=\(state)&client_id=oaiapp_1")!
            }
        )
        #expect(result.link.email == "ada@example.com")
        #expect(result.link.clientID == "oaiapp_1")
        #expect(result.link.model == "gpt-a")
        #expect(result.link.hostID == "urn:uuid:abc")
        #expect(result.secrets.accessToken == "access")
    }

    @Test func aDroppedConnectionTradesTheCodeAgainAndARefusalSaysWhatToDo() async throws {
        let key = try RSAKey()
        let box = OpenedPage()
        let tries = Locked(0)
        func signIn(_ answer: @escaping @Sendable (Int) throws -> (Data, Int)) async throws -> ChatGPTLink {
            tries.value = 0
            let fetch: HTTPFetch = { request in
                let url = try #require(request.url)
                if url == ChatGPTPlan.tokenURL {
                    tries.value += 1
                    let (data, status) = try answer(tries.value)
                    return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
                }
                if url == ChatGPTPlan.jwksURL {
                    return (key.jwks(kid: "k1"), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                let models = Data(#"{"models":[{"slug":"gpt-a","display_name":"A","visibility":"list"}]}"#.utf8)
                return (models, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return try await ChatGPTSignIn(fetch: fetch).run(
                redirect: URL(string: "http://127.0.0.1:1455/auth/callback")!, hostID: "urn:uuid:abc",
                existing: nil, idToken: nil, open: { box.url = $0 },
                waitForCallback: {
                    URL(string: "http://127.0.0.1:1455/auth/callback?code=abc&state=\(box.state)&client_id=oaiapp_1")!
                }
            ).link
        }
        let tokens: @Sendable () throws -> Data = {
            let jwt = try key.sign(header: ["alg": "RS256", "kid": "k1"], claims: [
                "iss": ChatGPTPlan.issuer, "aud": "oaiapp_1", "nonce": box.nonce,
                "exp": 4_000_000_000, "sub": "user-1", "email": "ada@example.com",
            ])
            return Data(#"{"access_token":"a","refresh_token":"r","id_token":"\#(jwt)","expires_in":3600,"scope":"chatgpt.tokens.use.direct"}"#.utf8)
        }

        // The first try loses the connection; the second goes through.
        let link = try await signIn { attempt in
            if attempt == 1 { throw URLError(.networkConnectionLost) }
            return (try tokens(), 200)
        }
        #expect(link.email == "ada@example.com")
        #expect(tries.value == 2)

        // A code OpenAI will not take says so in words, without trying again.
        await #expect(throws: ChatGPTPlanError.codeRejected) {
            _ = try await signIn { _ in (Data(#"{"error":"invalid_grant"}"#.utf8), 400) }
        }
        #expect(tries.value == 1)
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

private final class OpenedPage: @unchecked Sendable {
    var url: URL?
    var state: String { query("state") }
    var nonce: String { query("nonce") }
    private func query(_ name: String) -> String {
        URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value ?? ""
    }
}

/// An RSA key the tests sign with, and the JWK set that publishes it.
private final class RSAKey: @unchecked Sendable {
    let privateKey: SecKey
    let publicKey: SecKey

    init() throws {
        var error: Unmanaged<CFError>?
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw error!.takeRetainedValue()
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else { throw RSAError() }
        self.privateKey = privateKey
        self.publicKey = publicKey
    }

    func sign(header: [String: String], claims: [String: Any]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let head = try base64(JSONSerialization.data(withJSONObject: header))
        let body = try base64(JSONSerialization.data(withJSONObject: claims))
        let signing = Data("\(head).\(body)".utf8)
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, signing as CFData, &error) as Data? else {
            throw error!.takeRetainedValue()
        }
        return "\(head).\(body).\(base64(signature))"
    }

    func jwks(kid: String) -> Data {
        let (modulus, exponent) = modulusAndExponent(publicKey)
        let json = """
        {"keys":[{"kty":"RSA","kid":"\(kid)","alg":"RS256","n":"\(base64(modulus))","e":"\(base64(exponent))"}]}
        """
        return Data(json.utf8)
    }

    private func modulusAndExponent(_ key: SecKey) -> (Data, Data) {
        let data = SecKeyCopyExternalRepresentation(key, nil)! as Data
        var index = 0
        func length() -> Int {
            let byte = data[index]
            index += 1
            if byte < 128 { return Int(byte) }
            let count = Int(byte & 0x7F)
            var value = 0
            for _ in 0..<count { value = (value << 8) | Int(data[index]); index += 1 }
            return value
        }
        index = 1
        _ = length()
        var integers: [Data] = []
        while index < data.count {
            index += 1
            let count = length()
            var bytes = data.subdata(in: index..<(index + count))
            if bytes.first == 0 { bytes = bytes.dropFirst() }
            integers.append(bytes)
            index += count
        }
        return (integers[0], integers[1])
    }

    private func base64(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private struct RSAError: Error {}
