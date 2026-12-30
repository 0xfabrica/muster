import Foundation

/// Something a teammate wrote for the person to send: shown as a card they can edit, open in
/// Mail, copy or discard. A teammate never sends a draft itself; that is the person's click.
public struct Draft: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case email, message }
    public enum Status: String, Codable, Sendable { case ready, opened, copied, discarded, sent }

    public var kind: Kind
    public var to: [String]
    public var cc: [String]
    public var subject: String
    public var body: String
    /// For a message: where it goes ("#launch on Slack"), in the teammate's words.
    public var channel: String?
    public var replyToPost: XPost?

    public var isXDraft: Bool {
        kind == .message && (replyToPost != nil || channel?.lowercased() == "x")
    }

    /// Keep a link to the original post, never an arbitrary URL or a draft in a query string.
    public struct XPost: Codable, Equatable, Sendable {
        public let handle: String
        public let id: String
        public let excerpt: String?
        public var displayName: String?
        public var verified: Bool?
        public var postedAt: Date?
        public var photo: Data?

        public init?(url: String, excerpt: String? = nil) {
            guard let input = URLComponents(string: url), input.scheme == "https",
                  ["x.com", "www.x.com", "twitter.com", "www.twitter.com"].contains(input.host?.lowercased() ?? ""),
                  input.user == nil, input.password == nil, input.port == nil else { return nil }
            let parts = input.percentEncodedPath.split(separator: "/")
            guard parts.count == 3, parts[1] == "status" else { return nil }
            handle = String(parts[0])
            id = String(parts[2])
            self.excerpt = excerpt.map { String($0.prefix(600)) }
            guard link != nil else { return nil }
        }

        public func age(at now: Date) -> String? {
            guard let postedAt else { return nil }
            let seconds = max(0, now.timeIntervalSince(postedAt))
            if seconds < 60 { return "now" }
            if seconds < 3600 { return "\(Int(seconds / 60))m" }
            if seconds < 86400 { return "\(Int(seconds / 3600))h" }
            return postedAt.formatted(.dateTime.month(.abbreviated).day())
        }

        public var link: URL? {
            guard (1...15).contains(handle.utf8.count),
                  handle.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }),
                  id.first != "0", id.utf8.allSatisfy({ (48...57).contains($0) }), UInt64(id) != nil else { return nil }
            return URL(string: "https://x.com/\(handle)/status/\(id)")
        }
    }
    public var status: Status
    /// The person's mailbox or X handle it went out from, once sent from Muster.
    public var sentFrom: String?
    public var sentPhoto: Data?
    /// The live post URL returned by X API v2 once published from Muster.
    public var publishedURL: String?

    public init(
        kind: Kind = .email, to: [String] = [], cc: [String] = [], subject: String = "",
        body: String, channel: String? = nil, status: Status = .ready
    ) {
        self.kind = kind
        self.to = to
        self.cc = cc
        self.subject = subject
        self.body = body
        self.channel = channel
        self.status = status
    }

    /// How the draft reads back to the model in later turns.
    public var transcript: String {
        let what = kind == .email
            ? "an email to \(to.isEmpty ? "someone" : to.joined(separator: ", "))\(subject.isEmpty ? "" : " (\"\(subject)\")")"
            : "a message\(channel.map { " for \($0)" } ?? "")"
        let outcome = switch status {
        case .ready: "It is waiting for them."
        case .opened: "They opened it in Mail to send."
        case .copied: "They copied it."
        case .discarded: "They discarded it."
        case .sent:
            if isXDraft {
                publishedURL.map { "They posted it on X (\($0))." } ?? "They posted it on X from \(sentFrom ?? "their account")."
            } else {
                "They sent it from \(sentFrom ?? "their mailbox")."
            }
        }
        let source = replyToPost?.link.map { " in reply to " + $0.absoluteString } ?? ""
        return "[I drafted \(what)\(source) for the person. \(outcome)]\n\(body)"
    }

    /// Addresses from a comma- or semicolon-separated line, trimmed, empties dropped.
    public static func addresses(_ line: String) -> [String] {
        line.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// A mailto: link with every field, for opening the draft in the person's mail app.
    public var mailtoURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = to.joined(separator: ",")
        var items: [URLQueryItem] = []
        if !cc.isEmpty { items.append(URLQueryItem(name: "cc", value: cc.joined(separator: ","))) }
        if !subject.isEmpty { items.append(URLQueryItem(name: "subject", value: subject)) }
        items.append(URLQueryItem(name: "body", value: body))
        components.queryItems = items
        return components.url
    }
}

/// A local workspace image shown as a visual thumbnail inside a choice card or message.
public struct MediaPreview: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var caption: String?

    public init(path: String, caption: String? = nil) {
        self.path = path
        self.caption = caption
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif", "bmp"]

    /// A picture a teammate named, as an absolute path, or nil when it is not an existing image
    /// file inside `root` (relative paths resolve against `root`; `..` and links cannot leave it).
    public static func resolved(path rawPath: String, caption rawCaption: String?, in root: URL) -> MediaPreview? {
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path))
            .standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.path.hasPrefix(base.path + "/"),
              imageExtensions.contains(candidate.pathExtension.lowercased()),
              FileManager.default.fileExists(atPath: candidate.path)
        else { return nil }
        let caption = rawCaption?.trimmingCharacters(in: .whitespacesAndNewlines)
        return MediaPreview(path: candidate.path, caption: (caption?.isEmpty == false) ? caption : nil)
    }
}

/// A question a teammate asks with options, answered by picking instead of typing.
public struct Choice: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case answered
        case superseded
        case closed
    }

    /// Optional short id used to recognize when the teammate re-asks the same decision.
    public var id: String?
    public var question: String
    /// Optional short context shown under the question.
    public var summary: String?
    public var options: [String]
    /// Several options may be picked; otherwise exactly one.
    public var multiple: Bool
    /// Lets the person type a custom reply right in the card ("Other…").
    public var allowOther: Bool
    /// What the person picked, by index; nil until they answer.
    public var picked: [Int]?
    /// Free-text answer from "Other…" or a typed message that settled this card.
    public var customAnswer: String?
    /// Explicit lifecycle state once resolved, superseded, or closed.
    public var status: Status?
    /// Optional pictures of what is being decided, shown as thumbnails above the options (max 6).
    public var images: [MediaPreview]?
    /// Optional picture per option, aligned with `options`.
    public var optionImages: [MediaPreview?]?

    public init(
        id: String? = nil,
        question: String,
        summary: String? = nil,
        options: [String],
        multiple: Bool = false,
        allowOther: Bool = false,
        picked: [Int]? = nil,
        customAnswer: String? = nil,
        status: Status? = nil,
        images: [MediaPreview]? = nil,
        optionImages: [MediaPreview?]? = nil
    ) {
        self.id = id
        self.question = question
        self.summary = summary
        self.options = options
        self.multiple = multiple
        self.allowOther = allowOther
        self.picked = picked
        self.customAnswer = customAnswer
        self.status = status
        self.images = images
        self.optionImages = optionImages
    }

    private enum CodingKeys: String, CodingKey {
        case id, question, summary, options, multiple, allowOther, picked, customAnswer, status, images, optionImages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        question = try container.decode(String.self, forKey: .question)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        options = try container.decode([String].self, forKey: .options)
        multiple = try container.decodeIfPresent(Bool.self, forKey: .multiple) ?? false
        allowOther = try container.decodeIfPresent(Bool.self, forKey: .allowOther) ?? false
        picked = try container.decodeIfPresent([Int].self, forKey: .picked)
        customAnswer = try container.decodeIfPresent(String.self, forKey: .customAnswer)
        status = try container.decodeIfPresent(Status.self, forKey: .status)
        images = try container.decodeIfPresent([MediaPreview].self, forKey: .images)
        optionImages = try container.decodeIfPresent([MediaPreview?].self, forKey: .optionImages)
    }

    /// True once the person answered (by pick or text), or the teammate replaced or closed it.
    public var isSettled: Bool {
        picked != nil || customAnswer != nil || status != nil
    }

    /// Short human-readable summary of what was chosen or how the card closed.
    public var resolvedLabel: String {
        switch status {
        case .superseded: return "Replaced"
        case .closed: return "Closed"
        case .answered, nil:
            if let picked, !picked.isEmpty { return answer(for: picked) }
            if let customAnswer, !customAnswer.isEmpty { return customAnswer }
            return "Answered"
        }
    }

    /// The person's answer as the message the teammate reads.
    public func answer(for picks: [Int]) -> String {
        picks.sorted().compactMap { options.indices.contains($0) ? options[$0] : nil }.joined(separator: "; ")
    }

    /// How the card reads back to the model in later turns.
    public var transcript: String {
        var base = "[I asked: \(question) Options: \(options.joined(separator: " | "))]"
        if status == .superseded { base += " [Replaced by a newer question]" }
        else if status == .closed { base += " [Closed]" }
        return base
    }
}
