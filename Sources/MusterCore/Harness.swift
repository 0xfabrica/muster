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
            var isDir: ObjCBool = false
            if file.fileExists(atPath: folder.appendingPathComponent("Tests").path, isDirectory: &isDir), isDir.boolValue {
                return "swift test"
            }
            return "swift build"
        }
        if file.fileExists(atPath: folder.appendingPathComponent("Cargo.toml").path) {
            return "cargo test"
        }
        if file.fileExists(atPath: folder.appendingPathComponent("go.mod").path) {
            return "go test ./..."
        }
        if file.fileExists(atPath: folder.appendingPathComponent("package.json").path),
           let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
           let raw = try? JSONSerialization.jsonObject(with: data),
           let object = raw as? [String: Any],
           let scripts = object["scripts"] as? [String: Any],
           let test = scripts["test"] as? String, !test.isEmpty {
            if file.fileExists(atPath: folder.appendingPathComponent("pnpm-lock.yaml").path) {
                return "pnpm test"
            }
            if file.fileExists(atPath: folder.appendingPathComponent("bun.lock").path)
                || file.fileExists(atPath: folder.appendingPathComponent("bun.lockb").path) {
                return "bun test"
            }
            if file.fileExists(atPath: folder.appendingPathComponent("yarn.lock").path) {
                return "yarn test"
            }
            return "npm test"
        }
        if isPythonTestProject(in: folder, file: file) {
            if file.fileExists(atPath: folder.appendingPathComponent("uv.lock").path) {
                return "uv run pytest"
            }
            return "pytest"
        }
        if let makefile = try? String(contentsOf: folder.appendingPathComponent("Makefile"), encoding: .utf8),
           makefile.split(separator: "\n").contains(where: { $0.hasPrefix("test:") }) {
            return "make test"
        }
        return nil
    }

    private static func isPythonTestProject(in folder: URL, file: FileManager) -> Bool {
        if file.fileExists(atPath: folder.appendingPathComponent("pytest.ini").path) {
            return true
        }
        let pyproject = folder.appendingPathComponent("pyproject.toml")
        guard file.fileExists(atPath: pyproject.path) else { return false }
        var isDir: ObjCBool = false
        if file.fileExists(atPath: folder.appendingPathComponent("tests").path, isDirectory: &isDir), isDir.boolValue {
            return true
        }
        if let text = try? String(contentsOf: pyproject, encoding: .utf8),
           text.localizedCaseInsensitiveContains("pytest") {
            return true
        }
        return false
    }
}

/// Deterministic post-tool middleware inside the answer loop (ADR 0071). Costs zero always-on
/// system prompt tokens and catches recurring coding and async media-generation traps the moment
/// they happen.
public enum ToolLoopHooks {
    private static let readOnlyShellCommands: Set<String> = [
        "cat", "head", "tail", "grep", "egrep", "fgrep", "rg", "find", "ls", "sed",
    ]

    private static let pendingStates: Set<String> = [
        "queued", "in_queue", "pending", "processing", "in_progress", "submitted", "running",
    ]
    private static let jobMarkers = ["\"status_url\"", "\"generation_id\"", "\"request_id\""]

    private static let finishedMediaMarkers: [String] = [
        ".mp4", ".mov", ".webm", "\"video_url\"", "\"video\":",
    ]

    private static let mediaAuthOrBillingMarkers: [String] = [
        "insufficient", "out of credits", "payment required", "http 402",
        "quota exceeded", "rate limit", "unauthorized", "invalid token", "http 401",
    ]

    /// Returns a short, actionable hint for the next step when a tool result shows a recurring
    /// mechanical failure or async media trap; otherwise nil.
    public static func postToolHint(for call: ToolCall, result: String) -> String? {
        if call.name == "read_file", result.hasPrefix("Error:") {
            let lower = result.lowercased()
            if lower.contains("not found") || lower.contains("no such file") || lower.contains("does not exist") {
                return "Use find_files or list_files to confirm the exact path before calling read_file again."
            }
            return nil
        }

        if call.name == "edit_file", result.hasPrefix("Error:") {
            let lower = result.lowercased()
            if lower.contains("not found") || lower.contains("did not match")
                || lower.contains("more than once") || lower.contains("multiple") {
                return "Read the exact target lines with read_file (using offset and limit) and include enough surrounding lines in old_text before retrying edit_file."
            }
            return nil
        }

        if call.name == "run_command" {
            if let command = commandArgument(from: call.arguments),
               !result.hasPrefix("Error:"),
               isSimpleFileReadCommand(command) {
                return "Use read_file, search_files, find_files or list_files instead of shell read commands so files show cleanly without extra approvals."
            }
            if hasNonZeroExit(result) {
                let lower = result.lowercased()
                if lower.contains("operation not permitted") || lower.contains("sandbox-exec")
                    || lower.contains("read-only file system") {
                    return "That command hit the workspace sandbox fence. Stay inside the project folder, or tell the person if an outside action needs their approval."
                }
                if lower.contains("command not found") {
                    return "That binary is missing from PATH. Check which tools are installed in this environment instead of repeating the same command."
                }
                if lower.contains("error:") || lower.contains("traceback (most recent call last)")
                    || lower.contains("failed:") {
                    return "Start from the first reported error in the output and fix related compiler or test errors together before re-running the check."
                }
            }
            return nil
        }

        if isMediaGenerationTool(call.name) {
            let lower = result.lowercased()
            if result.hasPrefix("Error:") || mediaAuthOrBillingMarkers.contains(where: { lower.contains($0) }) {
                if mediaAuthOrBillingMarkers.contains(where: { lower.contains($0) }) {
                    return "Stop retrying this media call and tell the person whether their account needs credits or to reconnect the connector."
                }
                return nil
            }
            if call.name.lowercased().hasPrefix("canva__"), lower.contains("canva.com/design") {
                return "Share the direct Canva design or export link clearly in your reply."
            }
            // Input clips and empty output fields often travel with pending jobs.
            let payload = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any]
            let status = (payload?["status"] as? String)?.lowercased()
            if let status, ["failed", "error", "cancelled", "canceled", "expired"].contains(status) {
                return "Report the failed generation and its reason before requesting another paid render."
            }
            let hasFinished = lower.contains("https://") && finishedMediaMarkers.contains { lower.contains($0) }
            let queued = status.map { pendingStates.contains($0) }
                ?? (pendingStates.contains { lower.contains(#""status":"\#($0)""#) || lower.contains(#""status": "\#($0)""#) }
                    || (!hasFinished && jobMarkers.contains { lower.contains($0) }))
            if queued {
                return "This generation is running asynchronously. Poll its job or status id instead of submitting a duplicate paid generation."
            }
            if hasFinished {
                return "Put the finished link alone on a line, as [Title](https://…/clip.mp4) or ![Title](https://…/frame.png), so it shows in the chat; note if it expires, and save the prompt sheet or download path in your workspace if this is part of a multi-shot project."
            }
        }

        return nil
    }

    /// True when a project check command finished cleanly (exit code 0, not timed out, not Error:).
    public static func checkPassed(_ result: String) -> Bool {
        !result.hasPrefix("Error:") && (result == "[exit code: 0]" || result.hasSuffix("\n[exit code: 0]"))
    }

    private static func hasNonZeroExit(_ result: String) -> Bool {
        guard let marker = result.split(separator: "\n").last else { return false }
        return marker.hasPrefix("[exit code: ") && marker != "[exit code: 0]"
    }

    private static func commandArgument(from arguments: String) -> String? {
        struct Args: Decodable { let command: String? }
        return (try? JSONDecoder().decode(Args.self, from: Data(arguments.utf8)))?.command
    }

    private static func isSimpleFileReadCommand(_ raw: String) -> Bool {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("|"),
              !trimmed.contains(">"),
              !trimmed.contains(";")
        else { return false }
        // Catch `cd <folder> && cat/grep/ls …` as well as bare read commands.
        if let range = trimmed.range(of: "&&") {
            let prefix = trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let suffix = trimmed[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard prefix.hasPrefix("cd "), !suffix.contains("&&") else { return false }
            trimmed = suffix
        }
        let parts = trimmed.split(whereSeparator: \.isWhitespace)
        guard let first = parts.first.map(String.init) else { return false }
        if first == "sed" {
            // Only flag read-only sed (-n / print); in-place edits are mutations.
            return parts.contains("-n") && !parts.contains(where: { $0.hasPrefix("-i") })
        }
        return readOnlyShellCommands.contains(first)
    }

    private static func isMediaGenerationTool(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("higgsfield__")
            || lower.hasPrefix("picsart__")
            || lower.hasPrefix("fal__") || lower.hasPrefix("fal_ai__")
            || lower.hasPrefix("canva__")
            || (lower.contains("__") && (lower.contains("video") || lower.contains("render")))
    }
}

/// Watches for the same tool call coming back with nothing new. After a few identical calls it
/// says so; a long run that keeps getting the same answer stops instead of spending the whole
/// budget on it (ADR 0033, ADR 0063).
public struct RepeatTracker: Sendable {
    public enum Outcome: Equatable, Sendable {
        case none
        case reminder(String)
        case stop(String)
    }

    /// Same call and same answer this many times is not work, it is a loop.
    static let stopIdentical = 6
    /// Arguments that differ only by digits can be a real sequence (chunks, pages), so they get
    /// more room before the same answer to all of them counts as stuck.
    static let stopSimilar = 25

    private var lastKey: String?
    private var count = 0
    private var reminders = 0
    private var lastShape: String?
    private var shapeCount = 0
    private var sameAnswers = 0
    private var lastResult: UInt64?

    public init() {}

    /// Calls that talk to the person or change state on their behalf are never "stuck".
    static let excluded: Set<String> = ["ask_teammate", "ask_choices", "update_plan", "remember", "forget"]

    /// Call this once per tool result. A reminder lets the model change approach; a stop is the
    /// end of the answer, with a plain line saying why.
    public mutating func observe(_ call: ToolCall, result: String) -> Outcome {
        guard !Self.excluded.contains(call.name) else { return .none }
        let key = Self.key(name: call.name, arguments: call.arguments)
        let result = Self.fingerprint(result)
        let nothingNew = result == lastResult
        lastResult = result
        let shape = key.replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
        shapeCount = shape == lastShape && nothingNew ? shapeCount + 1 : 1
        lastShape = shape
        sameAnswers = key == lastKey && nothingNew ? sameAnswers + 1 : 1
        if key == lastKey {
            count += 1
        } else {
            lastKey = key
            count = 1
            reminders = 0
        }

        // Same call, same answer: the loop has nothing new to show the model.
        if sameAnswers >= Self.stopIdentical {
            return .stop("""
            I stopped because I called `\(call.name)` with the same input \(sameAnswers) times in a row and \
            got the same result every time. Nothing was changing, so I did not want to spend the rest \
            of this answer repeating it. Try rephrasing the request, or ask me to try a different approach.
            """)
        }
        // Inputs that differ only by digits, all with one answer: a sequence that found nothing,
        // such as pages past the end. It gets more room, because the next one could be different.
        if shapeCount >= Self.stopSimilar {
            return .stop("""
            I stopped because I called `\(call.name)` with nearly the same input \(shapeCount) times \
            in a row and got the same result every time. Try rephrasing the request, or ask me to try a different approach.
            """)
        }
        switch count {
        case 3 where reminders == 0:
            reminders = 1
            return .reminder("""
            You have called `\(call.name)` with the same arguments 3 times. Read the last result \
            before calling it again; if nothing changed, try different arguments or another tool, \
            or say what is blocking you.
            """)
        case 5 where reminders == 1:
            reminders = 2
            return .reminder("""
            `\(call.name)` has now been called 5 times with the same arguments and is not making \
            progress. Do not repeat it: choose a different action, or stop and say what is blocked.
            """)
        default:
            return .none
        }
    }

    /// A process-stable fingerprint: the same text gives the same number in every run.
    static func fingerprint(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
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
