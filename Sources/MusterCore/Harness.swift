import Foundation

/// What a project says about itself: its own agent instructions. A teammate reads them before it
/// changes code, so the project's rules (build, test, style) come with the job (ADR 0033).
public enum ProjectBrief {
    /// The first of these wins: the project's own file for agents.
    public static let names = ["AGENTS.md", "CLAUDE.md", "MUSTER.md"]
    /// Enough for the rules; a giant brief would drown the tool descriptions.
    public static let limit = 8_000

    public static func instructions(in folder: URL) -> String? {
        for name in names {
            let file = folder.appendingPathComponent(name)
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard trimmed.count > limit else { return trimmed }
            return String(trimmed.prefix(limit)) + "\n… (brief shortened)"
        }
        return nil
    }
}

/// The one command that tells a teammate whether its change is good. Guessed from what the project
/// already carries; the person can always ask for something else in the chat.
public enum ProjectCheck {
    public static func command(in folder: URL) -> String? {
        let file = FileManager.default
        if file.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) {
            // The repo's own test script is a better "done" than a build when it exists.
            if file.fileExists(atPath: folder.appendingPathComponent("scripts/test.sh").path) {
                return "./scripts/test.sh"
            }
            return "swift build"
        }
        if file.fileExists(atPath: folder.appendingPathComponent("Cargo.toml").path) {
            return "cargo test"
        }
        if file.fileExists(atPath: folder.appendingPathComponent("package.json").path),
           let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
           let raw = try? JSONSerialization.jsonObject(with: data),
           let object = raw as? [String: Any],
           let scripts = object["scripts"] as? [String: Any],
           let test = scripts["test"] as? String, !test.isEmpty {
            return "npm test"
        }
        if let makefile = try? String(contentsOf: folder.appendingPathComponent("Makefile"), encoding: .utf8),
           makefile.split(separator: "\n").contains(where: { $0.hasPrefix("test:") }) {
            return "make test"
        }
        return nil
    }
}

/// Watches for the same tool call coming back with nothing new. It never blocks: after a few
/// identical calls it says so, and the model decides whether to change approach or stop (ADR 0033).
public struct RepeatTracker: Sendable {
    private var lastKey: String?
    private var count = 0
    private var reminders = 0

    public init() {}

    /// Calls that talk to the person or change state on their behalf are never "stuck".
    static let excluded: Set<String> = ["ask_teammate", "ask_choices", "update_plan", "remember", "forget"]

    public mutating func reminder(for call: ToolCall) -> String? {
        guard !Self.excluded.contains(call.name) else { return nil }
        let key = Self.key(name: call.name, arguments: call.arguments)
        if key == lastKey {
            count += 1
        } else {
            lastKey = key
            count = 1
            reminders = 0
        }
        switch count {
        case 3 where reminders == 0:
            reminders = 1
            return """
            You have called `\(call.name)` with the same arguments 3 times. Read the last result \
            before calling it again; if nothing changed, try different arguments or another tool, \
            or say what is blocking you.
            """
        case 5 where reminders == 1:
            reminders = 2
            return """
            `\(call.name)` has now been called 5 times with the same arguments and is not making \
            progress. Do not repeat it: choose a different action, or stop and say what is blocked.
            """
        default:
            return nil
        }
    }

    /// One key for "the same call": the tool, then its arguments with keys in a fixed order.
    public static func key(name: String, arguments: String) -> String {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let canonical = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: canonical, encoding: .utf8)
        else { return name + "\u{1F}" + arguments }
        return name + "\u{1F}" + text
    }
}

/// The emergency trim, made honest: the model keeps its instructions, the newest turns, and a short
/// digest of what was dropped, instead of losing the middle without a word (ADR 0033).
public enum Compaction {
    public static let keepTurns = 10
    public static let digestLimit = 2_000
    public static let toolResultLimit = 800

    /// `header` is what the model reads first about the work: see `header(of:plan:jobs:)`.
    public static func compact(_ turns: [ChatTurn], header: String? = nil) -> [ChatTurn] {
        let system = turns.prefix { $0.role == .system }
        let rest = Array(turns.dropFirst(system.count))
        guard rest.count > keepTurns else { return turns }

        // The kept window starts at a message from the person. A tool call and its results must not
        // be split: a provider rejects a result whose call is missing, and the overflow retry would
        // fail instead of recovering.
        var start = rest.count - keepTurns
        while start > 0, rest[start].role != .user { start -= 1 }
        if rest[start].role == .tool {
            // No person's turn to start at: drop the leading results that lost their call.
            while start < rest.count, rest[start].role == .tool { start += 1 }
        }
        guard start < rest.count else { return turns }

        let dropped = rest[..<start]
        let kept = rest[start...].map { turn -> ChatTurn in
            guard turn.role == .tool, let content = turn.content, content.count > toolResultLimit else { return turn }
            var shorter = turn
            shorter.content = Retention.headTail(content, limit: toolResultLimit)
            return shorter
        }

        let summary = digest(dropped)
        guard !summary.isEmpty || header != nil else { return Array(system) + kept }
        var earlier = "Earlier in this conversation (summarised by Muster to fit the model's context):\n"
        if let header { earlier += header + "\n" }
        earlier += summary

        var compacted = Array(system)
        if let first = compacted.first, let content = first.content {
            var instructions = first
            instructions.content = content + "\n\n" + earlier
            compacted[0] = instructions
        } else {
            compacted.append(ChatTurn(role: .system, content: earlier))
        }
        return compacted + kept
    }

    /// What the model reads instead of a whole conversation the person compacted: the header, then
    /// a line per message.
    public static func summary(of turns: [ChatTurn], plan: String?, jobs: [String]) -> String {
        let body = turns.filter { $0.role != .system }
        return [header(of: body, plan: plan, jobs: jobs), digest(body)]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The part of a digest the model reads first, made from the turns without a model call: what
    /// the person asked last, the plan, the files changed, and what was left open.
    public static func header(of turns: [ChatTurn], plan: String?, jobs: [String]) -> String {
        let asks = turns.filter { $0.role == .user && !($0.content ?? "").hasPrefix("[Muster harness]") }
            .compactMap(\.content).filter { !$0.isEmpty }.suffix(2)
        var files: [String] = []
        func add(_ path: String) { if !path.isEmpty, !files.contains(path) { files.append(path) } }
        for turn in turns {
            for call in turn.toolCalls where call.name == "write_file" || call.name == "edit_file" {
                struct Arguments: Decodable { let path: String? }
                if let path = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.path { add(path) }
            }
            // Earlier answers come back as cards in words.
            if turn.role == .assistant, let content = turn.content, content.hasPrefix("[I ") {
                for marker in ["[I wrote the file ", "[I edited the file "] where content.hasPrefix(marker) {
                    // "[I wrote the file notes.md. Result: …]": the path ends at ". " or "]".
                    let rest = content.dropFirst(marker.count).prefix { $0 != "]" && $0 != "\n" }
                    add(String(rest.components(separatedBy: ". ").first ?? String(rest)))
                }
            }
        }
        let open = turns.last { $0.role == .assistant && !($0.content ?? "").isEmpty && !($0.content ?? "").hasPrefix("[I ") }?.content
        var lines: [String] = []
        if !asks.isEmpty { lines.append("[The person] " + asks.map { oneLine($0, limit: 240) }.joined(separator: " / ")) }
        if let plan, !plan.isEmpty { lines.append("[Decisions] " + oneLine(plan, limit: 600)) }
        if !files.isEmpty { lines.append("[Files] " + files.suffix(20).joined(separator: ", ")) }
        var openParts: [String] = []
        if let open { openParts.append("You last said: " + oneLine(open, limit: 240)) }
        if !jobs.isEmpty { openParts.append("Jobs still running: " + jobs.joined(separator: ", ")) }
        if !openParts.isEmpty { lines.append("[Open] " + openParts.joined(separator: ". ")) }
        return lines.joined(separator: "\n")
    }

    static func digest<C: Collection>(_ turns: C) -> String where C.Element == ChatTurn {
        var digest: [String] = []
        for turn in turns {
            switch turn.role {
            case .user:
                guard let content = turn.content, !content.isEmpty else { continue }
                digest.append("- The person: \(oneLine(content, limit: 180))")
            case .assistant:
                guard let content = turn.content, !content.isEmpty else { continue }
                digest.append("- The teammate: \(oneLine(content, limit: 140))")
            case .tool, .system:
                continue
            }
        }
        let summary = digest.joined(separator: "\n")
        return summary.count > digestLimit ? String(summary.prefix(digestLimit)) + "\n…" : summary
    }

    private static func oneLine(_ text: String, limit: Int) -> String {
        let flat = text.split(separator: "\n").first.map(String.init) ?? text
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}
