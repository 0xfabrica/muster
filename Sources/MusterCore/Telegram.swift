import Foundation

/// The person's own Telegram bot, paired with one private chat. The token is in the Keychain;
/// this is what can be saved in the state file (ADR 0029).
public struct TelegramLink: Codable, Equatable, Sendable {
    /// The bot's username, without the @.
    public var botName: String
    /// The one chat it answers, once the person has paired it.
    public var chatID: Int64?
    /// Who answers there.
    public var agentID: UUID
    public var enabled: Bool

    public init(botName: String, chatID: Int64? = nil, agentID: UUID, enabled: Bool = true) {
        self.botName = botName
        self.chatID = chatID
        self.agentID = agentID
        self.enabled = enabled
    }

    public static let tokenKey = "telegram.token"
    /// Telegram refuses longer messages.
    static let messageLimit = 4_000
}

public enum TelegramError: LocalizedError, Equatable {
    case badToken
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .badToken: "Telegram did not accept that token. Copy it again from @BotFather."
        case let .failed(message): message
        }
    }
}

/// The few Bot API calls Muster makes: who the bot is, new messages, and sending one.
/// Long polling only: nothing listens on the Mac.
public struct TelegramAPI: Sendable {
    public struct Update: Equatable, Sendable {
        public var id: Int
        public var chatID: Int64
        public var isPrivate: Bool
        public var text: String?
    }

    let token: String
    let fetch: @Sendable (URLRequest) async throws -> Data

    /// Telegram explains a refusal in the body, so the body is kept whatever the status.
    public static func fetch(_ request: URLRequest) async throws -> Data {
        try await URLSession.shared.data(for: request).0
    }

    public init(token: String, fetch: @escaping @Sendable (URLRequest) async throws -> Data) {
        self.token = token
        self.fetch = fetch
    }

    /// Bot tokens are "digits:letters". Checked before anything goes out.
    public static func looksLikeToken(_ text: String) -> Bool {
        let parts = text.split(separator: ":", maxSplits: 1)
        return parts.count == 2 && parts[0].allSatisfy(\.isNumber) && parts[1].count >= 20
            && parts[1].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }

    private func request(_ method: String, _ body: [String: Any], timeout: TimeInterval = 20) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.telegram.org/bot\(token)/\(method)")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = timeout
        return request
    }

    private func result(_ data: Data) throws -> Any {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TelegramError.failed("Telegram sent something Muster could not read.")
        }
        guard object["ok"] as? Bool == true else {
            if object["error_code"] as? Int == 401 || object["error_code"] as? Int == 404 { throw TelegramError.badToken }
            throw TelegramError.failed(object["description"] as? String ?? "Telegram said no.")
        }
        return object["result"] ?? NSNull()
    }

    /// The bot's username.
    public func me() async throws -> String {
        let me = try result(await fetch(request("getMe", [:]))) as? [String: Any]
        guard let name = me?["username"] as? String else { throw TelegramError.badToken }
        return name
    }

    /// Waits up to `wait` seconds for messages after `offset`.
    public func updates(after offset: Int, wait: Int = 25) async throws -> [Update] {
        let body: [String: Any] = ["offset": offset, "timeout": wait, "allowed_updates": ["message"]]
        let list = try result(await fetch(request("getUpdates", body, timeout: TimeInterval(wait + 15)))) as? [[String: Any]] ?? []
        return list.compactMap { item in
            guard let id = item["update_id"] as? Int else { return nil }
            let message = item["message"] as? [String: Any]
            let chat = message?["chat"] as? [String: Any]
            guard let chatID = (chat?["id"] as? NSNumber)?.int64Value else {
                // Something that is not a message still moves the offset on.
                return Update(id: id, chatID: 0, isPrivate: false, text: nil)
            }
            return Update(id: id, chatID: chatID, isPrivate: chat?["type"] as? String == "private", text: message?["text"] as? String)
        }
    }

    /// Sends text, in several messages when it is long.
    public func send(_ text: String, to chatID: Int64) async throws {
        var rest = Substring(text)
        repeat {
            let piece = rest.prefix(TelegramLink.messageLimit)
            rest = rest.dropFirst(piece.count)
            _ = try result(await fetch(request("sendMessage", ["chat_id": chatID, "text": String(piece)])))
        } while !rest.isEmpty
    }
}
