import Foundation

/// A pull-request merge/ship approval card a teammate posts in its chat.
/// Tracks the person's decision and follows the PR's live state on GitHub so merged PRs fold to Shipped automatically.
public struct ShipPR: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pending
        case approved
        case denied
        case changesRequested
        case superseded
        case shipped
        case closed
    }

    /// Repository as `owner/name`.
    public var repo: String
    /// Pull request number.
    public var number: Int
    /// Pull request title (defaults to `owner/name#number`).
    public var title: String
    /// Short one-sentence summary of what shipping it does.
    public var summary: String?
    /// Head commit SHA asked about (7–40 hex characters).
    public var sha: String?
    public var status: Status
    /// Short note for changes requested or superseded head SHA.
    public var note: String?
    /// Last time GitHub was checked for merged/closed status.
    public var lastCheckedAt: Date?

    public init(
        repo: String,
        number: Int,
        title: String? = nil,
        summary: String? = nil,
        sha: String? = nil,
        status: Status = .pending,
        note: String? = nil,
        lastCheckedAt: Date? = nil
    ) {
        self.repo = repo
        self.number = number
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (cleanTitle?.isEmpty == false) ? cleanTitle! : "\(repo)#\(number)"
        let cleanSummary = summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = (cleanSummary?.isEmpty == false) ? cleanSummary : nil
        self.sha = Self.cleanSHA(sha)
        self.status = status
        self.note = note
        self.lastCheckedAt = lastCheckedAt
    }

    public var slug: String { "\(repo)#\(number)" }

    public var shortSHA: String? {
        sha.map { String($0.prefix(7)) }
    }

    public var url: URL? {
        URL(string: "https://github.com/\(repo)/pull/\(number)")
    }

    public var reference: GitHubPR.Reference? {
        let parts = repo.split(separator: "/")
        guard parts.count == 2, number > 0 else { return nil }
        return GitHubPR.Reference(owner: String(parts[0]), repo: String(parts[1]), number: number)
    }

    /// Still waiting on the person's decision.
    public var isWaiting: Bool { status == .pending }

    /// Settled in the chat (buttons gone, folds to a compact pill).
    public var isSettled: Bool { status != .pending }

    /// No longer needs periodic GitHub polling.
    public var isTerminal: Bool {
        status == .shipped || status == .closed || status == .superseded
    }

    /// How the card reads back to the model in later turns.
    public var transcript: String {
        let shaPart = shortSHA.map { " @\($0)" } ?? ""
        let outcome: String = switch status {
        case .pending: "Waiting for approval."
        case .approved: "Approved by the person."
        case .denied: "Denied by the person."
        case .changesRequested: note.map { "Changes requested: \($0)" } ?? "Changes requested."
        case .superseded: note ?? "Superseded by a newer commit."
        case .shipped: "Shipped (merged on GitHub)."
        case .closed: "Closed on GitHub."
        }
        return "[Ship PR \(slug)\(shaPart): \(title). \(outcome)]"
    }

    /// Validates a 7–40 hex SHA string.
    public static func cleanSHA(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (7...40).contains(trimmed.count),
              trimmed.allSatisfy({ $0.isHexDigit })
        else { return nil }
        return trimmed
    }

    /// Extracts meaningful topic words (3+ chars, excluding common stop words) for feedback matching.
    public static func topicWords(in text: String) -> Set<String> {
        let stop: Set<String> = [
            "the", "and", "for", "that", "this", "with", "from", "have", "will", "would",
            "should", "could", "about", "into", "your", "when", "then", "than", "just",
            "like", "only", "also", "been", "being", "make", "need", "needs", "want",
            "please", "look", "looks", "good", "ship", "merge", "approve", "pull", "request",
        ]
        let parts: [Substring] = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let tokens = parts
            .map { word -> String in
                let s = String(word)
                if s.count > 4, s.hasSuffix("s"), !s.hasSuffix("ss") {
                    return String(s.dropLast())
                }
                return s
            }
            .filter { $0.count >= 3 && !stop.contains($0) }
        return Set(tokens)
    }

    /// How many trailing messages a typed "ship it" / "ship all" can reach: the same pending cards
    /// "Waiting for you" and keyboard triage show, never a card scrolled far out of view.
    public static let typedApprovalWindow = 30

    /// Lowercased, trimmed, with macOS's typographic apostrophes made plain ("Don’t" → "don't").
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The reply without trailing ".", "!" or spaces, for matching whole phrases.
    private static func phrase(_ text: String) -> String {
        normalized(text).trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
    }

    private static func words(in text: String) -> [String] {
        normalized(text)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
            .map(String.init)
    }

    /// True when a reply says no or not yet anywhere in it ("please don't merge #12 yet",
    /// "hold #12", "not #12 until QA"). Such a reply never approves a card.
    public static func hasNegationOrHedge(_ text: String) -> Bool {
        let lower = normalized(text)
        if lower.contains("?") { return true }
        let blockers: Set<String> = [
            "no", "not", "nope", "nah", "never", "dont", "wont", "cant", "cannot",
            "wait", "hold", "stop", "deny", "denied", "reject", "cancel", "except", "without",
            "but", "after", "before", "until", "unless", "once", "if", "later", "yet",
        ]
        return words(in: lower).contains { blockers.contains($0) || $0.hasSuffix("n't") }
    }

    /// An explicit refusal of the named PR ("no on #244", "deny #244", "don’t ship #244").
    public static func isExplicitDenial(_ text: String) -> Bool {
        let lower = normalized(text)
        return ["no on ", "deny ", "don't ship", "dont ship", "do not ship", "don't merge", "dont merge", "do not merge", "reject "]
            .contains { lower.hasPrefix($0) }
    }

    /// An approval of the PRs a reply names: an approval word and nothing that says no or not yet.
    public static func isNamedApproval(_ text: String) -> Bool {
        guard !hasNegationOrHedge(text) else { return false }
        let tokens = Set(words(in: text))
        return !tokens.isDisjoint(with: ["ship", "approve", "approved", "merge", "lgtm"])
    }

    /// Returns whether a typed reply is, as a whole, a batch approval ("ship all", "approve them
    /// all"). A sentence that only starts that way ("ship all of the copy changes in one PR") is not.
    public static func isBatchApproval(_ text: String) -> Bool {
        let exact: Set<String> = [
            "ship all", "ship it all", "ship them all", "ship all of them",
            "approve all", "approve them all", "approve all of them",
            "merge all", "merge them all", "merge all of them",
            "lgtm, ship all", "lgtm ship all", "ok, ship all", "ok ship all",
            "yes, ship all", "yes ship all", "looks good, ship all",
        ]
        return exact.contains(phrase(text))
    }

    /// Returns whether a typed reply is a plain single-PR approval ("ship it", "lgtm", "approve", etc.).
    public static func isBareApproval(_ text: String) -> Bool {
        let exact: Set<String> = [
            "ship it", "ship", "approve", "approved", "lgtm", "lgtm, ship it",
            "ok, ship it", "ok ship it", "merge it", "ok, merge it", "go ahead and merge",
            "go ahead and ship", "looks good, ship it",
        ]
        return exact.contains(phrase(text))
    }

    /// Extracts PR numbers explicitly mentioned in a reply (`#244`, `owner/repo#244`, `ship 244`).
    public static func mentionedPRNumbers(in text: String) -> Set<Int> {
        var numbers: Set<Int> = []
        let patterns = [
            #"#([0-9]+)\b"#,
            #"/pull/([0-9]+)\b"#,
            #"\b(?:ship|approve|merge|pr)\s+#?([0-9]+)\b"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if match.numberOfRanges >= 2,
                   let range = Range(match.range(at: 1), in: text),
                   let number = Int(text[range]), number > 0 {
                    numbers.insert(number)
                }
            }
        }
        return numbers
    }
}
