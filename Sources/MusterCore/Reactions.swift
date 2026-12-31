import Foundation

/// An emoji left on a message, by the person (`author` nil) or by a teammate.
public struct Reaction: Codable, Equatable, Hashable, Sendable {
    public var emoji: String
    public var author: UUID?

    public init(emoji: String, author: UUID? = nil) {
        self.emoji = emoji
        self.author = author
    }

    /// The few the person picks from on hover. A teammate may use any single emoji.
    public static let quick = ["👍", "❤️", "😂", "🎉", "👀", "🙏"]

    /// One emoji and nothing else, so a reaction never carries words.
    public static func isEmoji(_ text: String) -> Bool {
        guard text.count == 1, let first = text.unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && text.unicodeScalars.count > 1)
    }
}

/// The message a reply answers, kept as it read then so it survives a cleared conversation.
public struct Quote: Codable, Equatable, Sendable {
    public var messageID: UUID
    /// Who wrote it, as the interface names them: a teammate's name, or "you".
    public var author: String
    public var text: String

    public init(messageID: UUID, author: String, text: String) {
        self.messageID = messageID
        self.author = author
        self.text = Quote.clip(text)
    }

    static let limit = 280

    /// The first lines as plain words, enough to know which message it was: bullets, headings
    /// and emphasis marks go, and the lines run on.
    static func clip(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines).map { line -> String in
            var line = line.trimmingCharacters(in: .whitespaces)
            for marker in ["- ", "* ", "• ", "> "] where line.hasPrefix(marker) { line.removeFirst(marker.count) }
            while line.hasPrefix("#") { line.removeFirst() }
            return line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
        let flat = lines.filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}

extension ChatMessage {
    /// Adds the emoji from this author, or takes it away if it is already there.
    public mutating func toggleReaction(_ emoji: String, author: UUID? = nil) {
        var list = reactions ?? []
        let reaction = Reaction(emoji: emoji, author: author)
        if let index = list.firstIndex(of: reaction) {
            list.remove(at: index)
        } else {
            list.append(reaction)
        }
        reactions = list.isEmpty ? nil : list
    }

    /// The emoji on this message, each once, in the order they were first left.
    public var reactionEmoji: [String] {
        var seen: [String] = []
        for reaction in reactions ?? [] where !seen.contains(reaction.emoji) {
            seen.append(reaction.emoji)
        }
        return seen
    }
}

/// A conversation as it is drawn: messages one by one, except runs of quiet tool steps
/// (reading, looking in folders, checking git, commands that ran) that fold into one row the
/// person can open.
public enum TimelineRow: Identifiable, Equatable, Sendable {
    public struct Page: Sendable {
        public let rows: [TimelineRow]
        public let total: Int
    }

    case message(ChatMessage)
    case steps([ChatMessage])
    /// Two or more handoffs in a row: work passed from teammate to teammate (ADR 0028).
    case chain([ChatMessage])
    case postDrafts([ChatMessage])

    public var id: UUID {
        switch self {
        case let .message(message): message.id
        case let .steps(steps), let .chain(steps), let .postDrafts(steps): steps[0].id
        }
    }

    /// Whether this row shows the message.
    public func contains(_ id: UUID) -> Bool {
        switch self {
        case let .message(message): message.id == id
        case let .steps(steps), let .chain(steps), let .postDrafts(steps): steps.contains { $0.id == id }
        }
    }

    /// The message whose time and speaker the row stands for.
    public var first: ChatMessage {
        switch self {
        case let .message(message): message
        case let .steps(steps), let .chain(steps), let .postDrafts(steps): steps[0]
        }
    }

    /// How many handoffs in a row make a chain.
    public static let chainsFrom = 2

    /// How many quiet steps in a row it takes to fold them.
    public static let foldsFrom = 3

    /// `live`: the last turn is still going. A step the person allowed in it stays out of the
    /// fold until the turn ends, so the card they answered turns into a line where it was.
    public static func rows(_ messages: [ChatMessage], live: Bool = false) -> [TimelineRow] {
        makeRows(messages, live: live, retaining: nil).rows
    }

    /// Builds only the visible suffix for chat rendering. Older rows still count toward the
    /// Show earlier control, but do not need temporary row values on every streaming update.
    public static func page(_ messages: [ChatMessage], limit: Int, live: Bool = false) -> Page {
        let result = makeRows(messages, live: live, retaining: max(0, limit))
        return Page(rows: result.rows, total: result.total)
    }

    /// Connector calls that failed and then worked before the person spoke again: the teammate fixed
    /// them itself, so they need nobody and fold with the steps around them.
    private static func recoveredCalls(in messages: [ChatMessage]) -> Set<UUID> {
        var worked: Set<String> = []
        var recovered: Set<UUID> = []
        for message in messages.reversed() {
            if message.role == .user { worked.removeAll(); continue }
            guard let activity = message.activity, activity.kind == .connector else { continue }
            let tool = "\(activity.app ?? "")\u{0}\(activity.subject)"
            if activity.status == .done { worked.insert(tool) }
            if activity.status == .failed, worked.contains(tool) { recovered.insert(message.id) }
        }
        return recovered
    }

    private static func makeRows(
        _ messages: [ChatMessage],
        live: Bool,
        retaining limit: Int?
    ) -> (rows: [TimelineRow], total: Int) {
        let turnStart = live ? (messages.lastIndex { $0.role == .user }.map { $0 + 1 } ?? 0) : messages.count
        var rows: [TimelineRow] = []
        var oldestSlot = 0
        var total = 0
        var run: [ChatMessage] = []
        var handoffs: [ChatMessage] = []
        var posts: [ChatMessage] = []
        func append(_ row: TimelineRow) {
            total += 1
            guard let limit else {
                rows.append(row)
                return
            }
            guard limit > 0 else { return }
            if rows.count < limit {
                rows.append(row)
            } else {
                rows[oldestSlot] = row
                oldestSlot = (oldestSlot + 1) % limit
            }
        }
        func flush() {
            if run.count >= foldsFrom {
                append(.steps(run))
            } else {
                for message in run { append(.message(message)) }
            }
            run = []
        }
        func flushHandoffs() {
            if handoffs.count >= chainsFrom {
                append(.chain(handoffs))
            } else {
                for message in handoffs { append(.message(message)) }
            }
            handoffs = []
        }
        func flushPosts() {
            if posts.count > 1 { append(.postDrafts(posts)) }
            else if let post = posts.first { append(.message(post)) }
            posts = []
        }
        let recovered = recoveredCalls(in: messages)
        for (index, message) in messages.enumerated() {
            if message.draft?.isXDraft == true {
                flush()
                flushHandoffs()
                posts.append(message)
                continue
            }
            if !posts.isEmpty { flushPosts() }
            let held = index >= turnStart && message.activity?.asked == true
            if message.activity?.folds == true || recovered.contains(message.id), !held {
                flushHandoffs()
                if run.last?.activity?.desktopHistoryApp != message.activity?.desktopHistoryApp { flush() }
                run.append(message)
            } else if message.handoff != nil {
                flush()
                handoffs.append(message)
            } else {
                flush()
                flushHandoffs()
                append(.message(message))
            }
        }
        flush()
        flushHandoffs()

        flushPosts()

        // The ring contains the newest rows, split at the slot that would be overwritten next.
        if let limit, limit > 0, rows.count == limit, oldestSlot > 0 {
            return (Array(rows[oldestSlot...]) + Array(rows[..<oldestSlot]), total)
        }
        return (rows, total)
    }
}

extension Activity {
    /// Work that only looks or notes something down and has not failed. Shown as one quiet line,
    /// and folded with its neighbours.
    public var isQuiet: Bool {
        let quiet: Bool = switch kind {
        case .read, .write, .list, .search, .git, .remember, .forget, .schedule, .unschedule, .skill, .backup: true
        case .macApp, .google: arguments == nil
        case .openApps: true
        // A post in a room stays a card of its own: it is the proof that the team was told.
        case .command, .web, .edit, .connector, .lookAt, .operate, .handOver, .loginRequest, .fillLogin, .fillCard, .fillAddress, .roomPost, .picture, .cloudComputer: false
        }
        // The line that says a job ended is one quiet line; its card above holds the output.
        if jobLine == true { return true }
        // One in a remote workspace says where it runs, and asks, on a card of its own until it is done.
        if remote != nil, status != .done { return false }
        return quiet && status != .failed
    }

    /// Whether it joins a run of folded steps: the quiet ones, and commands, page reads and connector calls that
    /// ran or are running. A command waiting for a yes stays out, and so does one that failed or
    /// runs in the background, so nothing that needs the person hides in a fold.
    public var folds: Bool {
        if status == .done, desktopHistoryApp != nil { return true }
        // What it made is the point of the step.
        if files?.isEmpty == false { return false }
        // A new routine is news: it stays in view.
        if kind == .schedule { return false }
        if isQuiet { return true }
        return (kind == .command || kind == .web || kind == .connector) && jobID == nil && (status == .running || status == .done)
    }

    /// A command as its line shows it: without a leading `cd` into the folder it already runs in,
    /// which some models put in front of every command.
    public static func command(_ command: String, shownIn root: URL) -> String {
        var rest = Substring(command.drop { $0 == " " })
        guard rest.hasPrefix("cd ") else { return command }
        rest = rest.dropFirst(3).drop { $0 == " " }
        let folder: Substring
        if let quote = rest.first, quote == "\"" || quote == "'" {
            guard let end = rest.dropFirst().firstIndex(of: quote) else { return command }
            folder = rest[rest.index(after: rest.startIndex)..<end]
            rest = rest[rest.index(after: end)...]
        } else {
            let end = rest.firstIndex { $0 == " " || $0 == ";" || $0 == "&" } ?? rest.endIndex
            folder = rest[..<end]
            rest = rest[end...]
        }
        let path = NSString(string: String(folder)).expandingTildeInPath
        let same = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            == root.resolvingSymlinksInPath().standardizedFileURL.path
        rest = rest.drop { $0 == " " }
        for joint in ["&&", ";"] where rest.hasPrefix(joint) {
            let shown = rest.dropFirst(joint.count).trimmingCharacters(in: .whitespaces)
            return same && !shown.isEmpty ? shown : command
        }
        return command
    }

    /// One line for a run of steps: "Read 3 files, looked in 6 folders and checked git twice".
    public static func summary(of activities: [Activity]) -> String {
        var counts: [(verb: String, one: String, many: String, count: Int)] = []
        func add(_ verb: String, _ one: String, _ many: String) {
            if let index = counts.firstIndex(where: { $0.verb == verb && $0.one == one }) {
                counts[index].count += 1
            } else {
                counts.append((verb, one, many, 1))
            }
        }
        for activity in activities {
            switch activity.kind {
            case .read: add("read", "a file", "files")
            case .write: add("wrote", "a file", "files")
            case .edit: add("edited", "a file", "files")
            case .list: add("looked in", "a folder", "folders")
            case .search: add("searched", "once", "times")
            case .git: add("checked", "git", "git")
            case .remember: add("noted", "a fact", "facts")
            case .forget: add("forgot", "a fact", "facts")
            case .schedule, .unschedule: add("changed", "a routine", "routines")
            case .skill: add("followed", "a skill", "skills")
            case .macApp, .google: add("looked at", activity.app ?? "an app", activity.app ?? "apps")
            case .command: add("ran", "a command", "commands")
            case .web: add("read", "a page", "pages")
            case .connector: add("used", activity.app ?? "an app", activity.app ?? "apps")
            case .openApps: add("checked", "the open apps", "the open apps")
            case .lookAt: add("looked at", activity.app ?? "an app", activity.app ?? "apps")
            case .loginRequest: add("asked for", "a login", "logins")
            case .fillLogin: add("filled", "a login", "logins")
            case .fillCard: add("filled", "a card", "cards")
            case .fillAddress: add("filled", "an address", "addresses")
            case .backup: add("switched to", activity.subject, activity.subject)
            case .picture: add("made", "a picture", "pictures")
            case .roomPost: add("posted in", activity.app ?? "a room", activity.app ?? "rooms")
            case .cloudComputer: add("used", "a cloud computer", "cloud computers")
            case .handOver: add("handed over", activity.app ?? "an app", activity.app ?? "apps")
            case .operate: add("took", "a step in \(activity.app ?? "an app")", "steps in \(activity.app ?? "apps")")
            }
        }
        let parts = counts.map { item -> String in
            if item.count == 1 { return "\(item.verb) \(item.one)" }
            // "checked git twice", "looked at Calendar 3 times": the noun does not count.
            if item.one == item.many { return "\(item.verb) \(item.one) \(item.count == 2 ? "twice" : "\(item.count) times")" }
            if item.one == "once" { return "\(item.verb) \(item.count) times" }
            return "\(item.verb) \(item.count) \(item.many)"
        }
        guard var sentence = ListFormat.and(parts) else { return "" }
        sentence = sentence.prefix(1).uppercased() + sentence.dropFirst()
        return sentence
    }
}

enum ListFormat {
    /// "a, b and c".
    static func and(_ parts: [String]) -> String? {
        switch parts.count {
        case 0: nil
        case 1: parts[0]
        default: parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        }
    }
}

extension Activity {
    /// Only ordinary window reads and input events belong in the compact history.
    /// Capture and transfer consent must retain their own destination and scope.
    public var desktopHistoryApp: String? {
        guard status == .done || status == .failed || status == .denied,
              kind == .operate || kind == .lookAt,
              desktopConsent == nil || desktopConsent?.purpose == .readWindow else { return nil }
        return desktopConsent?.appName ?? app
    }

    public var desktopHistoryLabel: String {
        let line = kind == .lookAt ? desktopConsent?.windowTitle ?? subject : subject
        let prefix = String(line.prefix(512)).components(separatedBy: "https://").first ?? ""
        var text = prefix.components(separatedBy: "http://").first ?? ""
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name = desktopHistoryApp {
            text = text.components(separatedBy: " - " + name).first ?? text
            if text == name { text = "" }
        }
        if text.contains("“") && !text.contains("”") { text += "”" }
        if kind == .lookAt { return text.isEmpty ? "Read window" : "Read · " + text }
        return text.isEmpty ? "App action" : text
    }
}
