import Foundation

/// One of the person's Google apps. Off until they switch it on, and only after they sign in
/// with a Desktop client they created themselves. Muster ships no client id.
public enum GoogleApp: String, Codable, CaseIterable, Identifiable, Sendable {
    case gmail, calendar, drive, docs, sheets

    public var id: String { rawValue }

    public var summary: String {
        switch self {
        case .gmail: "Search, read, and save a draft."
        case .calendar: "See events and add one."
        case .drive: "Search files and read them."
        case .docs: "Read a document."
        case .sheets: "Read cells and add rows."
        }
    }

    public var name: String {
        switch self {
        case .gmail: "Gmail"
        case .calendar: "Google Calendar"
        case .drive: "Google Drive"
        case .docs: "Google Docs"
        case .sheets: "Google Sheets"
        }
    }

    /// Its mark in `BrandMarks` (docs/brands.md); the symbol stands in where a mark cannot be drawn.
    public var brand: String {
        switch self {
        case .gmail: "gmail"
        case .calendar: "googlecalendar"
        case .drive: "googledrive"
        case .docs: "googledocs"
        case .sheets: "googlesheets"
        }
    }

    public var symbol: String {
        switch self {
        case .gmail: "envelope"
        case .calendar: "calendar"
        case .drive: "externaldrive"
        case .docs: "doc.text"
        case .sheets: "tablecells"
        }
    }

    /// What sign-in must have granted before the app can be used.
    public var scopes: [String] {
        switch self {
        case .gmail:
            ["https://www.googleapis.com/auth/gmail.readonly", "https://www.googleapis.com/auth/gmail.compose"]
        case .calendar:
            ["https://www.googleapis.com/auth/calendar.events"]
        case .drive:
            ["https://www.googleapis.com/auth/drive.readonly"]
        case .docs:
            ["https://www.googleapis.com/auth/documents.readonly"]
        case .sheets:
            ["https://www.googleapis.com/auth/spreadsheets"]
        }
    }
}

/// One Google account on this Mac: whose it is, what it granted and which apps are on. Its tokens
/// live in the Keychain under `tokenKey`, apart from every other account's.
public struct GoogleAccount: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// What the person calls it ("Dad"); empty shows the address.
    public var label: String
    public var email: String?
    public var scopes: [String]
    public var apps: [GoogleApp]
    public var tokenKey: String

    public init(id: UUID = UUID(), label: String = "", email: String? = nil, scopes: [String] = [], apps: [GoogleApp] = [], tokenKey: String? = nil) {
        self.id = id
        self.label = label
        self.email = email
        self.scopes = scopes
        self.apps = apps
        self.tokenKey = tokenKey ?? "google-tokens-\(id.uuidString)"
    }

    public var isSignedIn: Bool { email != nil }

    /// How the account reads in Settings, a teammate's panel and its instructions.
    public var name: String { label.isEmpty ? email ?? "New account" : label }

    /// Switched on and granted.
    public func isOn(_ app: GoogleApp) -> Bool {
        isSignedIn && apps.contains(app) && app.scopes.allSatisfy(scopes.contains)
    }
}

/// The person's own Google client and the accounts signed in through it. The client id is theirs;
/// its secret and every account's tokens live in the Keychain.
public struct GoogleLink: Codable, Equatable, Sendable {
    public var clientID: String
    /// The person's own first; a teammate with no account picked reads the first.
    public var accounts: [GoogleAccount]

    public init(clientID: String = "", accounts: [GoogleAccount] = []) {
        self.clientID = clientID
        self.accounts = accounts
    }

    /// One account, as Muster kept it before there could be more: its tokens under the old key.
    public init(clientID: String = "", email: String?, scopes: [String] = [], apps: [GoogleApp] = []) {
        self.init(clientID: clientID, accounts: [
            GoogleAccount(email: email, scopes: scopes, apps: apps, tokenKey: Self.tokenKey),
        ])
    }

    public var isSignedIn: Bool { accounts.contains(where: \.isSignedIn) }

    /// The key the first account's tokens were kept under, and still are.
    public static let tokenKey = "google-tokens"
    public static let secretKey = "google-client-secret"

    private enum CodingKeys: String, CodingKey { case clientID, accounts, email, scopes, apps }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clientID = try container.decodeIfPresent(String.self, forKey: .clientID) ?? ""
        if let accounts = try container.decodeIfPresent([GoogleAccount].self, forKey: .accounts) {
            self.accounts = accounts
        } else {
            // A state file from before more than one account: its one account, tokens where they were.
            let apps = try container.decodeIfPresent([GoogleApp].self, forKey: .apps) ?? []
            let email = try container.decodeIfPresent(String.self, forKey: .email)
            let scopes = try container.decodeIfPresent([String].self, forKey: .scopes) ?? []
            accounts = email == nil && apps.isEmpty ? []
                : [GoogleAccount(email: email, scopes: scopes, apps: apps, tokenKey: Self.tokenKey)]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(accounts, forKey: .accounts)
    }
}

public struct GoogleSecrets: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
}

public enum GoogleError: Error, Equatable, LocalizedError {
    case noClient
    case stateMismatch
    case denied(String)
    case http(Int, String)

    public var errorDescription: String? {
        switch self {
        case .noClient:
            "Add the client ID of a Desktop app from your own Google Cloud project. Muster does not ship one."
        case .stateMismatch: "The sign-in came back for a different attempt."
        case let .denied(reason): reason
        case let .http(status, body): "Google answered \(status). \(body)"
        }
    }
}

public enum GoogleOAuth {
    static let authorize = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let token = URL(string: "https://oauth2.googleapis.com/token")!
    static let userinfo = URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!
    static let identity = ["openid", "email"]

    public static func authorizationURL(clientID: String, redirect: URL, scopes: [String], state: String, verifier: String) -> URL {
        var components = URLComponents(url: authorize, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: (identity + scopes).joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            // Always the account chooser: a second account must not be signed in as the first.
            URLQueryItem(name: "prompt", value: "select_account consent"),
        ]
        return components.url!
    }

    public static func codeForm(code: String, clientID: String, secret: String, redirect: URL, verifier: String) -> [String: String] {
        var form = [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": clientID,
            "redirect_uri": redirect.absoluteString,
            "code_verifier": verifier,
        ]
        if !secret.isEmpty { form["client_secret"] = secret }
        return form
    }

    static func refreshForm(clientID: String, secret: String, refreshToken: String) -> [String: String] {
        var form = [
            "grant_type": "refresh_token",
            "client_id": clientID,
            "refresh_token": refreshToken,
        ]
        if !secret.isEmpty { form["client_secret"] = secret }
        return form
    }
}

/// Browser sign-in for the person's own Google Cloud desktop client.
public struct GoogleSignIn: Sendable {
    let fetch: HTTPFetch

    public init(fetch: @escaping HTTPFetch) { self.fetch = fetch }

    public func run(
        clientID: String, secret: String, scopes: [String], redirect: URL,
        open: @Sendable (URL) async -> Void,
        waitForCallback: @Sendable () async throws -> URL,
        now: Date = .now
    ) async throws -> (email: String, scopes: [String], secrets: GoogleSecrets) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GoogleError.noClient }
        let verifier = PKCE.makeVerifier()
        let state = PKCE.makeVerifier()
        let page = GoogleOAuth.authorizationURL(
            clientID: trimmed, redirect: redirect, scopes: scopes, state: state, verifier: verifier
        )
        await open(page)
        let callback = try await waitForCallback()
        let answer = Dictionary(
            (URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        guard answer["state"] == state else { throw GoogleError.stateMismatch }
        if let error = answer["error"], !error.isEmpty {
            throw GoogleError.denied(answer["error_description"].flatMap { $0.isEmpty ? nil : $0 } ?? error)
        }
        guard let code = answer["code"], !code.isEmpty else { throw OAuthError.badResponse("no code") }
        let json = try await ChatGPTSignIn.post(
            GoogleOAuth.token,
            GoogleOAuth.codeForm(code: code, clientID: trimmed, secret: secret, redirect: redirect, verifier: verifier),
            fetch: fetch
        )
        let granted = (json["scope"] as? String)?.split(separator: " ").map(String.init) ?? scopes
        guard let access = json["access_token"] as? String, !access.isEmpty else {
            throw OAuthError.badResponse("the token response was incomplete")
        }
        let lifetime = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        let secrets = GoogleSecrets(
            accessToken: access,
            refreshToken: (json["refresh_token"] as? String) ?? "",
            expiresAt: now.addingTimeInterval(lifetime)
        )
        let info = try await ChatGPTSignIn.get(GoogleOAuth.userinfo, bearer: access, fetch: fetch)
        let email = ((try? JSONSerialization.jsonObject(with: info)) as? [String: Any])?["email"] as? String ?? ""
        guard !email.isEmpty else { throw OAuthError.badResponse("Google did not say which account signed in") }
        return (email, granted, secrets)
    }

    public func refresh(_ secrets: GoogleSecrets, clientID: String, secret: String, now: Date = .now) async throws -> GoogleSecrets {
        let json = try await ChatGPTSignIn.post(
            GoogleOAuth.token,
            GoogleOAuth.refreshForm(clientID: clientID, secret: secret, refreshToken: secrets.refreshToken),
            fetch: fetch
        )
        guard let access = json["access_token"] as? String else { throw OAuthError.badResponse("no access token") }
        let lifetime = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        let refreshed = (json["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return GoogleSecrets(
            accessToken: access,
            refreshToken: refreshed ?? secrets.refreshToken,
            expiresAt: now.addingTimeInterval(lifetime)
        )
    }
}

/// The calls a teammate can make. Reads return text. Writes are performed only after a yes.
public protocol GoogleAPI: Sendable {
    func events(from: Date, to: Date) async throws -> String
    func addEvent(title: String, start: Date, end: Date, allDay: Bool, location: String?) async throws -> String
    func searchMail(_ query: String) async throws -> String
    func readMail(_ id: String) async throws -> String
    func draftMail(to: String, subject: String, body: String) async throws -> String
    func searchDrive(_ query: String) async throws -> String
    func readDrive(_ id: String) async throws -> String
    func readDoc(_ id: String) async throws -> String
    func readSheet(_ id: String, range: String) async throws -> String
    func appendSheet(_ id: String, range: String, values: [[String]]) async throws -> String
}

/// Google's documented REST APIs, with the person's access token.
public struct SystemGoogle: GoogleAPI {
    let token: @Sendable () async throws -> String
    let fetch: HTTPFetch

    public init(token: @escaping @Sendable () async throws -> String, fetch: @escaping HTTPFetch) {
        self.token = token
        self.fetch = fetch
    }

    public func events(from: Date, to: Date) async throws -> String {
        var parts = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        parts.queryItems = [
            URLQueryItem(name: "timeMin", value: iso(from)),
            URLQueryItem(name: "timeMax", value: iso(to)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "8"),
        ]
        return Self.events(from: try await get(parts.url))
    }

    public func addEvent(title: String, start: Date, end: Date, allDay: Bool, location: String?) async throws -> String {
        let zone = TimeZone.current.identifier
        let startValue: [String: String] = allDay
            ? ["date": day(start)]
            : ["dateTime": iso(start), "timeZone": zone]
        let endValue: [String: String] = allDay
            ? ["date": day(end)]
            : ["dateTime": iso(end), "timeZone": zone]
        var body: [String: Any] = ["summary": title, "start": startValue, "end": endValue]
        if let location, !location.isEmpty { body["location"] = location }
        _ = try await send(
            URL(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events"),
            method: "POST", json: body
        )
        return "Added “\(title)” to Google Calendar."
    }

    public func searchMail(_ query: String) async throws -> String {
        var parts = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        parts.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "maxResults", value: "8")]
        let list = try await get(parts.url)
        let ids = Self.messageIDs(from: list)
        guard !ids.isEmpty else { return "No messages." }
        var lines: [String] = []
        for id in ids.prefix(8) {
            let safeID = Self.pathSegment(id)
            let one = try await get(URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(safeID)?format=metadata&metadataHeaders=From&metadataHeaders=Subject"))
            lines.append(Self.messageLine(from: one))
        }
        return lines.joined(separator: "\n")
    }

    public func readMail(_ id: String) async throws -> String {
        let safeID = Self.pathSegment(id)
        let data = try await get(URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/\(safeID)?format=full"))
        return Self.messageText(from: data)
    }

    public func draftMail(to: String, subject: String, body: String) async throws -> String {
        let raw = Self.rfc822(to: to, subject: subject, body: body)
        _ = try await send(
            URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/drafts"),
            method: "POST", json: ["message": ["raw": raw]]
        )
        return "Saved a draft to \(to)."
    }

    public func searchDrive(_ query: String) async throws -> String {
        let escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        var parts = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        parts.queryItems = [
            URLQueryItem(name: "q", value: "name contains '\(escaped)' and trashed = false"),
            URLQueryItem(name: "pageSize", value: "8"),
            URLQueryItem(name: "fields", value: "files(id,name,mimeType)"),
        ]
        return Self.files(from: try await get(parts.url))
    }

    public func readDrive(_ id: String) async throws -> String {
        let safeID = Self.pathSegment(id)
        let meta = try await get(URL(string: "https://www.googleapis.com/drive/v3/files/\(safeID)?fields=id,name,mimeType"))
        let json = (try? JSONSerialization.jsonObject(with: meta)) as? [String: Any]
        let mime = json?["mimeType"] as? String ?? ""
        let name = json?["name"] as? String ?? id
        if mime == "application/vnd.google-apps.document" { return try await readDoc(id) }
        if mime == "application/vnd.google-apps.spreadsheet" { return try await readSheet(id, range: "A1:Z20") }
        return "\(name) (\(mime))"
    }

    public func readDoc(_ id: String) async throws -> String {
        let safeID = Self.pathSegment(id)
        let data = try await get(URL(string: "https://docs.googleapis.com/v1/documents/\(safeID)"))
        return Self.document(from: data)
    }

    public func readSheet(_ id: String, range: String) async throws -> String {
        let safeID = Self.pathSegment(id)
        let encoded = Self.pathSegment(range)
        let data = try await get(URL(string: "https://sheets.googleapis.com/v4/spreadsheets/\(safeID)/values/\(encoded)"))
        return Self.sheet(from: data)
    }

    public func appendSheet(_ id: String, range: String, values: [[String]]) async throws -> String {
        let safeID = Self.pathSegment(id)
        let encoded = Self.pathSegment(range)
        guard var parts = URLComponents(string: "https://sheets.googleapis.com/v4/spreadsheets/\(safeID)/values/\(encoded):append") else {
            throw URLError(.badURL)
        }
        parts.queryItems = [
            URLQueryItem(name: "valueInputOption", value: "USER_ENTERED"),
            URLQueryItem(name: "insertDataOption", value: "INSERT_ROWS"),
        ]
        _ = try await send(parts.url, method: "POST", json: ["values": values])
        return "Added \(values.count) rows."
    }

    /// Percent-encodes one path segment so model-supplied IDs or ranges cannot inject path traversal or query params.
    private static func pathSegment(_ value: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// IDs and ranges can come from model output; reject a malformed URL instead of crashing.
    private func get(_ url: URL?) async throws -> Data {
        guard let url else { throw URLError(.badURL) }
        return try await get(url)
    }

    private func get(_ url: URL) async throws -> Data {
        try await send(url, method: "GET", json: nil)
    }

    private func send(_ url: URL?, method: String, json: Any?) async throws -> Data {
        guard let url else { throw URLError(.badURL) }
        return try await send(url, method: method, json: json)
    }

    private func send(_ url: URL, method: String, json: Any?) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, response) = try await fetch(request)
        guard (200..<300).contains(response.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw GoogleError.http(response.statusCode, String(text.prefix(300)))
        }
        return data
    }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    public static func events(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]], !items.isEmpty
        else { return "No events." }
        return items.prefix(8).map { item in
            let title = item["summary"] as? String ?? "(no title)"
            let start = (item["start"] as? [String: Any])?["dateTime"] as? String
                ?? (item["start"] as? [String: Any])?["date"] as? String ?? ""
            return "\(start) \(title)"
        }.joined(separator: "\n")
    }

    public static func messageIDs(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]]
        else { return [] }
        return messages.compactMap { $0["id"] as? String }
    }

    public static func messageLine(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        let id = json["id"] as? String ?? ""
        let headers = ((json["payload"] as? [String: Any])?["headers"] as? [[String: Any]]) ?? []
        func header(_ name: String) -> String {
            headers.first { ($0["name"] as? String)?.caseInsensitiveCompare(name) == .orderedSame }?["value"] as? String ?? ""
        }
        return "\(id) — \(header("From")) — \(header("Subject"))"
    }

    static func messageText(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["payload"] as? [String: Any]
        else { return "" }
        let line = messageLine(from: data)
        let body = plain(payload) ?? ""
        return body.isEmpty ? line : line + "\n" + body
    }

    private static func plain(_ part: [String: Any]) -> String? {
        if (part["mimeType"] as? String) == "text/plain",
           let raw = (part["body"] as? [String: Any])?["data"] as? String,
           let data = Data(base64Encoded: padded(raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/"))),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        for child in (part["parts"] as? [[String: Any]]) ?? [] {
            if let text = plain(child) { return text }
        }
        return nil
    }

    public static func rfc822(to: String, subject: String, body: String) -> String {
        let cleanHeader = { (text: String) in text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "") }
        let message = "To: \(cleanHeader(to))\r\nSubject: \(cleanHeader(subject))\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(body)"
        return Data(message.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func files(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let files = json["files"] as? [[String: Any]], !files.isEmpty
        else { return "No files." }
        return files.prefix(8).map { file in
            "\(file["id"] as? String ?? "") — \(file["name"] as? String ?? "")"
        }.joined(separator: "\n")
    }

    static func document(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        let title = json["title"] as? String ?? "Document"
        let body = json["body"] as? [String: Any]
        let content = body?["content"] as? [[String: Any]] ?? []
        let text = content.compactMap { block -> String? in
            let paragraph = block["paragraph"] as? [String: Any]
            let elements = paragraph?["elements"] as? [[String: Any]] ?? []
            let line = elements.compactMap { (($0["textRun"] as? [String: Any])?["content"] as? String) }.joined()
            return line.isEmpty ? nil : line
        }.joined()
        let clipped = text.count > 4_000 ? String(text.prefix(4_000)) : text
        return "\(title)\n\(clipped)"
    }

    static func sheet(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let values = json["values"] as? [[Any]], !values.isEmpty
        else { return "No rows." }
        return values.prefix(20).map { row in
            row.map { "\($0)" }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    private static func padded(_ text: String) -> String {
        var padded = text
        while padded.count % 4 != 0 { padded.append("=") }
        return padded
    }
}
