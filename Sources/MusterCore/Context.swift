import Foundation

/// How much a model can read at once, in tokens (ADR 0039). Conservative on purpose: a window
/// set too small compacts a little early; one set too large fails a request.
public enum ContextWindows {
    /// For a model Muster does not know.
    public static let fallback = 128_000

    /// Model families, most specific first. Matched on the start of the model id, after any
    /// "vendor/" prefix a router adds.
    static let families: [(prefix: String, window: Int)] = [
        ("claude", 200_000),
        ("gpt-4.1", 1_000_000),
        ("gpt-5", 400_000),
        ("gpt-4o", 128_000),
        ("gpt-oss", 128_000),
        ("o3", 200_000),
        ("o4", 200_000),
        ("gemini", 1_000_000),
        ("grok-4", 256_000),
        ("grok", 128_000),
        ("deepseek", 128_000),
        ("mistral", 128_000),
        ("magistral", 128_000),
        ("codestral", 128_000),
        ("kimi", 128_000),
        ("qwen", 128_000),
        ("llama", 128_000),
    ]

    public static func window(for model: String) -> Int {
        let id = (model.split(separator: "/").last.map(String.init) ?? model).lowercased()
        return families.first { id.hasPrefix($0.prefix) }?.window ?? fallback
    }
}

/// What the harness does with a prompt before sending it (ADR 0039).
public enum ContextAction: Equatable, Sendable {
    case send
    /// Send, and let the person know the window is filling.
    case warn(percent: Double)
    /// Clear old tool results, then measure again.
    case microcompact
    /// Fold the older conversation into a digest, then measure again.
    case compact
    /// Never send: it would not fit even after both.
    case refuse(reason: String)
}

/// How full a conversation's context is: the last measure before a request.
public struct ContextUse: Equatable, Sendable {
    public var tokens: Int
    public var window: Int

    public init(tokens: Int, window: Int) {
        self.tokens = tokens
        self.window = window
    }

    public var share: Double { window > 0 ? Double(tokens) / Double(window) : 0 }
    public var percent: Int { Int((share * 100).rounded()) }
    /// The highest threshold it has reached, for warning once per crossing; 0 below the first.
    public var level: Double { ContextBudget.levels.last { share >= $0 } ?? 0 }
}

/// The context budget, as a pure function: the harness measures, this decides (ADR 0039).
public enum ContextBudget {
    public static let warnAt = 0.70
    public static let microcompactAt = 0.75
    public static let compactAt = 0.85
    public static let ceiling = 0.95
    static let levels = [warnAt, microcompactAt, compactAt, ceiling]

    /// The best count of what a request holds: the provider's own count for the last request,
    /// moved by how much Muster's estimate changed since; the estimate alone before that.
    public static func tokens(estimate: Int, last: (input: Int, estimate: Int)?) -> Int {
        guard let last else { return estimate }
        return max(0, last.input + estimate - last.estimate)
    }

    /// The step for a prompt of `tokens` in `window`. Each fix is tried once per request; the
    /// higher one first, then the prompt is measured again.
    public static func action(tokens: Int, window: Int, microcompacted: Bool, compacted: Bool) -> ContextAction {
        let share = Double(tokens) / Double(max(window, 1))
        if share >= compactAt, !compacted { return .compact }
        if share >= microcompactAt, !microcompacted { return .microcompact }
        if share >= ceiling {
            return .refuse(reason: "It holds about \(Int((share * 100).rounded()))% of what the model can read.")
        }
        if share >= warnAt { return .warn(percent: share) }
        return .send
    }
}

/// Clearing old tool output, the cheap fix tried before compacting (ADR 0039). The newest results
/// and the last few turns stay whole; a call and its result are never separated, since only the
/// result's text changes.
public enum Microcompaction {
    public static let keepResults = 12
    public static let keepTurns = 4
    /// Results shorter than this cost less than the note that replaces them.
    static let minimum = 300
    static let mark = "[Muster cleared an old tool result"

    /// The turns with old results cleared, and how many were.
    public static func apply(_ turns: [ChatTurn]) -> (turns: [ChatTurn], cleared: Int) {
        var names: [String: String] = [:]
        for turn in turns where turn.role == .assistant {
            for call in turn.toolCalls { names[call.id] = call.name }
        }
        let results = turns.indices.filter { turns[$0].role == .tool }
        let keptResults = Set(results.suffix(keepResults))
        let firstKeptTurn = max(0, turns.count - keepTurns)
        var cleared = 0
        var out = turns
        for index in results where !keptResults.contains(index) && index < firstKeptTurn {
            guard let content = turns[index].content, content.count > minimum, !content.hasPrefix(mark),
                  !content.hasPrefix(StepReport.headingPrefix), turns[index].toolCallID?.hasPrefix(StepReport.callIDPrefix) != true
            else { continue }
            let tool = turns[index].toolCallID.flatMap { names[$0] } ?? "a tool"
            out[index].content = "\(mark): \(content.count) characters, from \(tool). Re-run it or use read_output if it matters.]"
            cleared += 1
        }
        return (out, cleared)
    }
}

/// A note in the chat that the harness changed what the model reads (ADR 0039).
public struct ContextNote: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Old tool results were cleared for one answer.
        case cleared
        /// The older conversation was folded into a digest for one answer.
        case compacted
        /// The person compacted the conversation: from here on the model reads `summary` instead
        /// of what came before.
        case rewritten
    }

    public var kind: Kind
    /// Results cleared, or messages summarised.
    public var count: Int
    public var summary: String?

    public init(kind: Kind, count: Int, summary: String? = nil) {
        self.kind = kind
        self.count = count
        self.summary = summary
    }

    /// The line the person reads.
    public var line: String {
        switch kind {
        case .cleared: "Cleared \(count) old tool \(count == 1 ? "result" : "results") to make room"
        case .compacted: "Summarized the earlier conversation to make room"
        case .rewritten: "Compacted · \(count) earlier \(count == 1 ? "message" : "messages") summarized"
        }
    }
}
