import Foundation
#if os(macOS)
import CryptoKit
#endif

/// Non-secret metadata for the user's connected X (Twitter) account. All tokens and keys live
/// exclusively in the Keychain under `XAPI.SecretKey`, never in `state.json` or logs.
public struct XAccount: Codable, Equatable, Sendable {
    public var handle: String
    public var displayName: String?
    public var photo: Data?
    public var userID: String?
    public var canRead: Bool
    public var canPost: Bool
    /// True only once verified against `api.x.com/2` for the current Keychain credential set.
    public var isVerified: Bool
    /// SHA-256 fingerprint of the verified credential set (never stores secrets).
    public var credentialFingerprint: String?

    public init(
        handle: String = "",
        displayName: String? = nil,
        userID: String? = nil,
        canRead: Bool = false,
        canPost: Bool = false,
        isVerified: Bool = false,
        credentialFingerprint: String? = nil
    ) {
        self.handle = Self.cleanHandle(handle)
        self.displayName = displayName
        self.userID = userID
        self.canRead = canRead
        self.canPost = canPost
        self.isVerified = isVerified
        self.credentialFingerprint = credentialFingerprint
    }

    private enum CodingKeys: String, CodingKey {
        case handle, photo, displayName, userID, canRead, canPost, isVerified, credentialFingerprint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        handle = Self.cleanHandle(try c.decodeIfPresent(String.self, forKey: .handle) ?? "")
        photo = try c.decodeIfPresent(Data.self, forKey: .photo)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        userID = try c.decodeIfPresent(String.self, forKey: .userID)
        canRead = try c.decodeIfPresent(Bool.self, forKey: .canRead) ?? false
        canPost = try c.decodeIfPresent(Bool.self, forKey: .canPost) ?? false
        isVerified = try c.decodeIfPresent(Bool.self, forKey: .isVerified) ?? false
        credentialFingerprint = try c.decodeIfPresent(String.self, forKey: .credentialFingerprint)
    }

    public static func cleanHandle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
    }
}

/// Runtime credentials loaded from Keychain for X API v2 requests. Never encoded or logged.
public struct XCredentials: Sendable {
    public var bearerToken: String?
    public var apiKey: String?
    public var apiSecret: String?
    public var accessToken: String?
    public var accessSecret: String?

    public init(
        bearerToken: String? = nil,
        apiKey: String? = nil,
        apiSecret: String? = nil,
        accessToken: String? = nil,
        accessSecret: String? = nil
    ) {
        self.bearerToken = Self.normalized(bearerToken)
        self.apiKey = Self.normalized(apiKey)
        self.apiSecret = Self.normalized(apiSecret)
        self.accessToken = Self.normalized(accessToken)
        self.accessSecret = Self.normalized(accessSecret)
    }

    public var hasOAuth1: Bool {
        apiKey != nil && apiSecret != nil && accessToken != nil && accessSecret != nil
    }

    public var hasBearer: Bool { bearerToken != nil }
    public var canRead: Bool { hasBearer || hasOAuth1 }
    public var canPost: Bool { hasOAuth1 }

    /// Non-reversible SHA-256 fingerprint binding a verified `XAccount` to this exact credential set.
    public var fingerprint: String {
        let joined = [bearerToken ?? "", apiKey ?? "", apiSecret ?? "", accessToken ?? "", accessSecret ?? ""]
            .joined(separator: "\u{1f}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

public struct XUserProfile: Equatable, Sendable {
    public var id: String
    public var handle: String
    public var name: String
    public var bio: String?
    public var followersCount: Int?
    public var postCount: Int?
    public var verified: Bool
    public var photoURL: String?

    public init(
        id: String,
        handle: String,
        name: String,
        bio: String? = nil,
        followersCount: Int? = nil,
        postCount: Int? = nil,
        verified: Bool = false
    ) {
        self.id = id
        self.handle = handle
        self.name = name
        self.bio = bio
        self.followersCount = followersCount
        self.postCount = postCount
        self.verified = verified
    }
}

public struct XTimelinePost: Equatable, Sendable {
    public var id: String
    public var text: String
    public var createdAt: String?
    public var authorHandle: String
    public var authorName: String?
    public var authorVerified = false
    public var authorPhotoURL: String?
    public var authorFollowers: Int?
    public var impressions: Int?
    public var likes: Int?
    public var replies: Int?
    public var reposts: Int?

    public var url: String {
        let handle = authorHandle.isEmpty ? "i" : authorHandle
        return "https://x.com/\(handle)/status/\(id)"
    }
}

public struct XPublishedPost: Equatable, Sendable {
    public var id: String
    public var text: String
    public var url: String
}

public enum XAPIError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case postingNotConfigured
    case invalidInput(String)
    case http(Int, String)
    case rateLimited(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "X is not connected yet. Add your X API credentials in Settings → X."
        case .postingNotConfigured:
            return "Posting to X requires OAuth 1.0a credentials (API Key, API Secret, Access Token, Access Token Secret) in Settings → X."
        case let .invalidInput(reason):
            return reason
        case let .http(status, detail):
            return detail.isEmpty ? "X API returned HTTP \(status)." : "X API (\(status)): \(detail)"
        case let .rateLimited(detail):
            return detail.isEmpty ? "X API rate limit reached. Try again in a few minutes." : detail
        case .invalidResponse:
            return "X API returned an unexpected response."
        }
    }
}

/// Clean-room client for the documented public X API v2 (`https://api.x.com/2`).
public enum XAPI {
    public static let baseURL = URL(string: "https://api.x.com/2")!

    public enum SecretKey {
        public static let bearerToken = "x.bearerToken"
        public static let apiKey = "x.apiKey"
        public static let apiSecret = "x.apiSecret"
        public static let accessToken = "x.accessToken"
        public static let accessSecret = "x.accessSecret"
        public static let all = [bearerToken, apiKey, apiSecret, accessToken, accessSecret]
    }

    // Fetch only API-provided profile thumbnails, without the API credentials.
    static func profilePhoto(_ raw: String?, fetch: HTTPFetch) async -> Data? {
        guard let raw, let url = URL(string: raw), url.scheme == "https",
              url.host == "pbs.twimg.com", url.port == nil, url.user == nil, url.password == nil,
              url.standardized.path.hasPrefix("/profile_images/"),
              let (bytes, response) = try? await fetch(URLRequest(url: url, timeoutInterval: 5)),
              response.statusCode == 200, response.mimeType?.hasPrefix("image/") == true,
              (1...65536).contains(bytes.count) else { return nil }
        return bytes
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Standard ephemeral HTTPS transport with tight timeouts.
    public static func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw XAPIError.invalidResponse }
        return (data, http)
    }

    // MARK: - Endpoints

    /// Verifies saved credentials and returns the resolved `XAccount`.
    public static func verify(
        credentials: XCredentials,
        fallbackHandle: String = "",
        fetch: @escaping HTTPFetch = Self.fetch
    ) async throws -> XAccount {
        guard credentials.canRead else { throw XAPIError.notConfigured }
        if credentials.hasOAuth1 {
            let query = [URLQueryItem(name: "user.fields", value: "name,username,description,public_metrics,verified,profile_image_url")]
            let data = try await send(
                method: "GET", path: "users/me", queryItems: query, body: nil,
                credentials: credentials, preferBearer: false, fetch: fetch
            )
            let decoded = try decodeUser(data)
            guard !decoded.id.isEmpty, !XAccount.cleanHandle(decoded.handle).isEmpty else {
                throw XAPIError.invalidResponse
            }
            var account = XAccount(
                handle: decoded.handle,
                displayName: decoded.name,
                userID: decoded.id,
                canRead: true,
                canPost: true,
                isVerified: true,
                credentialFingerprint: credentials.fingerprint
            )
            account.photo = await profilePhoto(decoded.photoURL, fetch: fetch)
            return account
        }
        let clean = XAccount.cleanHandle(fallbackHandle)
        let targetHandle = clean.isEmpty ? "X" : clean
        let profile = try await lookupUser(username: targetHandle, credentials: credentials, fetch: fetch)
        return XAccount(
            handle: clean.isEmpty ? "" : profile.handle,
            displayName: clean.isEmpty ? nil : profile.name,
            userID: clean.isEmpty ? nil : profile.id,
            canRead: true,
            canPost: false,
            isVerified: true,
            credentialFingerprint: credentials.fingerprint
        )
    }

    /// Searches recent posts (last 7 days) via `GET /2/tweets/search/recent`.
    public static func searchRecentPosts(
        query: String,
        maxResults: Int = 15,
        sortOrder: String = "relevancy",
        credentials: XCredentials,
        fetch: @escaping HTTPFetch = Self.fetch
    ) async throws -> [XTimelinePost] {
        guard credentials.canRead else { throw XAPIError.notConfigured }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw XAPIError.invalidInput("A search query is required.") }
        let clamped = min(max(maxResults, 10), 50)
        let order = sortOrder.lowercased() == "recency" ? "recency" : "relevancy"
        let items = [
            URLQueryItem(name: "query", value: trimmed),
            URLQueryItem(name: "max_results", value: String(clamped)),
            URLQueryItem(name: "sort_order", value: order),
            URLQueryItem(name: "tweet.fields", value: "created_at,public_metrics,author_id,lang"),
            URLQueryItem(name: "expansions", value: "author_id"),
            URLQueryItem(name: "user.fields", value: "name,username,public_metrics,verified,profile_image_url"),
        ]
        let data = try await send(
            method: "GET", path: "tweets/search/recent", queryItems: items, body: nil,
            credentials: credentials, preferBearer: true, fetch: fetch
        )
        return try decodePostList(data)
    }

    /// Fetches a user's profile and recent posts via `GET /2/users/by/username/:u` + `GET /2/users/:id/tweets`.
    public static func userPosts(
        username: String,
        maxResults: Int = 10,
        excludeReplies: Bool = true,
        excludeRetweets: Bool = true,
        credentials: XCredentials,
        fetch: @escaping HTTPFetch = Self.fetch
    ) async throws -> (user: XUserProfile, posts: [XTimelinePost]) {
        guard credentials.canRead else { throw XAPIError.notConfigured }
        let profile = try await lookupUser(username: username, credentials: credentials, fetch: fetch)
        let clamped = min(max(maxResults, 5), 30)
        var excludes: [String] = []
        if excludeReplies { excludes.append("replies") }
        if excludeRetweets { excludes.append("retweets") }
        var items = [
            URLQueryItem(name: "max_results", value: String(clamped)),
            URLQueryItem(name: "tweet.fields", value: "created_at,public_metrics,author_id"),
        ]
        if !excludes.isEmpty {
            items.append(URLQueryItem(name: "exclude", value: excludes.joined(separator: ",")))
        }
        let data = try await send(
            method: "GET", path: "users/\(profile.id)/tweets", queryItems: items, body: nil,
            credentials: credentials, preferBearer: true, fetch: fetch
        )
        let posts = try decodePostList(data, fallbackAuthor: profile)
        return (profile, posts)
    }

    /// Reads one post by ID or `https://x.com/<handle>/status/<id>` URL.
    public static func getPost(
        urlOrID: String,
        credentials: XCredentials,
        fetch: @escaping HTTPFetch = Self.fetch
    ) async throws -> XTimelinePost {
        guard credentials.canRead else { throw XAPIError.notConfigured }
        guard let postID = extractPostID(from: urlOrID) else {
            throw XAPIError.invalidInput("Pass a valid X post URL (https://x.com/handle/status/ID) or numeric post ID.")
        }
        let items = [
            URLQueryItem(name: "tweet.fields", value: "created_at,public_metrics,author_id"),
            URLQueryItem(name: "expansions", value: "author_id"),
            URLQueryItem(name: "user.fields", value: "name,username,public_metrics,verified,profile_image_url"),
        ]
        let data = try await send(
            method: "GET", path: "tweets/\(postID)", queryItems: items, body: nil,
            credentials: credentials, preferBearer: true, fetch: fetch
        )
        return try decodeSinglePost(data)
    }

    /// Publishes an original post or reply via `POST /2/tweets`. Requires OAuth 1.0a user context.
    public static func publishPost(
        text: String,
        replyToID: String? = nil,
        handle: String = "",
        credentials: XCredentials,
        fetch: @escaping HTTPFetch = Self.fetch
    ) async throws -> XPublishedPost {
        guard credentials.canPost else { throw XAPIError.postingNotConfigured }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw XAPIError.invalidInput("Post text cannot be empty.") }

        var payload: [String: Any] = ["text": trimmed]
        if let replyToID, !replyToID.isEmpty {
            payload["reply"] = ["in_reply_to_tweet_id": replyToID]
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await send(
            method: "POST", path: "tweets", queryItems: [], body: body,
            credentials: credentials, preferBearer: false, fetch: fetch
        )
        struct Response: Decodable {
            struct Payload: Decodable {
                let id: String
                let text: String?
            }
            let data: Payload
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw XAPIError.invalidResponse
        }
        let cleanHandle = XAccount.cleanHandle(handle)
        let urlHandle = cleanHandle.isEmpty ? "i" : cleanHandle
        return XPublishedPost(
            id: decoded.data.id,
            text: decoded.data.text ?? trimmed,
            url: "https://x.com/\(urlHandle)/status/\(decoded.data.id)"
        )
    }

    /// Extracts a numeric post ID from either a raw ID or an `x.com`/`twitter.com` status URL.
    public static func extractPostID(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.first != "0", trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber), UInt64(trimmed) != nil {
            return trimmed
        }
        return Draft.XPost(url: trimmed)?.id
    }

    // MARK: - Formatting for Teammates

    public static func formatPosts(_ posts: [XTimelinePost], heading: String) -> String {
        guard !posts.isEmpty else { return "\(heading)\nNo matching posts found." }
        var lines = [heading]
        for (index, post) in posts.enumerated() {
            var stats: [String] = []
            if let imp = post.impressions { stats.append("\(shortCount(imp)) views") }
            if let likes = post.likes { stats.append("\(shortCount(likes)) likes") }
            if let replies = post.replies { stats.append("\(shortCount(replies)) replies") }
            if let reposts = post.reposts { stats.append("\(shortCount(reposts)) reposts") }
            let followers = post.authorFollowers.map { " (\(shortCount($0)) followers)" } ?? ""
            let date = post.createdAt.map { " · \($0)" } ?? ""
            let metrics = stats.isEmpty ? "" : " · " + stats.joined(separator: ", ")
            let namePart = post.authorName.map { "\($0) " } ?? ""
            lines.append("""
            \(index + 1). \(namePart)@\(post.authorHandle)\(followers)\(date)\(metrics)
               URL: \(post.url)
               \(post.text.replacingOccurrences(of: "\n", with: "\n   "))
            """)
        }
        return lines.joined(separator: "\n\n")
    }

    public static func formatUserTimeline(user: XUserProfile, posts: [XTimelinePost]) -> String {
        var meta: [String] = []
        if let followers = user.followersCount { meta.append("\(shortCount(followers)) followers") }
        if let count = user.postCount { meta.append("\(shortCount(count)) posts") }
        let suffix = meta.isEmpty ? "" : " — " + meta.joined(separator: ", ")
        var header = "\(user.name) (@\(user.handle))\(suffix)"
        if let bio = user.bio, !bio.isEmpty {
            header += "\nBio: \(bio.replacingOccurrences(of: "\n", with: " "))"
        }
        return formatPosts(posts, heading: header)
    }

    private static func shortCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return "\(n)"
    }

    // MARK: - OAuth 1.0a Signer (RFC 5849 HMAC-SHA1)

    /// Generates an RFC 5849 `Authorization: OAuth ...` header for X API v2 user-context endpoints.
    public static func oauth1AuthorizationHeader(
        method: String,
        baseURL: String,
        queryItems: [URLQueryItem] = [],
        credentials: XCredentials,
        timestamp: String? = nil,
        nonce: String? = nil
    ) -> String? {
#if os(macOS)
        guard let consumerKey = credentials.apiKey,
              let consumerSecret = credentials.apiSecret,
              let token = credentials.accessToken,
              let tokenSecret = credentials.accessSecret else { return nil }

        let ts = timestamp ?? String(Int(Date().timeIntervalSince1970))
        let oauthNonce = nonce ?? UUID().uuidString.replacingOccurrences(of: "-", with: "")

        let oauthParams: [(String, String)] = [
            ("oauth_consumer_key", consumerKey),
            ("oauth_nonce", oauthNonce),
            ("oauth_signature_method", "HMAC-SHA1"),
            ("oauth_timestamp", ts),
            ("oauth_token", token),
            ("oauth_version", "1.0"),
        ]

        var allParams = oauthParams
        for item in queryItems {
            allParams.append((item.name, item.value ?? ""))
        }

        let encodedPairs: [(String, String)] = allParams.map { pair in
            (rfc3986(pair.0), rfc3986(pair.1))
        }
        let sortedPairs = encodedPairs.sorted { lhs, rhs in
            lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
        }
        let encodedParams = sortedPairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")

        let signatureBase = [
            method.uppercased(),
            rfc3986(baseURL),
            rfc3986(encodedParams),
        ].joined(separator: "&")

        let signingKey = "\(rfc3986(consumerSecret))&\(rfc3986(tokenSecret))"
        let mac = HMAC<Insecure.SHA1>.authenticationCode(
            for: Data(signatureBase.utf8),
            using: SymmetricKey(data: Data(signingKey.utf8))
        )
        let signature = Data(mac).base64EncodedString()

        let headerParams = (oauthParams + [("oauth_signature", signature)])
            .sorted { $0.0 < $1.0 }
            .map { "\(rfc3986($0.0))=\"\(rfc3986($0.1))\"" }
            .joined(separator: ", ")

        return "OAuth \(headerParams)"
#else
        // Posting to X is not on Muster Server.
        nil
#endif
    }

    static func rfc3986(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    // MARK: - Request & Decoding Internals

    private static func lookupUser(
        username: String,
        credentials: XCredentials,
        fetch: @escaping HTTPFetch
    ) async throws -> XUserProfile {
        let clean = XAccount.cleanHandle(username)
        guard !clean.isEmpty, clean.count <= 15,
              clean.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else {
            throw XAPIError.invalidInput("Invalid X username: \(username)")
        }
        let items = [URLQueryItem(name: "user.fields", value: "name,username,description,public_metrics,verified,profile_image_url")]
        let data = try await send(
            method: "GET", path: "users/by/username/\(clean)", queryItems: items, body: nil,
            credentials: credentials, preferBearer: true, fetch: fetch
        )
        return try decodeUser(data)
    }

    private static func send(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Data?,
        credentials: XCredentials,
        preferBearer: Bool,
        fetch: @escaping HTTPFetch
    ) async throws -> Data {
        let endpoint = baseURL.appendingPathComponent(path)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let url = components.url else { throw XAPIError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        if preferBearer, let bearer = credentials.bearerToken {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        } else if let oauthHeader = oauth1AuthorizationHeader(
            method: method, baseURL: endpoint.absoluteString, queryItems: queryItems, credentials: credentials
        ) {
            request.setValue(oauthHeader, forHTTPHeaderField: "Authorization")
        } else if let bearer = credentials.bearerToken {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        } else {
            throw XAPIError.notConfigured
        }

        let (data, http) = try await fetch(request)
        if (200..<300).contains(http.statusCode) { return data }

        let detail = parseErrorDetail(from: data)
        if http.statusCode == 429 {
            throw XAPIError.rateLimited(detail)
        }
        throw XAPIError.http(http.statusCode, detail)
    }

    private static func parseErrorDetail(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            struct Item: Decodable { let message: String?; let detail: String? }
            let detail: String?
            let title: String?
            let errors: [Item]?
        }
        guard let decoded = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) else {
            return ""
        }
        if let detail = decoded.detail, !detail.isEmpty { return detail }
        if let first = decoded.errors?.first {
            if let detail = first.detail, !detail.isEmpty { return detail }
            if let message = first.message, !message.isEmpty { return message }
        }
        return decoded.title ?? ""
    }

    private struct RawUser: Decodable {
        struct Metrics: Decodable {
            let followers_count: Int?
            let tweet_count: Int?
        }
        let id: String
        let username: String
        let name: String
        let description: String?
        let verified: Bool?
        let profile_image_url: String?
        let public_metrics: Metrics?

        var profile: XUserProfile {
            var user = XUserProfile(
                id: id,
                handle: username,
                name: name,
                bio: description,
                followersCount: public_metrics?.followers_count,
                postCount: public_metrics?.tweet_count,
                verified: verified ?? false
            )
            user.photoURL = profile_image_url
            return user
        }
    }

    private struct RawTweet: Decodable {
        struct Metrics: Decodable {
            let impression_count: Int?
            let like_count: Int?
            let reply_count: Int?
            let retweet_count: Int?
        }
        let id: String
        let text: String
        let created_at: String?
        let author_id: String?
        let public_metrics: Metrics?
    }

    private struct RawIncludes: Decodable {
        let users: [RawUser]?
    }

    private static func decodeUser(_ data: Data) throws -> XUserProfile {
        struct Envelope: Decodable { let data: RawUser }
        guard let decoded = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw XAPIError.invalidResponse
        }
        return decoded.data.profile
    }

    private static func decodePostList(_ data: Data, fallbackAuthor: XUserProfile? = nil) throws -> [XTimelinePost] {
        struct Envelope: Decodable {
            let data: [RawTweet]?
            let includes: RawIncludes?
        }
        guard let decoded = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw XAPIError.invalidResponse
        }
        let users = Dictionary((decoded.includes?.users ?? []).map { ($0.id, $0.profile) }, uniquingKeysWith: { first, _ in first })
        return (decoded.data ?? []).map { tweet in
            let author = tweet.author_id.flatMap { users[$0] } ?? fallbackAuthor
            return XTimelinePost(
                id: tweet.id,
                text: tweet.text,
                createdAt: tweet.created_at,
                authorHandle: author?.handle ?? "i",
                authorName: author?.name,
                authorVerified: author?.verified ?? false,
                authorPhotoURL: author?.photoURL,
                authorFollowers: author?.followersCount,
                impressions: tweet.public_metrics?.impression_count,
                likes: tweet.public_metrics?.like_count,
                replies: tweet.public_metrics?.reply_count,
                reposts: tweet.public_metrics?.retweet_count
            )
        }
    }

    private static func decodeSinglePost(_ data: Data) throws -> XTimelinePost {
        struct Envelope: Decodable {
            let data: RawTweet
            let includes: RawIncludes?
        }
        guard let decoded = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw XAPIError.invalidResponse
        }
        let users = Dictionary((decoded.includes?.users ?? []).map { ($0.id, $0.profile) }, uniquingKeysWith: { first, _ in first })
        let author = decoded.data.author_id.flatMap { users[$0] }
        return XTimelinePost(
            id: decoded.data.id,
            text: decoded.data.text,
            createdAt: decoded.data.created_at,
            authorHandle: author?.handle ?? "i",
            authorName: author?.name,
            authorVerified: author?.verified ?? false,
            authorPhotoURL: author?.photoURL,
            authorFollowers: author?.followersCount,
            impressions: decoded.data.public_metrics?.impression_count,
            likes: decoded.data.public_metrics?.like_count,
            replies: decoded.data.public_metrics?.reply_count,
            reposts: decoded.data.public_metrics?.retweet_count
        )
    }
}
