import Foundation

/// One step of an answer on its time axis: a call to a brain, a tool, a handoff, or the time
/// spent waiting for the person's OK.
public struct TimelineSpan: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case brain, tool, handoff, waiting }

    public let id: UUID
    public var kind: Kind
    /// Who took the step: the teammate asked, or one it handed work to.
    public var agentID: UUID
    /// 0 for the teammate asked, 1 for one it handed to, and so on.
    public var depth: Int
    /// "DeepSeek V3", "read_file", "Ask Fleet", "Your OK".
    public var title: String
    /// The file, command or address a tool was given; empty for the rest.
    public var detail: String
    public var start: Date
    /// When a brain sent its first word, thought or tool call.
    public var firstWord: Date?
    public var end: Date?
    public var usage: TokenUsage?
    public var failed = false

    public func duration(now: Date) -> TimeInterval { (end ?? now).timeIntervalSince(start) }
    /// How long a brain kept the person waiting before anything came back.
    public var untilFirstWord: TimeInterval? { firstWord.map { $0.timeIntervalSince(start) } }
}

/// One answer laid out in time, from the moment a teammate starts to its last word: every brain
/// call, tool and handoff it took, the handoffs' own steps inside them. Kept in memory for the
/// latest answers only, never saved (ADR 0046).
public struct AnswerTimeline: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let agentID: UUID
    public let start: Date
    public var end: Date?
    public var spans: [TimelineSpan] = []
    /// The replies this answer wrote, at any depth, so each of them can open it.
    public var messageIDs: Set<UUID> = []

    public func duration(now: Date) -> TimeInterval {
        (end ?? spans.compactMap(\.end).max().map { max($0, now) } ?? now).timeIntervalSince(start)
    }

    /// The step that took longest, the one worth looking at first. A handoff holds its teammate's
    /// own steps and waiting holds the person, so neither is ever the answer, and a tool that
    /// waited for an OK counts only its own work.
    public func slowest(now: Date) -> TimelineSpan? {
        let candidates = spans.filter { $0.kind == .brain || $0.kind == .tool }
        guard candidates.count > 1 else { return nil }
        return candidates.max { working($0, now: now) < working($1, now: now) }
    }

    /// A step's time less the person's part of it.
    public func working(_ span: TimelineSpan, now: Date) -> TimeInterval {
        let end = span.end ?? now
        let waited = spans.filter { $0.kind == .waiting && $0.agentID == span.agentID }.reduce(0.0) { sum, wait in
            sum + max(0, min(end, wait.end ?? now).timeIntervalSince(max(span.start, wait.start)))
        }
        return max(0, span.duration(now: now) - waited)
    }

    /// Every brain call's count, added up.
    public var usage: TokenUsage {
        spans.compactMap(\.usage).reduce(TokenUsage(), +)
    }

    /// Time by kind of step, counting only the teammate asked: a handoff's inner steps are
    /// already inside its own bar.
    public func time(in kind: TimelineSpan.Kind, now: Date) -> TimeInterval {
        spans.filter { $0.kind == kind && $0.depth == 0 }.reduce(0) { $0 + $1.duration(now: now) }
    }
}

/// The latest answers' timelines, newest last.
public struct TimelineLog: Equatable, Sendable {
    /// Enough for "why was that slow" on anything in view; older ones drop off.
    public static let kept = 40
    public private(set) var timelines: [AnswerTimeline] = []

    public init() {}

    public func timeline(_ id: UUID) -> AnswerTimeline? {
        timelines.first { $0.id == id }
    }

    /// The answer that wrote this message, if it is still kept.
    public func timeline(containing messageID: UUID) -> AnswerTimeline? {
        timelines.last { $0.messageIDs.contains(messageID) }
    }

    public mutating func begin(agentID: UUID, at date: Date) -> UUID {
        let timeline = AnswerTimeline(id: UUID(), agentID: agentID, start: date)
        timelines.append(timeline)
        if timelines.count > Self.kept { timelines.removeFirst(timelines.count - Self.kept) }
        return timeline.id
    }

    public mutating func finish(_ id: UUID, at date: Date) {
        update(id) { timeline in
            timeline.end = date
            // Anything left open was cut short by a stop.
            for index in timeline.spans.indices where timeline.spans[index].end == nil {
                timeline.spans[index].end = date
            }
        }
    }

    @discardableResult
    public mutating func open(
        _ kind: TimelineSpan.Kind, in id: UUID, agentID: UUID, depth: Int, title: String, detail: String = "", at date: Date
    ) -> UUID {
        let span = TimelineSpan(id: UUID(), kind: kind, agentID: agentID, depth: depth, title: title, detail: detail, start: date)
        update(id) { $0.spans.append(span) }
        return span.id
    }

    public mutating func firstWord(_ spanID: UUID, in id: UUID, at date: Date) {
        updateSpan(spanID, in: id) { if $0.firstWord == nil { $0.firstWord = date } }
    }

    public mutating func count(_ usage: TokenUsage, for spanID: UUID, in id: UUID) {
        updateSpan(spanID, in: id) { $0.usage = ($0.usage ?? TokenUsage()) + usage }
    }

    public mutating func close(_ spanID: UUID, in id: UUID, at date: Date, failed: Bool = false) {
        updateSpan(spanID, in: id) { span in
            span.end = date
            span.failed = failed
        }
    }

    public mutating func wrote(_ messageID: UUID, in id: UUID) {
        update(id) { $0.messageIDs.insert(messageID) }
    }

    private mutating func update(_ id: UUID, _ change: (inout AnswerTimeline) -> Void) {
        guard let index = timelines.lastIndex(where: { $0.id == id }) else { return }
        change(&timelines[index])
    }

    private mutating func updateSpan(_ spanID: UUID, in id: UUID, _ change: (inout TimelineSpan) -> Void) {
        update(id) { timeline in
            guard let index = timeline.spans.lastIndex(where: { $0.id == spanID }) else { return }
            change(&timeline.spans[index])
        }
    }

    /// The one thing a tool call was about, for its bar: a file, a command, an address, a query.
    public static func detail(of call: ToolCall) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? [String: Any] else { return "" }
        for key in ["path", "command", "url", "query", "teammate", "tool", "name", "title", "subject", "app"] {
            if let value = object[key] as? String, !value.isEmpty {
                let line = value.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? value
                return key == "path" ? (line as NSString).lastPathComponent : String(line.prefix(80))
            }
        }
        return ""
    }
}
