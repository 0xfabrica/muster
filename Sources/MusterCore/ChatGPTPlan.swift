import Foundation
#if os(macOS)
import CryptoKit
import Security
#endif

/// A teammate on the person's own ChatGPT plan, through Sign in with ChatGPT.
/// Documented at developers.openai.com/siwc/token-sharing-open-source. Tokens never sit in state.json.
public enum ChatGPTPlan {
    public static let providerID = UUID(uuidString: "C4A7F1E0-6B2D-4E8A-9C31-0A5D7E2B8F14")!
    public static let providerName = "ChatGPT plan"
    public static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    public static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    public static let jwksURL = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    public static let responsesURL = URL(string: "https://api.openai.com/v1/responses")!
    public static let modelsURL = URL(string: "https://api.openai.com/v1/models")!
    public static let issuer = "https://auth.openai.com"
    public static let resource = "https://api.openai.com/v1"
    public static let registrationClient = "dynamic_agent_client"
    /// Resolved from the account's current model catalog before every ChatGPT plan request.
    public static let latestModel = "chatgpt/latest"
    public static let callbackPath = "/auth/callback"
    public static let agentName = "Muster"
    public static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    public static let planScope = "chatgpt.tokens.use.direct"
    public static let secretKey = "chatgpt-plan"

    public static func preset() -> ProviderConfig {
        ProviderConfig(
            id: providerID, name: providerName, baseURL: responsesURL.deletingLastPathComponent(),
            defaultModel: latestModel, requiresKey: false
        )
    }

    /// The browser page. A first sign-in registers; a later one reuses the issued client id.
    public static func authorizationURL(
        redirect: URL, hostID: String, clientID: String?, state: String, nonce: String, verifier: String,
        idToken: String? = nil, email: String? = nil
    ) -> URL {
        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID ?? registrationClient),
            URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "resource", value: resource),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "ext_agent_host_id", value: hostID),
        ]
        if clientID == nil {
            items.append(URLQueryItem(name: "agent_name_hint", value: agentName))
        } else {
            if let idToken, !idToken.isEmpty { items.append(URLQueryItem(name: "id_token_hint", value: idToken)) }
            if let email, !email.isEmpty { items.append(URLQueryItem(name: "login_hint", value: email)) }
        }
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        return components.url!
    }

    public static func codeForm(code: String, redirect: URL, clientID: String, verifier: String) -> [String: String] {
        [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirect.absoluteString,
            "client_id": clientID,
            "code_verifier": verifier,
            "resource": resource,
        ]
    }

    public static func refreshForm(clientID: String, refreshToken: String) -> [String: String] {
        [
            "grant_type": "refresh_token",
            "client_id": clientID,
            "refresh_token": refreshToken,
            "resource": resource,
        ]
    }

    /// The plan's five-hour and weekly use, from the headers its responses carry: the share used of
    /// each window, and when the shorter one resets. Nil when they are not there.
    public static func planUsage(from response: HTTPURLResponse) -> (used: Double, resetsAt: Date?, weekly: Double?, weeklyResetsAt: Date?)? {
        func number(_ name: String) -> Double? {
            (response.value(forHTTPHeaderField: name)).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        guard let primary = number("x-codex-primary-used-percent") else { return nil }
        let resets = number("x-codex-primary-reset-at").map { Date(timeIntervalSince1970: $0) }
        return (
            primary / 100, resets, number("x-codex-secondary-used-percent").map { $0 / 100 },
            number("x-codex-secondary-reset-at").map { Date(timeIntervalSince1970: $0) }
        )
    }

    /// Subscription tiers OpenAI reports in the ChatGPT ID token (`chatgpt_plan_type`).
    public enum PlanTier: String, Codable, Equatable, Sendable, CaseIterable {
        case free
        case go
        case plus
        case pro
        case team
        case enterprise
        case edu

        public var title: String {
            switch self {
            case .free: "Free"
            case .go: "Go"
            case .plus: "Plus"
            case .pro: "Pro"
            case .team: "Business"
            case .enterprise: "Enterprise"
            case .edu: "Edu"
            }
        }

        public init?(claim raw: String) {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch clean {
            case "free": self = .free
            case "go": self = .go
            case "plus": self = .plus
            case "pro": self = .pro
            case "team", "business": self = .team
            case "enterprise": self = .enterprise
            case "edu", "education": self = .edu
            default: return nil
            }
        }
    }

    /// One model on a ChatGPT plan: the slug sent to `/v1/responses`, the human name, and optional
    /// minimum subscription tier for reference before live detection runs.
    public struct PlanModel: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var minTier: PlanTier?

        public init(id: String, name: String, minTier: PlanTier? = nil) {
            self.id = id
            self.name = name
            self.minTier = minTier
        }
    }

    /// Known ChatGPT plan models, newest first. When signed in, Muster queries OpenAI's `/v1/models`
    /// endpoint to detect the exact models unlocked on the person's subscription and marks anything
    /// outside their plan as locked. Before sign-in (or offline), this catalog stays browsable with
    /// each model's tier.
    public static let knownModels: [PlanModel] = [
        PlanModel(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", minTier: .plus),
        PlanModel(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", minTier: .plus),
        PlanModel(id: "gpt-6.2-astra", name: "GPT-6.2 Astra", minTier: .pro),
        PlanModel(id: "gpt-5.4", name: "GPT-5.4", minTier: .plus),
        PlanModel(id: "gpt-5.4-mini", name: "GPT-5.4 Mini", minTier: .free),
        PlanModel(id: "gpt-5.4-nano", name: "GPT-5.4 Nano", minTier: .free),
        PlanModel(id: "gpt-5.4-pro", name: "GPT-5.4 Pro", minTier: .pro),
        PlanModel(id: "gpt-5.3-codex", name: "GPT-5.3 Codex", minTier: .plus),
        PlanModel(id: "gpt-5.2", name: "GPT-5.2", minTier: .plus),
        PlanModel(id: "gpt-5.2-pro", name: "GPT-5.2 Pro", minTier: .pro),
        PlanModel(id: "gpt-5.1", name: "GPT-5.1", minTier: .plus),
        PlanModel(id: "gpt-5", name: "GPT-5", minTier: .free),
        PlanModel(id: "gpt-5-mini", name: "GPT-5 Mini", minTier: .free),
        PlanModel(id: "gpt-5-pro", name: "GPT-5 Pro", minTier: .pro),
        PlanModel(id: "o3", name: "o3", minTier: .plus),
        PlanModel(id: "o3-pro", name: "o3 Pro", minTier: .pro),
        PlanModel(id: "o4-mini", name: "o4-mini", minTier: .free),
        PlanModel(id: "gpt-4.1", name: "GPT-4.1", minTier: .plus),
        PlanModel(id: "gpt-4o", name: "GPT-4o", minTier: .free),
    ]

    public static func knownModel(for id: String) -> PlanModel? {
        knownModels.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    public static func knownModelName(for id: String) -> String? {
        knownModel(for: id)?.name
    }

    /// Non-chat endpoints returned in OpenAI's `/v1/models` `data` array that cannot run `/v1/responses`.
    private static let nonChatPrefixes = [
        "text-embedding", "whisper", "tts-", "dall-e", "omni-moderation", "text-moderation",
        "babbage", "davinci", "sora", "gpt-image", "chatgpt-image", "gpt-realtime", "gpt-audio",
        "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-mini-tts", "gpt-4o-realtime",
        "gpt-4o-audio", "computer-use",
    ]

    private static func isChatModelID(_ id: String) -> Bool {
        let lower = id.lowercased()
        guard !lower.isEmpty else { return false }
        return !nonChatPrefixes.contains { lower.hasPrefix($0) || lower.contains("-embedding-") }
    }

    /// The ids in a `/models` answer.
    public static func modelIDs(from data: Data) -> [String] {
        planModels(from: data).map(\.id)
    }

    /// Full `(id, display_name)` entries parsed from OpenAI's `/v1/models` response.
    /// Supports both the ChatGPT plan `{"models":[...]}` shape and standard `{"data":[...]}`.
    public static func planModels(from data: Data) -> [PlanModel] {
        let listed = listedModels(from: data)
        if !listed.isEmpty {
            return listed.map { PlanModel(id: $0.slug, name: $0.name, minTier: knownModel(for: $0.slug)?.minTier) }
        }
        struct List: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        let ids = (try? JSONDecoder().decode(List.self, from: data))?.data
            .map(\.id)
            .filter(isChatModelID) ?? []
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.map { id in
            let known = knownModel(for: id)
            return PlanModel(id: id, name: known?.name ?? id, minTier: known?.minTier)
        }
    }

    /// Keeps an explicit model while the plan still offers it, and moves a stale or automatic
    /// selection to the first model the signed-in plan currently exposes.
    public static func resolveModel(_ requested: String, among available: [String]) -> String? {
        guard let newest = available.first else { return requested == latestModel ? nil : requested }
        return requested == latestModel || !available.contains(requested) ? newest : requested
    }

    /// `store` stays false and `stream` stays true. System text becomes instructions;
    /// a system role inside `input` is rejected on this route. When `tools` are offered,
    /// function calls and tool outputs use the Responses API's native `function_call` and
    /// `function_call_output` items so ChatGPT plan teammates run Muster's full harness.
    public static func responsesBody(
        model: String, turns: [ChatTurn], tools: [ToolSpec] = [], effort: ReasoningEffort = .automatic
    ) throws -> Data {
        let instructions = turns.filter { $0.role == .system }.compactMap(\.content).filter { !$0.isEmpty }
        let nativeTools = !tools.isEmpty
        var input: [InputItem] = []
        for turn in turns {
            if turn.role == .system { continue }
            if nativeTools {
                if turn.role == .tool {
                    input.append(.functionCallOutput(callID: turn.toolCallID ?? "", output: turn.content ?? ""))
                    continue
                }
                if turn.role == .assistant, !turn.toolCalls.isEmpty {
                    if let text = turn.content, !text.isEmpty {
                        input.append(.message(role: "assistant", content: text, images: []))
                    }
                    for call in turn.toolCalls {
                        input.append(.functionCall(callID: call.id, name: call.name, arguments: call.arguments))
                    }
                    continue
                }
            }
            let text: String
            if turn.role == .tool {
                text = "Tool result: \(turn.content ?? "")"
            } else if !turn.toolCalls.isEmpty, (turn.content ?? "").isEmpty {
                text = "Asked to use " + turn.toolCalls.map(\.name).joined(separator: ", ") + "."
            } else {
                text = turn.content ?? ""
            }
            guard !text.isEmpty || !turn.images.isEmpty else { continue }
            let role = turn.role == .assistant ? "assistant" : "user"
            input.append(.message(role: role, content: text, images: role == "user" ? turn.images.map(\.dataURL) : []))
        }
        let wireTools = tools.map {
            WireTool(name: $0.name, description: $0.description, parameters: $0.parameters)
        }
        let body = RequestBody(
            model: model,
            instructions: instructions.isEmpty ? nil : instructions.joined(separator: "\n\n"),
            input: input,
            tools: wireTools.isEmpty ? nil : wireTools,
            reasoning: effort == .automatic ? nil : RequestBody.Reasoning(effort: effort.rawValue)
        )
        return try JSONEncoder.request.encode(body)
    }

    struct WireTool: Encodable {
        let type = "function"
        let name: String
        let description: String
        let parameters: JSONValue
    }

    struct RequestBody: Encodable {
        struct Reasoning: Encodable { let effort: String }

        var model: String
        var instructions: String?
        var input: [InputItem]
        var tools: [WireTool]?
        var reasoning: Reasoning?
        var store = false
        var stream = true

        enum CodingKeys: String, CodingKey { case model, instructions, input, tools, reasoning, store, stream }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(model, forKey: .model)
            try container.encodeIfPresent(instructions, forKey: .instructions)
            try container.encode(input, forKey: .input)
            try container.encodeIfPresent(tools, forKey: .tools)
            try container.encodeIfPresent(reasoning, forKey: .reasoning)
            try container.encode(store, forKey: .store)
            try container.encode(stream, forKey: .stream)
        }
    }

    /// One entry in Responses API `input`: a user/assistant message, a function call, or its output.
    enum InputItem: Encodable {
        case message(role: String, content: String, images: [String])
        case functionCall(callID: String, name: String, arguments: String)
        case functionCallOutput(callID: String, output: String)

        enum CodingKeys: String, CodingKey { case type, role, content, call_id, name, arguments, output }

        struct Part: Encodable {
            let type: String
            var text: String?
            var image_url: String?
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .message(role, content, images):
                try container.encode(role, forKey: .role)
                if images.isEmpty {
                    try container.encode(content, forKey: .content)
                } else {
                    var parts = content.isEmpty ? [] : [Part(type: "input_text", text: content)]
                    parts += images.map { Part(type: "input_image", image_url: $0) }
                    try container.encode(parts, forKey: .content)
                }
            case let .functionCall(callID, name, arguments):
                try container.encode("function_call", forKey: .type)
                try container.encode(callID, forKey: .call_id)
                try container.encode(name, forKey: .name)
                try container.encode(arguments, forKey: .arguments)
            case let .functionCallOutput(callID, output):
                try container.encode("function_call_output", forKey: .type)
                try container.encode(callID, forKey: .call_id)
                try container.encode(output, forKey: .output)
            }
        }
    }

    /// One listed model. The server's order is the order shown.
    public static func listedModels(from data: Data) -> [(slug: String, name: String)] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]]
        else { return [] }
        return models.compactMap { model in
            if let visibility = model["visibility"] as? String, visibility != "list" {
                return nil
            }
            guard let slug = model["slug"] as? String, !slug.isEmpty else { return nil }
            let name = (model["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? knownModelName(for: slug)
                ?? slug
            return (slug, name)
        }
    }
}

/// What stays in the state file. The tokens themselves stay in the Keychain.
public struct ChatGPTLink: Codable, Equatable, Sendable {
    public var hostID: String
    public var clientID: String?
    public var subject: String?
    public var email: String?
    /// A model slug the signed-in account listed.
    public var model: String?
    /// Subscription tier detected from the ID token (`plus`, `pro`, `team`, etc.), when present.
    public var planTier: ChatGPTPlan.PlanTier?
    /// Last live model catalog returned for this signed-in account.
    public var availableModels: [ChatGPTPlan.PlanModel]?

    public init(
        hostID: String,
        clientID: String? = nil,
        subject: String? = nil,
        email: String? = nil,
        model: String? = nil,
        planTier: ChatGPTPlan.PlanTier? = nil,
        availableModels: [ChatGPTPlan.PlanModel]? = nil
    ) {
        self.hostID = hostID
        self.clientID = clientID
        self.subject = subject
        self.email = email
        self.model = model
        self.planTier = planTier
        self.availableModels = availableModels
    }

    private enum CodingKeys: String, CodingKey {
        case hostID, clientID, subject, email, model, planTier, availableModels
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostID = try container.decode(String.self, forKey: .hostID)
        clientID = try container.decodeIfPresent(String.self, forKey: .clientID)
        subject = try container.decodeIfPresent(String.self, forKey: .subject)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        planTier = try container.decodeIfPresent(ChatGPTPlan.PlanTier.self, forKey: .planTier)
        availableModels = try container.decodeIfPresent([ChatGPTPlan.PlanModel].self, forKey: .availableModels)
    }

    public var isSignedIn: Bool { clientID != nil && subject != nil }

    public static func newHostID() -> String { "urn:uuid:\(UUID().uuidString.lowercased())" }
}

public struct ChatGPTSecrets: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var idToken: String
    public var expiresAt: Date
    public var scopes: [String]
}

public enum ChatGPTPlanError: Error, Equatable, LocalizedError {
    case stateMismatch
    case denied(String)
    case noClient
    case planNotGranted
    case identity(String)
    case noModel
    case notSignedIn
    /// OpenAI turned the sign-in's one-time code down: used already, expired, or from an older tab.
    case codeRejected

    public var errorDescription: String? {
        switch self {
        case .codeRejected: "OpenAI did not take this sign-in's code: it was used already or expired. Close older sign-in tabs, press Sign in again and finish in the new one."
        case .stateMismatch: "The sign-in came back for a different attempt."
        case let .denied(reason): reason
        case .noClient: "Sign-in did not finish registering Muster."
        case .planNotGranted: "ChatGPT plan use was not allowed. Sign in again and allow it."
        case let .identity(reason): "The sign-in could not be checked: \(reason)"
        case .noModel: "That ChatGPT account listed no model."
        case .notSignedIn: "Sign in to your ChatGPT plan in Settings."
        }
    }
}

/// Browser sign-in for one ChatGPT account on this Mac.
public struct ChatGPTSignIn: Sendable {
    let fetch: HTTPFetch

    public init(fetch: @escaping HTTPFetch) { self.fetch = fetch }

    public func run(
        redirect: URL, hostID: String, existing: ChatGPTLink?, idToken: String?,
        open: @Sendable (URL) async -> Void,
        waitForCallback: @Sendable () async throws -> URL,
        now: Date = .now
    ) async throws -> (link: ChatGPTLink, secrets: ChatGPTSecrets) {
        let verifier = PKCE.makeVerifier()
        let state = PKCE.makeVerifier()
        let nonce = PKCE.makeVerifier()
        let page = ChatGPTPlan.authorizationURL(
            redirect: redirect, hostID: hostID, clientID: existing?.clientID, state: state, nonce: nonce,
            verifier: verifier, idToken: idToken, email: existing?.email
        )
        await open(page)
        let callback = try await waitForCallback()
        let answer = Dictionary(
            (URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        guard answer["state"] == state else { throw ChatGPTPlanError.stateMismatch }
        if let error = answer["error"], !error.isEmpty {
            throw ChatGPTPlanError.denied(answer["error_description"].flatMap { $0.isEmpty ? nil : $0 } ?? error)
        }
        guard let code = answer["code"], !code.isEmpty else { throw OAuthError.badResponse("no code") }
        let issued = answer["client_id"].flatMap { $0.isEmpty ? nil : $0 }
        let clientID: String
        if let existing = existing?.clientID {
            if let issued, issued != existing { throw ChatGPTPlanError.noClient }
            clientID = existing
        } else {
            guard let issued, issued != ChatGPTPlan.registrationClient else { throw ChatGPTPlanError.noClient }
            clientID = issued
        }

        let form = ChatGPTPlan.codeForm(code: code, redirect: redirect, clientID: clientID, verifier: verifier)
        let tokenJSON: [String: Any]
        do {
            tokenJSON = try await Self.post(ChatGPTPlan.tokenURL, form, fetch: fetch)
        } catch is URLError {
            // The connection dropped: if the request never reached OpenAI, the code is still good.
            tokenJSON = try await Self.exchangeAgain(form, fetch: fetch)
        } catch let OAuthError.badResponse(reason) where reason.contains("invalid_grant") {
            throw ChatGPTPlanError.codeRejected
        }
        let secrets = try Self.secrets(from: tokenJSON, now: now)
        let claims = try ChatGPTJWT.verify(
            secrets.idToken, jwks: try await jwks(), nonce: nonce, audience: clientID, now: now
        )
        guard secrets.scopes.contains(ChatGPTPlan.planScope) else { throw ChatGPTPlanError.planNotGranted }
        if let subject = existing?.subject, subject != claims.subject { throw ChatGPTPlanError.identity("a different account came back") }

        let modelsData = try await Self.get(ChatGPTPlan.modelsURL, bearer: secrets.accessToken, fetch: fetch)
        let planModels = ChatGPTPlan.planModels(from: modelsData)
        guard let model = planModels.first?.id else { throw ChatGPTPlanError.noModel }
        let link = ChatGPTLink(
            hostID: hostID,
            clientID: clientID,
            subject: claims.subject,
            email: claims.email,
            model: model,
            planTier: claims.planTier,
            availableModels: planModels
        )
        return (link, secrets)
    }

    /// The second and last try at trading the code, after a dropped connection.
    private static func exchangeAgain(_ form: [String: String], fetch: HTTPFetch) async throws -> [String: Any] {
        do {
            return try await post(ChatGPTPlan.tokenURL, form, fetch: fetch)
        } catch let OAuthError.badResponse(reason) where reason.contains("invalid_grant") {
            throw ChatGPTPlanError.codeRejected
        }
    }

    /// A new access token, keeping the refresh token, id token and scopes when the server omits them.
    public func refresh(_ secrets: ChatGPTSecrets, clientID: String, now: Date = .now) async throws -> ChatGPTSecrets {
        let json = try await Self.post(
            ChatGPTPlan.tokenURL, ChatGPTPlan.refreshForm(clientID: clientID, refreshToken: secrets.refreshToken), fetch: fetch
        )
        return try Self.secrets(from: json, now: now, previous: secrets)
    }

    private func jwks() async throws -> Data {
        try await Self.get(ChatGPTPlan.jwksURL, bearer: nil, fetch: fetch)
    }

    static func secrets(from json: [String: Any], now: Date, previous: ChatGPTSecrets? = nil) throws -> ChatGPTSecrets {
        guard let access = json["access_token"] as? String, !access.isEmpty else {
            throw OAuthError.badResponse("the token response was incomplete")
        }
        let idToken = (json["id_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? previous?.idToken ?? ""
        guard !idToken.isEmpty else {
            throw OAuthError.badResponse("the token response was incomplete")
        }
        let parsedScopes = (json["scope"] as? String)?.split(separator: " ").map(String.init) ?? []
        let scopes = parsedScopes.isEmpty ? (previous?.scopes ?? []) : parsedScopes
        let refresh = (json["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? previous?.refreshToken ?? ""
        let lifetime = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        return ChatGPTSecrets(
            accessToken: access,
            refreshToken: refresh,
            idToken: idToken,
            expiresAt: now.addingTimeInterval(lifetime),
            scopes: scopes
        )
    }

    static func post(_ url: URL, _ form: [String: String], fetch: HTTPFetch) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await fetch(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(response.statusCode) else {
            let reason = json["error_description"] as? String ?? json["error"] as? String ?? "status \(response.statusCode)"
            throw OAuthError.badResponse(reason)
        }
        return json
    }

    static func get(_ url: URL, bearer: String?, fetch: HTTPFetch) async throws -> Data {
        var request = URLRequest(url: url)
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await fetch(request)
        guard (200..<300).contains(response.statusCode) else {
            throw OAuthError.badResponse("status \(response.statusCode)")
        }
        return data
    }
}

/// Checks an ID token against OpenAI's published keys: issuer, audience, expiry, nonce and signature.
public enum ChatGPTJWT {
    public struct Claims: Equatable, Sendable {
        public var subject: String
        public var email: String?
        public var planTier: ChatGPTPlan.PlanTier?
    }

    public static func verify(_ jwt: String, jwks: Data, nonce: String, audience: String, now: Date) throws -> Claims {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { throw ChatGPTPlanError.identity("the token was not a signed token") }
        guard let header = json(parts[0]), let payload = json(parts[1]) else {
            throw ChatGPTPlanError.identity("the token could not be read")
        }
        guard header["alg"] as? String == "RS256" else { throw ChatGPTPlanError.identity("an unexpected signature") }
        guard payload["iss"] as? String == ChatGPTPlan.issuer else { throw ChatGPTPlanError.identity("an unexpected issuer") }
        guard audienceMatches(payload["aud"], audience) else { throw ChatGPTPlanError.identity("it was issued to someone else") }
        guard payload["nonce"] as? String == nonce else { throw ChatGPTPlanError.identity("it does not match this sign-in") }
        guard let exp = seconds(payload["exp"]), Date(timeIntervalSince1970: exp) > now else {
            throw ChatGPTPlanError.identity("it has expired")
        }
        guard let subject = payload["sub"] as? String, !subject.isEmpty else {
            throw ChatGPTPlanError.identity("it names no account")
        }
        #if os(macOS)
        let key = try publicKey(header: header, jwks: jwks)
        let signing = Data((parts[0] + "." + parts[1]).utf8)
        let signature = try base64URL(String(parts[2]))
        var error: Unmanaged<CFError>?
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signing as CFData, signature as CFData, &error) else {
            throw ChatGPTPlanError.identity("the signature does not match")
        }
        let authClaim = payload["https://api.openai.com/auth"] as? [String: Any]
        let rawPlan = (authClaim?["chatgpt_plan_type"] as? String) ?? (payload["chatgpt_plan_type"] as? String)
        let planTier = rawPlan.flatMap(ChatGPTPlan.PlanTier.init(claim:))
        return Claims(subject: subject, email: payload["email"] as? String, planTier: planTier)
        #else
        // Nobody signs in here: a server has its own key. A token it cannot check is not believed.
        throw ChatGPTPlanError.identity("signing in needs a Mac")
        #endif
    }

    private static func audienceMatches(_ value: Any?, _ audience: String) -> Bool {
        if let one = value as? String { return one == audience }
        if let many = value as? [String] { return many.contains(audience) }
        return false
    }

    private static func seconds(_ value: Any?) -> TimeInterval? {
        if let number = value as? TimeInterval { return number }
        if let number = value as? Int { return TimeInterval(number) }
        return nil
    }

    private static func json(_ part: Substring) -> [String: Any]? {
        guard let data = try? base64URL(String(part)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

#if os(macOS)
    private static func publicKey(header: [String: Any], jwks: Data) throws -> SecKey {
        guard let kid = header["kid"] as? String,
              let json = try? JSONSerialization.jsonObject(with: jwks) as? [String: Any],
              let keys = json["keys"] as? [[String: Any]],
              let jwk = keys.first(where: { ($0["kid"] as? String) == kid }),
              let modulus = jwk["n"] as? String, let exponent = jwk["e"] as? String,
              let n = try? base64URL(modulus), let e = try? base64URL(exponent)
        else { throw ChatGPTPlanError.identity("no matching key was published") }
        let der = pkcs1(modulus: n, exponent: e)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            throw ChatGPTPlanError.identity("the published key could not be used")
        }
        return key
    }
#endif

    /// PKCS#1 RSAPublicKey, which is what SecKeyCreateWithData expects for an RSA public key.
    static func pkcs1(modulus: Data, exponent: Data) -> Data {
        let body = derInteger(modulus) + derInteger(exponent)
        return derSequence(body)
    }

    private static func derInteger(_ bytes: Data) -> Data {
        var value = bytes
        if let first = value.first, first >= 0x80 { value = Data([0x00]) + value }
        return Data([0x02]) + derLength(value.count) + value
    }

    private static func derSequence(_ body: Data) -> Data {
        Data([0x30]) + derLength(body.count) + body
    }

    private static func derLength(_ count: Int) -> Data {
        if count < 128 { return Data([UInt8(count)]) }
        var rest = [UInt8]()
        var left = count
        while left > 0 {
            rest.insert(UInt8(left & 0xFF), at: 0)
            left >>= 8
        }
        return Data([0x80 | UInt8(rest.count)]) + Data(rest)
    }

    static func base64URL(_ text: String) throws -> Data {
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded.append("=") }
        guard let data = Data(base64Encoded: padded) else { throw ChatGPTPlanError.identity("the token was not encoded") }
        return data
    }
}

/// Streams one reply from POST /v1/responses. A reply counts only after `response.completed`.
public struct ChatGPTPlanProvider: ChatProvider {
    let accessToken: @Sendable () async throws -> String
    let session: URLSession
    let endpoint: URL
    let modelsEndpoint: URL
    private let modelCache = ModelCache()

    /// Caches the plan's visible model catalog briefly so multi-step tool loops do not pay
    /// an extra `/v1/models` roundtrip before every single step.
    private final class ModelCache: @unchecked Sendable {
        private let lock = NSLock()
        private var models: [String] = []
        private var fetchedAt: Date?
        static let ttl: TimeInterval = 300

        func get(now: Date = .now) -> [String]? {
            lock.withLock {
                guard let fetchedAt, now.timeIntervalSince(fetchedAt) < Self.ttl, !models.isEmpty else { return nil }
                return models
            }
        }

        func set(_ models: [String], now: Date = .now) {
            lock.withLock {
                self.models = models
                self.fetchedAt = models.isEmpty ? nil : now
            }
        }

        func clear() {
            lock.withLock {
                models = []
                fetchedAt = nil
            }
        }
    }

    public init(
        accessToken: @escaping @Sendable () async throws -> String,
        session: URLSession = .shared,
        endpoint: URL = ChatGPTPlan.responsesURL,
        modelsEndpoint: URL = ChatGPTPlan.modelsURL
    ) {
        self.accessToken = accessToken
        self.session = session
        self.endpoint = endpoint
        self.modelsEndpoint = modelsEndpoint
    }

    /// The models this plan can use, from the same sign-in responses use. Empty when the plan
    /// cannot list them; the picker then keeps Muster's names and the chat explains a refusal.
    public func models() async throws -> [String] {
        try await listedModels().map(\.id)
    }

    /// Full `(id, display_name)` entries from `/v1/models` for the signed-in ChatGPT plan.
    public func listedModels() async throws -> [ChatGPTPlan.PlanModel] {
        let token = try await accessToken()
        var request = URLRequest(url: modelsEndpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request) else { return [] }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }
        let listed = ChatGPTPlan.planModels(from: data)
        modelCache.set(listed.map(\.id))
        return listed
    }

    private func modelIDs(accessToken: String, bypassCache: Bool = false) async -> [String] {
        if !bypassCache, let cached = modelCache.get() { return cached }
        var request = URLRequest(url: modelsEndpoint)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request) else { return [] }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }
        let listed = ChatGPTPlan.modelIDs(from: data)
        modelCache.set(listed)
        return listed
    }

    public func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        stream(model: model, turns: turns, tools: tools, effort: .automatic)
    }

    public func stream(model: String, turns: [ChatTurn], tools: [ToolSpec], effort: ReasoningEffort) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await send(model: model, turns: turns, tools: tools, effort: effort) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch let error as ProviderError where effort != .automatic && Self.refusesReasoningOption(error) {
                    do {
                        try await send(model: model, turns: turns, tools: tools, effort: .automatic) {
                            continuation.yield($0)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func send(
        model: String, turns: [ChatTurn], tools: [ToolSpec], effort: ReasoningEffort,
        yield: (StreamEvent) -> Void
    ) async throws {
        let token = try await accessToken()
        // Resolve against the account-visible catalog (cached briefly across steps of one answer).
        let models = await modelIDs(accessToken: token)
        guard let currentModel = ChatGPTPlan.resolveModel(model, among: models) else {
            throw ChatGPTPlanError.noModel
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try ChatGPTPlan.responsesBody(
            model: currentModel, turns: turns, tools: tools, effort: effort
        )
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            // A stale cached model slug could cause a 400/404; clear so the next turn refreshes.
            if http.statusCode == 400 || http.statusCode == 404 { modelCache.clear() }
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 2_000 { break }
            }
            throw ProviderError.http(status: http.statusCode, body: body)
        }
        // The plan's own limits ride on the response's headers (ADR 0043).
        if let usage = ChatGPTPlan.planUsage(from: http) {
            yield(.planUsage(
                used: usage.used, resetsAt: usage.resetsAt, weekly: usage.weekly, weeklyResetsAt: usage.weeklyResetsAt
            ))
        }
        var completed = false
        var calls = ResponsesCallAssembler()
        for try await line in bytes.lines {
            switch ChatGPTEvents.parse(line) {
            case let .text(text):
                yield(.text(text))
            case let .thinking(text):
                yield(.thinking(text))
            case let .functionCallStart(outputIndex, itemID, callID, name):
                calls.start(outputIndex: outputIndex, itemID: itemID, callID: callID, name: name)
            case let .functionCallArgumentsDelta(outputIndex, itemID, delta):
                calls.append(outputIndex: outputIndex, itemID: itemID, delta: delta)
            case let .functionCallDone(outputIndex, itemID, callID, name, arguments):
                if let call = calls.finish(outputIndex: outputIndex, itemID: itemID, callID: callID, name: name, arguments: arguments) {
                    yield(.toolCall(call))
                }
            case .completed:
                for call in calls.drain() { yield(.toolCall(call)) }
                if let count = ChatGPTEvents.usage(from: line) { yield(.usage(count)) }
                completed = true
            case let .failed(message):
                throw ProviderError.stream(message)
            case nil:
                break
            }
        }
        guard completed else { throw ProviderError.stream("The reply stopped before it finished.") }
    }

    private static func refusesReasoningOption(_ error: ProviderError) -> Bool {
        guard case let .http(status, body) = error, status == 400 else { return false }
        let text = body.lowercased()
        return text.contains("reasoning") || text.contains("effort")
    }
}

/// Assembles Responses API `function_call` output items streamed across `output_item.added`,
/// `function_call_arguments.delta`, and `output_item.done`.
struct ResponsesCallAssembler: Sendable {
    private struct Pending {
        var callID: String
        var name: String
        var arguments: String
    }

    private var byIndex: [Int: Pending] = [:]
    private var itemToIndex: [String: Int] = [:]
    private var emitted: Set<String> = []

    mutating func start(outputIndex: Int, itemID: String?, callID: String, name: String) {
        byIndex[outputIndex] = Pending(callID: callID, name: name, arguments: "")
        if let itemID, !itemID.isEmpty { itemToIndex[itemID] = outputIndex }
    }

    mutating func append(outputIndex: Int?, itemID: String?, delta: String) {
        let index = outputIndex ?? itemID.flatMap { itemToIndex[$0] }
        guard let index, var pending = byIndex[index] else { return }
        pending.arguments += delta
        byIndex[index] = pending
    }

    mutating func finish(outputIndex: Int, itemID: String?, callID: String, name: String, arguments: String) -> ToolCall? {
        let index = itemID.flatMap { itemToIndex[$0] } ?? outputIndex
        let pending = byIndex.removeValue(forKey: index)
        if let itemID { itemToIndex.removeValue(forKey: itemID) }
        let resolvedID = callID.isEmpty ? (pending?.callID ?? "call_\(index)") : callID
        let resolvedName = name.isEmpty ? (pending?.name ?? "") : name
        let resolvedArgs = arguments.isEmpty ? (pending?.arguments ?? "{}") : arguments
        guard !resolvedName.isEmpty, emitted.insert(resolvedID).inserted else { return nil }
        return ToolCall(id: resolvedID, name: resolvedName, arguments: resolvedArgs)
    }

    mutating func drain() -> [ToolCall] {
        defer {
            byIndex.removeAll()
            itemToIndex.removeAll()
        }
        return byIndex.sorted { $0.key < $1.key }.compactMap { index, pending in
            let id = pending.callID.isEmpty ? "call_\(index)" : pending.callID
            guard !pending.name.isEmpty, emitted.insert(id).inserted else { return nil }
            return ToolCall(id: id, name: pending.name, arguments: pending.arguments.isEmpty ? "{}" : pending.arguments)
        }
    }
}

public enum ChatGPTEvents {
    public enum Event: Equatable, Sendable {
        case text(String)
        case thinking(String)
        case functionCallStart(outputIndex: Int, itemID: String?, callID: String, name: String)
        case functionCallArgumentsDelta(outputIndex: Int?, itemID: String?, delta: String)
        case functionCallDone(outputIndex: Int, itemID: String?, callID: String, name: String, arguments: String)
        case completed
        case failed(String)
    }

    public static func parse(_ line: String) -> Event? {
        guard let json = jsonObject(from: line), let type = json["type"] as? String else { return nil }
        switch type {
        case "response.output_text.delta":
            return (json["delta"] as? String).map(Event.text)
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            return (json["delta"] as? String).map(Event.thinking)
        case "response.output_item.added":
            guard let item = json["item"] as? [String: Any], item["type"] as? String == "function_call" else { return nil }
            let index = json["output_index"] as? Int ?? 0
            let callID = (item["call_id"] as? String) ?? (item["id"] as? String) ?? ""
            let name = item["name"] as? String ?? ""
            return .functionCallStart(outputIndex: index, itemID: item["id"] as? String, callID: callID, name: name)
        case "response.function_call_arguments.delta":
            guard let delta = json["delta"] as? String else { return nil }
            return .functionCallArgumentsDelta(
                outputIndex: json["output_index"] as? Int,
                itemID: json["item_id"] as? String,
                delta: delta
            )
        case "response.output_item.done":
            guard let item = json["item"] as? [String: Any], item["type"] as? String == "function_call" else { return nil }
            let index = json["output_index"] as? Int ?? 0
            let callID = (item["call_id"] as? String) ?? (item["id"] as? String) ?? ""
            let name = item["name"] as? String ?? ""
            let arguments = item["arguments"] as? String ?? ""
            return .functionCallDone(
                outputIndex: index, itemID: item["id"] as? String,
                callID: callID, name: name, arguments: arguments
            )
        case "response.completed":
            return .completed
        case "response.failed", "error":
            let response = json["response"] as? [String: Any]
            let error = (json["error"] as? [String: Any]) ?? (response?["error"] as? [String: Any])
            let message = (error?["message"] as? String) ?? (error?["code"] as? String) ?? "The reply failed."
            return .failed(message)
        default:
            return nil
        }
    }

    /// Extracts token usage from a `response.completed` event, when the server includes it.
    public static func usage(from line: String) -> TokenUsage? {
        guard let json = jsonObject(from: line),
              json["type"] as? String == "response.completed",
              let response = json["response"] as? [String: Any],
              let usage = response["usage"] as? [String: Any]
        else { return nil }
        let input = usage["input_tokens"] as? Int ?? 0
        let output = usage["output_tokens"] as? Int ?? 0
        guard input > 0 || output > 0 else { return nil }
        let cached = (usage["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        let reasoning = (usage["output_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int ?? 0
        return TokenUsage(input: input, output: output, cached: cached, reasoning: reasoning)
    }

    private static func jsonObject(from line: String) -> [String: Any]? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let data = payload.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
