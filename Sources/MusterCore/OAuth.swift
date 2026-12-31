import Foundation
#if os(macOS)
import CryptoKit
#endif

/// One HTTP exchange; injected so tests can play a server.
public typealias HTTPFetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum OAuthError: LocalizedError, Equatable {
    case noMetadata
    case noRegistration
    case stateMismatch
    case denied(String)
    case badResponse(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .noMetadata: "This server does not say how to sign in."
        case .noRegistration: "This server does not let new apps register, so it needs a token instead."
        case .stateMismatch: "The sign-in answer did not match the request. Try again."
        case let .denied(reason): "Sign-in was declined: \(reason)"
        case let .badResponse(detail): "The sign-in server answered oddly: \(detail)"
        case .timedOut: "Sign-in was not finished in the browser in time."
        }
    }
}

/// What a signed-in connector keeps in the Keychain.
public struct OAuthTokens: Codable, Equatable, Sendable {
    public var clientID: String
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var tokenEndpoint: URL
    public var resource: String
    /// Whether the token endpoint takes the `resource` field. Strict servers (Supabase) refuse
    /// fields they do not know, so after one refusal Muster leaves it out.
    public var sendsResource: Bool
    /// Some servers register every client as confidential and hand back a secret they then
    /// require (Supabase). Kept with the tokens, in the Keychain.
    public var clientSecret: String?

    public init(
        clientID: String, accessToken: String, refreshToken: String?, expiresAt: Date?,
        tokenEndpoint: URL, resource: String, sendsResource: Bool = true, clientSecret: String? = nil
    ) {
        self.clientSecret = clientSecret
        self.clientID = clientID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenEndpoint = tokenEndpoint
        self.resource = resource
        self.sendsResource = sendsResource
    }

    private enum CodingKeys: String, CodingKey {
        case clientID, accessToken, refreshToken, expiresAt, tokenEndpoint, resource, sendsResource, clientSecret
    }

    /// Tokens saved before `sendsResource` existed open as before.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clientID = try container.decode(String.self, forKey: .clientID)
        accessToken = try container.decode(String.self, forKey: .accessToken)
        refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken)
        expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
        tokenEndpoint = try container.decode(URL.self, forKey: .tokenEndpoint)
        resource = try container.decode(String.self, forKey: .resource)
        sendsResource = try container.decodeIfPresent(Bool.self, forKey: .sendsResource) ?? true
        clientSecret = try container.decodeIfPresent(String.self, forKey: .clientSecret)
    }

    /// Within a minute of expiry, and able to refresh.
    public func needsRefresh(at now: Date) -> Bool {
        guard refreshToken != nil, let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < 60
    }
}

/// Proof Key for Code Exchange (RFC 7636), S256.
public enum PKCE {
    public static func makeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        return base64URL(Data(bytes))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The MCP sign-in: find the authorization server from the MCP server's 401, register as a
/// public client, send the person to approve, and trade the code for tokens.
public struct OAuthSignIn: Sendable {
    public let server: URL
    let fetch: HTTPFetch
    let clientName: String

    public init(server: URL, fetch: @escaping HTTPFetch = OAuthSignIn.urlSession, clientName: String = "Muster") {
        self.server = server
        self.fetch = fetch
        self.clientName = clientName
    }

    public static let urlSession: HTTPFetch = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OAuthError.badResponse("not HTTP") }
        return (data, http)
    }

    struct Endpoints {
        var authorization: URL
        var token: URL
        var registration: URL?
        var scopes: [String]
        var resource: String
    }

    public func run(
        redirect: URL,
        open: @Sendable (URL) async -> Void,
        waitForCallback: @Sendable () async throws -> URL,
        now: Date = .now
    ) async throws -> OAuthTokens {
        let endpoints = try await discover()
        guard let registration = endpoints.registration else { throw OAuthError.noRegistration }
        let (clientID, clientSecret) = try await register(at: registration, redirect: redirect)

        let verifier = PKCE.makeVerifier()
        let state = PKCE.makeVerifier()
        var page = URLComponents(url: endpoints.authorization, resolvingAgainstBaseURL: false)!
        var items = page.queryItems ?? []
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: endpoints.resource),
        ]
        if !endpoints.scopes.isEmpty {
            items.append(URLQueryItem(name: "scope", value: endpoints.scopes.joined(separator: " ")))
        }
        page.queryItems = items
        guard let pageURL = page.url else { throw OAuthError.badResponse("authorization address") }
        await open(pageURL)

        let callback = try await waitForCallback()
        let answer = Dictionary(
            (URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        if let error = answer["error"] {
            throw OAuthError.denied(answer["error_description"].flatMap { $0.isEmpty ? nil : $0 } ?? error)
        }
        guard answer["state"] == state else { throw OAuthError.stateMismatch }
        guard let code = answer["code"], !code.isEmpty else { throw OAuthError.badResponse("no code") }

        var form = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirect.absoluteString,
            "client_id": clientID,
            "code_verifier": verifier,
            "resource": endpoints.resource,
        ]
        if let clientSecret { form["client_secret"] = clientSecret }
        var tokens = try await Self.requestTokens(
            at: endpoints.token, form: form,
            clientID: clientID, resource: endpoints.resource, previous: nil, fetch: fetch, now: now
        )
        tokens.clientSecret = clientSecret
        return tokens
    }

    /// New tokens from the refresh token. Keeps the old refresh token when the server sends none.
    public static func refresh(_ tokens: OAuthTokens, fetch: @escaping HTTPFetch = OAuthSignIn.urlSession, now: Date = .now) async throws -> OAuthTokens {
        guard let refreshToken = tokens.refreshToken else { throw OAuthError.badResponse("no refresh token") }
        var form = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": tokens.clientID,
        ]
        if tokens.sendsResource { form["resource"] = tokens.resource }
        if let secret = tokens.clientSecret { form["client_secret"] = secret }
        return try await requestTokens(
            at: tokens.tokenEndpoint,
            form: form,
            clientID: tokens.clientID, resource: tokens.resource, previous: tokens, fetch: fetch, now: now
        )
    }

    /// Whether the server signs in through the browser with a registration Muster can use.
    public func canSignIn() async -> Bool {
        (try? await discover())?.registration != nil
    }

    // MARK: Steps

    func discover() async throws -> Endpoints {
        // 1. The server's 401 names its protected resource metadata; else the well-known spot.
        var probe = URLRequest(url: server)
        probe.httpMethod = "POST"
        probe.setValue("application/json", forHTTPHeaderField: "Content-Type")
        probe.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        probe.httpBody = Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Muster","version":"1"}}}"#.utf8)
        let (_, answer) = try await fetch(probe)
        let challenge = answer.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
        let named = Self.parameter("resource_metadata", in: challenge).flatMap(URL.init(string:))
        let candidates = [named].compactMap { $0 } + Self.wellKnown("oauth-protected-resource", for: server)

        var resource = server.absoluteString
        var authorizationServer: URL?
        var scopes: [String] = []
        for candidate in candidates {
            guard let json = try? await getJSON(candidate) else { continue }
            if let first = (json["authorization_servers"] as? [String])?.first { authorizationServer = URL(string: first) }
            if let value = json["resource"] as? String { resource = value }
            scopes = json["scopes_supported"] as? [String] ?? []
            if authorizationServer != nil { break }
        }
        // Older servers are their own authorization server.
        let fallbackOrigin = "\(server.scheme ?? "https")://\(server.host ?? "")\(server.port.map { ":\($0)" } ?? "")"
        guard let issuer = authorizationServer ?? URL(string: fallbackOrigin) else { throw OAuthError.noMetadata }

        // 2. The authorization server's metadata (RFC 8414), or its OpenID configuration.
        for candidate in Self.wellKnown("oauth-authorization-server", for: issuer)
            + Self.wellKnown("openid-configuration", for: issuer) {
            guard let json = try? await getJSON(candidate),
                  let authorization = (json["authorization_endpoint"] as? String).flatMap(URL.init(string:)),
                  let token = (json["token_endpoint"] as? String).flatMap(URL.init(string:))
            else { continue }
            return Endpoints(
                authorization: authorization, token: token,
                registration: (json["registration_endpoint"] as? String).flatMap(URL.init(string:)),
                scopes: scopes, resource: resource
            )
        }
        throw OAuthError.noMetadata
    }

    /// The client id, and its secret when the server issues one despite being asked for none.
    func register(at endpoint: URL, redirect: URL) async throws -> (id: String, secret: String?) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_name": clientName,
            "redirect_uris": [redirect.absoluteString],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ])
        let (data, response) = try await fetch(request)
        guard (200..<300).contains(response.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientID = json["client_id"] as? String
        else { throw OAuthError.badResponse("registration returned \(response.statusCode)") }
        return (clientID, (json["client_secret"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    static func requestTokens(
        at endpoint: URL, form: [String: String], clientID: String, resource: String,
        previous: OAuthTokens?, fetch: HTTPFetch, now: Date
    ) async throws -> OAuthTokens {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // Form bodies encode + and the like strictly; URLComponents leaves some alone.
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await fetch(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        // A strict server refusing the resource field: once more without it.
        if [400, 422].contains(response.statusCode), form["resource"] != nil {
            var plain = form
            plain.removeValue(forKey: "resource")
            var tokens = try await requestTokens(at: endpoint, form: plain, clientID: clientID, resource: resource,
                                                 previous: previous, fetch: fetch, now: now)
            tokens.sendsResource = false
            return tokens
        }
        guard (200..<300).contains(response.statusCode), let access = json["access_token"] as? String else {
            // The server's own words where it gives any, so the person sees why.
            let said = ["error_description", "message", "msg", "error"].lazy.compactMap { json[$0] as? String }.first
            throw OAuthError.badResponse(said.map { "\($0) (status \(response.statusCode))" } ?? "status \(response.statusCode)")
        }
        let lifetime = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init)
        return OAuthTokens(
            clientID: clientID,
            accessToken: access,
            refreshToken: (json["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? previous?.refreshToken,
            expiresAt: lifetime.map { now.addingTimeInterval($0) },
            tokenEndpoint: endpoint,
            resource: resource,
            sendsResource: previous?.sendsResource ?? true,
            clientSecret: previous?.clientSecret
        )
    }

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await fetch(request)
        guard (200..<300).contains(response.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw OAuthError.noMetadata }
        return json
    }

    /// `name="value"` out of a WWW-Authenticate header.
    static func parameter(_ name: String, in header: String) -> String? {
        guard let range = header.range(of: name + "=\"") else { return nil }
        let rest = header[range.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }

    /// RFC 8414 puts the well-known segment before the path; some servers use the bare host.
    static func wellKnown(_ suffix: String, for url: URL) -> [URL] {
        let base = "\(url.scheme ?? "https")://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")"
        let path = url.path == "/" ? "" : url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
        var found = [URL(string: "\(base)/.well-known/\(suffix)\(path)")]
        if !path.isEmpty {
            found.append(URL(string: "\(base)/.well-known/\(suffix)"))
            found.append(URL(string: "\(base)\(path)/.well-known/\(suffix)"))
        }
        return found.compactMap { $0 }
    }
}
