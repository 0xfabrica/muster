import Foundation

/// The person's own Slack app, answering one person in direct messages. Both tokens are in the
/// Keychain; this is what can be saved in the state file (ADR 0030).
public struct SlackLink: Codable, Equatable, Sendable {
    /// The workspace's name, for Settings.
    public var team: String
    /// The one Slack user it answers, once paired.
    public var userID: String?
    public var agentID: UUID
    public var enabled: Bool

    public init(team: String, userID: String? = nil, agentID: UUID, enabled: Bool = true) {
        self.team = team
        self.userID = userID
        self.agentID = agentID
        self.enabled = enabled
    }

    /// Opens the Socket Mode connection.
    public static let appTokenKey = "slack.appToken"
    /// Posts the replies.
    public static let botTokenKey = "slack.botToken"
}

public enum SlackError: LocalizedError, Equatable {
    case badToken(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case let .badToken(which): "Slack did not accept the \(which). Copy it again from your app's settings."
        case let .failed(message): message
        }
    }
}

/// A WebSocket, so tests can stand in for Slack.
public protocol ChatSocket: Sendable {
    func connect(to url: URL) async throws
    func receive() async throws -> String
    func send(_ text: String) async throws
    func close()
}

/// URLSession's WebSocket.
public final class SystemSocket: ChatSocket, @unchecked Sendable {
    private var task: URLSessionWebSocketTask?
    public init() {}

    public func connect(to url: URL) async throws {
        let task = URLSession.shared.webSocketTask(with: url)
        self.task = task
        task.resume()
    }

    public func receive() async throws -> String {
        guard let task else { throw SlackError.failed("Not connected.") }
        return try await withTaskCancellationHandler {
            switch try await task.receive() {
            case let .string(text): return text
            case let .data(data): return String(decoding: data, as: UTF8.self)
            @unknown default: return ""
            }
        } onCancel: {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    public func send(_ text: String) async throws {
        try await task?.send(.string(text))
    }

    public func close() {
        task?.cancel(with: .goingAway, reason: nil)
    }
}

/// The Web API calls Muster makes, and how it reads what arrives over the socket.
public struct SlackAPI: Sendable {
    let appToken: String
    let botToken: String
    let fetch: @Sendable (URLRequest) async throws -> Data

    public init(appToken: String, botToken: String, fetch: @escaping @Sendable (URLRequest) async throws -> Data) {
        self.appToken = appToken
        self.botToken = botToken
        self.fetch = fetch
    }

    public static func looksRight(appToken: String, botToken: String) -> Bool {
        appToken.hasPrefix("xapp-") && botToken.hasPrefix("xoxb-") && appToken.count > 20 && botToken.count > 20
    }

    private func call(_ method: String, token: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://slack.com/api/\(method)")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        guard let object = try JSONSerialization.jsonObject(with: await fetch(request)) as? [String: Any] else {
            throw SlackError.failed("Slack sent something Muster could not read.")
        }
        guard object["ok"] as? Bool == true else {
            let error = object["error"] as? String ?? "unknown"
            if ["invalid_auth", "not_authed", "token_revoked", "account_inactive"].contains(error) {
                throw SlackError.badToken(token == appToken ? "app-level token" : "bot token")
            }
            throw SlackError.failed("Slack said: \(error).")
        }
        return object
    }

    /// The workspace the bot belongs to.
    public func team() async throws -> String {
        try await call("auth.test", token: botToken)["team"] as? String ?? "Slack"
    }

    /// A fresh Socket Mode address; each one is good for a single connection.
    public func socketURL() async throws -> URL {
        guard let text = try await call("apps.connections.open", token: appToken)["url"] as? String, let url = URL(string: text) else {
            throw SlackError.failed("Slack gave no connection. Is Socket Mode on in your app?")
        }
        return url
    }

    public func post(_ text: String, to channel: String) async throws {
        _ = try await call("chat.postMessage", token: botToken, ["channel": channel, "text": text])
    }

    /// What arrived over the socket, in the few shapes that matter.
    public enum Envelope: Equatable, Sendable {
        /// A person wrote in a direct message to the app. Needs acknowledging.
        case direct(envelopeID: String, user: String, channel: String, text: String)
        /// Something else to acknowledge and drop.
        case other(envelopeID: String)
        /// Slack is about to close this connection; open another.
        case reconnect
        case ignore
    }

    public static func envelope(_ text: String) -> Envelope {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return .ignore }
        let type = object["type"] as? String
        if type == "disconnect" { return .reconnect }
        guard let id = object["envelope_id"] as? String else { return .ignore }
        guard type == "events_api",
              let event = (object["payload"] as? [String: Any])?["event"] as? [String: Any],
              event["type"] as? String == "message", event["channel_type"] as? String == "im",
              // Edits, joins and anything a bot (this one included) wrote are not the person talking.
              event["subtype"] == nil, event["bot_id"] == nil,
              let user = event["user"] as? String, let channel = event["channel"] as? String,
              let text = event["text"] as? String
        else { return .other(envelopeID: id) }
        return .direct(envelopeID: id, user: user, channel: channel, text: text)
    }

    public static func acknowledgement(_ envelopeID: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["envelope_id": envelopeID])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Slack, like Telegram, explains a refusal in the body.
    public static func fetch(_ request: URLRequest) async throws -> Data {
        try await URLSession.shared.data(for: request).0
    }
}
