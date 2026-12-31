import Foundation
#if os(macOS)
import os
#endif

/// A teammate's own folder. File tools can only reach inside it, whatever path the model sends.
public struct Workspace: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `<base>/Workspaces/<agent id>`: stable across renames.
    public static func folder(for agentID: UUID, under base: URL) -> URL {
        base.appendingPathComponent("Workspaces", isDirectory: true)
            .appendingPathComponent(agentID.uuidString, isDirectory: true)
    }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// The real location of `path` inside the workspace. Rejects anything that would land outside,
    /// including `..` tricks and symlinks pointing out.
    public func resolve(_ path: String) throws -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let relative = trimmed.hasPrefix("/") ? String(trimmed.drop { $0 == "/" }) : trimmed
        let realRoot = Self.realPath(of: root)
        let candidate = Self.realPath(of: realRoot.appendingPathComponent(relative).standardizedFileURL)
        let rootPath = realRoot.path.hasSuffix("/") ? realRoot.path : realRoot.path + "/"
        guard candidate.path == realRoot.path || candidate.path.hasPrefix(rootPath) else {
            throw WorkspaceError.outside(path)
        }
        return candidate
    }

    /// Resolves symlinks even when the last parts do not exist yet: macOS only resolves paths that
    /// exist, so resolve the deepest existing ancestor and put the rest back on.
    static func realPath(of url: URL) -> URL {
        var existing = url
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for component in rest { resolved.appendPathComponent(component) }
        return resolved.standardizedFileURL
    }

    public func list(_ path: String = "") throws -> String {
        try prepare()
        let folder = try resolve(path)
        let names = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]
        )
        guard !names.isEmpty else { return "(empty)" }
        return names.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            return values?.isDirectory == true
                ? url.lastPathComponent + "/"
                : "\(url.lastPathComponent)  (\(values?.fileSize ?? 0) bytes)"
        }.joined(separator: "\n")
    }

    public func read(_ path: String, limit: Int = 20_000) throws -> String {
        let file = try resolve(path)
        guard FileManager.default.fileExists(atPath: file.path) else { throw WorkspaceError.notFound(path) }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else {
            throw WorkspaceError.notText(path)
        }
        return text.count > limit ? String(text.prefix(limit)) + "\n… (cut at \(limit) characters)" : text
    }

    /// Up to `limit` lines starting at `offset` of a file, numbered and tab-separated, the way a coding
    /// harness shows source. The numbers are for talking about the code, not part of it.
    public func readSlice(_ path: String, offset: Int = 1, limit: Int = 400) throws -> String {
        let file = try resolve(path)
        guard FileManager.default.fileExists(atPath: file.path) else { throw WorkspaceError.notFound(path) }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else {
            throw WorkspaceError.notText(path)
        }
        return Self.slice(text, offset: offset, limit: limit)
    }

    static func slice(_ text: String, offset: Int, limit: Int) -> String {
        let lines = text.components(separatedBy: "\n")
        let count = text.isEmpty ? 0 : lines.count
        guard count > 0 else { return "(empty file)" }
        guard offset <= count else {
            return "(the file has \(count) lines; offset \(offset) is past its end)"
        }
        let start = max(offset, 1)
        let end = start + min(max(limit, 1) - 1, count - start)
        var shown = (start...end).map { String(format: "%5d\t%@", $0, lines[$0 - 1]) }.joined(separator: "\n")
        if end < count { shown += "\n… \(count - end) more lines (read with offset \(end + 1))" }
        return shown
    }

    /// Where a file tool may write `path`: inside the workspace and never inside `.git`. A hook or
    /// a config line planted there would run when the person uses git, outside every fence.
    func writable(_ path: String) throws -> URL {
        let file = try resolve(path)
        let rootPath = Self.realPath(of: root).path
        let inside = file.path.dropFirst(rootPath.count).split(separator: "/")
        guard !inside.contains(where: { $0.lowercased() == ".git" }) else { throw WorkspaceError.protected(path) }
        return file
    }

    @discardableResult
    public func write(_ path: String, _ content: String) throws -> Int {
        let file = try writable(path)
        guard file != Self.realPath(of: root) else { throw WorkspaceError.outside(path) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(content.utf8)
        try data.write(to: file, options: .atomic)
        return data.count
    }
}

extension Workspace {
    /// Folders that hold what tools generate or download, not what people write. Searching them
    /// is slow and drowns the answer.
    static let generatedFolders: Set<String> = [
        ".build", "node_modules", "build", "dist", "DerivedData", "Pods", "target", "vendor", "__pycache__", "coverage",
    ]

    /// One replacement inside a multi-edit `edit_file` call.
    public struct TextEdit: Codable, Equatable, Sendable {
        public var old_text: String
        public var new_text: String
        public var replace_all: Bool?

        public init(old_text: String, new_text: String, replace_all: Bool? = nil) {
            self.old_text = old_text
            self.new_text = new_text
            self.replace_all = replace_all
        }
    }

    /// Replaces `old` with `new` in a file. `old` must appear exactly once unless `everywhere`,
    /// so an edit never lands somewhere the model did not mean.
    @discardableResult
    public func edit(_ path: String, replacing old: String, with new: String, everywhere: Bool = false) throws -> EditResult {
        try editMultiple(path, edits: [TextEdit(old_text: old, new_text: new, replace_all: everywhere)])
    }

    /// Applies one or more edits atomically: every edit is validated against the evolving text in
    /// memory before a single atomic write hits disk.
    @discardableResult
    public func editMultiple(_ path: String, edits: [TextEdit]) throws -> EditResult {
        let file = try writable(path)
        guard FileManager.default.fileExists(atPath: file.path) else { throw WorkspaceError.notFound(path) }
        guard let original = String(data: try Data(contentsOf: file), encoding: .utf8) else { throw WorkspaceError.notText(path) }
        let (text, result) = try Self.applying(edits, to: original, path: path)
        try Data(text.utf8).write(to: file, options: .atomic)
        return result
    }

    /// The text after every edit, one on top of the other, or the first problem and nothing.
    static func applying(_ edits: [TextEdit], to original: String, path: String) throws -> (text: String, result: EditResult) {
        guard !edits.isEmpty else { throw WorkspaceError.noMatch(path) }

        var working = original
        var totalPlaces = 0
        var firstLine: Int?
        var firstRemoved: [String] = []
        var firstAdded: [String] = []

        for item in edits {
            let old = item.old_text
            let new = item.new_text
            let everywhere = item.replace_all ?? false
            guard !old.isEmpty else { throw WorkspaceError.noMatch(path) }
            let count = working.components(separatedBy: old).count - 1
            guard count > 0 else {
                if let hint = Self.closestMatchHint(for: old, in: working) {
                    throw WorkspaceError.noMatchWithHint(path, hint)
                }
                throw WorkspaceError.noMatch(path)
            }
            guard count == 1 || everywhere else { throw WorkspaceError.ambiguous(path, count) }

            let next = working.replacingOccurrences(of: old, with: new)
            if firstLine == nil, let start = working.range(of: old)?.lowerBound {
                let line = working[..<start].reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
                let before = working.components(separatedBy: "\n")
                let after = next.components(separatedBy: "\n")
                let oldLines = Array(before[line..<min(before.count, line + old.components(separatedBy: "\n").count)])
                let newLines = Array(after[line..<min(after.count, line + new.components(separatedBy: "\n").count)])
                let (first, removed, added) = Self.changedLines(oldLines, newLines)
                firstLine = line + first + 1
                firstRemoved = removed
                firstAdded = added
            }
            totalPlaces += count
            working = next
        }

        return (working, EditResult(places: totalPlaces, line: firstLine ?? 1, removed: firstRemoved, added: firstAdded))
    }

    /// When an exact edit match fails, locates the closest trimmed line so the model can fix
    /// indentation or line drift on the next turn without re-reading the entire file.
    static func closestMatchHint(for old: String, in text: String) -> String? {
        let needles = old.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 }
        guard let anchor = needles.first else { return nil }
        let lines = text.components(separatedBy: "\n")
        let matchIndex = lines.firstIndex {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == anchor
        } ?? lines.firstIndex {
            $0.localizedCaseInsensitiveContains(anchor)
        }
        guard let index = matchIndex else { return nil }
        let start = max(0, index - 2)
        let end = min(lines.count - 1, index + max(needles.count, 3))
        let slice = (start...end).map { String(format: "%5d\t%@", $0 + 1, lines[$0]) }.joined(separator: "\n")
        return "Closest lines near line \(index + 1):\n\(slice)"
    }

    /// The lines that differ once lines shared at the start and the end are set aside, and how many
    /// were shared at the start.
    static func changedLines(_ old: [String], _ new: [String]) -> (Int, [String], [String]) {
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head,
              old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        return (head, Array(old[head..<(old.count - tail)]), Array(new[head..<(new.count - tail)]))
    }

    /// Finds files recursively matching a glob pattern (`*.swift`, `Sources/**/*.md`, or empty for
    /// all files), skipping hidden and generated folders.
    public func find(_ pattern: String = "", in path: String = "", limit: Int = 200) throws -> String {
        let folder = try resolve(path)
        let realRoot = Self.realPath(of: root).path
        let rootPrefix = realRoot.hasSuffix("/") ? realRoot : realRoot + "/"
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let regex = trimmed.isEmpty ? nil : Self.globRegex(for: trimmed)
        let matchFullPath = trimmed.contains("/")

        var matched: [String] = []
        for file in Self.files(under: folder) {
            let real = file.resolvingSymlinksInPath().path
            let relative = real.hasPrefix(rootPrefix) ? String(real.dropFirst(rootPrefix.count)) : file.lastPathComponent
            if let regex {
                let target = matchFullPath ? relative : file.lastPathComponent
                let range = NSRange(target.startIndex..., in: target)
                guard regex.firstMatch(in: target, range: range) != nil else { continue }
            }
            matched.append(relative)
        }
        matched.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !matched.isEmpty else { return "No matching files." }
        let cap = min(max(limit, 1), 1_000)
        if matched.count > cap {
            return matched.prefix(cap).joined(separator: "\n") + "\n… (\(matched.count - cap) more files; narrow with a pattern or subfolder)"
        }
        return matched.joined(separator: "\n")
    }

    /// Converts a simple glob (`**`, `*`, `?`) into a case-insensitive regular expression.
    static func globRegex(for glob: String) -> NSRegularExpression? {
        var regex = "^"
        var index = glob.startIndex
        while index < glob.endIndex {
            let char = glob[index]
            if char == "*" {
                let next = glob.index(after: index)
                if next < glob.endIndex, glob[next] == "*" {
                    let after = glob.index(after: next)
                    if after < glob.endIndex, glob[after] == "/" {
                        regex += "(?:.*/)?"
                        index = glob.index(after: after)
                    } else {
                        regex += ".*"
                        index = after
                    }
                    continue
                }
                regex += "[^/]*"
            } else if char == "?" {
                regex += "[^/]"
            } else {
                regex += NSRegularExpression.escapedPattern(for: String(char))
            }
            index = glob.index(after: index)
        }
        regex += "$"
        return try? NSRegularExpression(pattern: regex, options: [.caseInsensitive])
    }

    /// Locates `rg` (ripgrep) once when installed on the Mac; falls back to Swift search otherwise.
    private static let ripgrepURL: URL? = {
        let candidates = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "")
                .split(separator: ":")
                .map { "\($0)/rg" }
        return candidates
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }()

    /// Lines matching `pattern` (a regular expression, or plain text if it is not one) in the text
    /// files under `path`, as `file:line: text`. Skips hidden and generated folders. Uses `rg`
    /// when available for fast multi-threaded search, with a Swift fallback.
    public func search(
        _ pattern: String, in path: String = "", glob: String? = nil,
        filesOnly: Bool = false, context: Int = 0, limit: Int = 100
    ) throws -> String {
        let folder = try resolve(path)
        let cleanGlob = glob?.trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedContext = min(max(context, 0), 5)
        let cap = min(max(limit, 1), 500)
        if let rg = Self.ripgrepURL,
           let fast = Self.searchWithRipgrep(
               rg, pattern: pattern, folder: folder, root: Self.realPath(of: root),
               glob: cleanGlob?.isEmpty == true ? nil : cleanGlob,
               filesOnly: filesOnly, context: boundedContext, limit: cap
           ) {
            return fast
        }
        return try searchInSwift(
            pattern, in: folder, glob: cleanGlob?.isEmpty == true ? nil : cleanGlob,
            filesOnly: filesOnly, context: boundedContext, limit: cap
        )
    }

    private static func searchWithRipgrep(
        _ executable: URL, pattern: String, folder: URL, root: URL,
        glob: String?, filesOnly: Bool, context: Int, limit: Int
    ) -> String? {
        let isRegex = (try? NSRegularExpression(pattern: pattern)) != nil
        var arguments = [
            "--no-config", "--no-ignore-parent", "--color=never", "--no-heading", "--line-number",
            "--ignore-case", "--max-filesize", "1M", "--no-messages",
        ]
        if !isRegex { arguments.append("--fixed-strings") }
        if filesOnly { arguments.append("--files-with-matches") }
        if !filesOnly, context > 0 { arguments += ["-C", "\(context)"] }
        let relativeFolder: String
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        if folder.path == root.path {
            relativeFolder = "."
        } else if folder.path.hasPrefix(rootPath) {
            relativeFolder = String(folder.path.dropFirst(rootPath.count))
        } else {
            return nil
        }
        // Only exclude generated folders that the caller did not explicitly target.
        let explicitComponents = Set(relativeFolder.split(separator: "/").map(String.init))
        for ignored in generatedFolders.sorted() where !explicitComponents.contains(ignored) {
            arguments += ["--glob", "!\(ignored)/**"]
        }
        if let glob {
            arguments += ["--glob", glob]
        }
        arguments += ["--", pattern, relativeFolder]

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = root
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            return nil
        }
        // Cap read at 512 KB so an accidental broad match cannot blow memory.
        var data = Data()
        let handle = stdout.fileHandleForReading
        while data.count < 524_288 {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
        // Exit code 0 = matches found, 1 = no matches, 2 = error (fall back to Swift).
        if process.terminationStatus == 2 && data.isEmpty { return nil }
        let raw = String(decoding: data, as: UTF8.self)
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "--" }
        guard !lines.isEmpty else { return "No matches." }
        let cleaned = lines.prefix(limit).map { rawLine -> String in
            let line = rawLine.hasPrefix("./") ? String(rawLine.dropFirst(2)) : rawLine
            if filesOnly { return line }
            // Normalize `file:line:text` or `file-line-text` into `file:line: trimmed`.
            for sep: Character in [":", "-"] {
                let parts = line.split(separator: sep, maxSplits: 2, omittingEmptySubsequences: false)
                if parts.count == 3, parts[1].allSatisfy(\.isNumber), !parts[1].isEmpty {
                    let body = parts[2].trimmingCharacters(in: .whitespaces)
                    let shown = body.count > 200 ? String(body.prefix(200)) + "…" : body
                    return "\(parts[0])\(sep)\(parts[1])\(sep) \(shown)"
                }
            }
            return line.count > 240 ? String(line.prefix(240)) + "…" : line
        }
        if lines.count > limit {
            return cleaned.joined(separator: "\n") + "\n… (stopped at \(limit) matches)"
        }
        return cleaned.joined(separator: "\n")
    }

    private func searchInSwift(
        _ pattern: String, in folder: URL, glob: String?, filesOnly: Bool, context: Int, limit: Int
    ) throws -> String {
        let expression = try (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))
            ?? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: pattern), options: [.caseInsensitive])
        let globFilter = glob.flatMap(Self.globRegex(for:))
        let matchFullGlob = glob?.contains("/") == true
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        var hits: [String] = []
        for file in Self.files(under: folder) {
            let real = file.resolvingSymlinksInPath().path
            let name = real.hasPrefix(rootPath) ? String(real.dropFirst(rootPath.count)) : file.lastPathComponent
            if let globFilter {
                let target = matchFullGlob ? name : file.lastPathComponent
                let range = NSRange(target.startIndex..., in: target)
                guard globFilter.firstMatch(in: target, range: range) != nil else { continue }
            }
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey]), (values.fileSize ?? 0) < 1_000_000,
                  let text = try? String(contentsOf: file, encoding: .utf8)
            else { continue }
            let lines = text.components(separatedBy: "\n")
            var matchedFile = false
            for (number, line) in lines.enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                guard expression.firstMatch(in: line, range: range) != nil else { continue }
                if filesOnly {
                    hits.append(name)
                    matchedFile = true
                    break
                }
                if context > 0 {
                    let start = max(0, number - context)
                    let end = min(lines.count - 1, number + context)
                    for row in start...end {
                        let shown = lines[row].trimmingCharacters(in: .whitespaces)
                        let sep = row == number ? ":" : "-"
                        hits.append("\(name)\(sep)\(row + 1)\(sep) \(shown.count > 200 ? String(shown.prefix(200)) + "…" : shown)")
                        if hits.count == limit { return hits.joined(separator: "\n") + "\n… (stopped at \(limit) matches)" }
                    }
                } else {
                    let shown = line.trimmingCharacters(in: .whitespaces)
                    hits.append("\(name):\(number + 1): \(shown.count > 200 ? String(shown.prefix(200)) + "…" : shown)")
                    if hits.count == limit { return hits.joined(separator: "\n") + "\n… (stopped at \(limit) matches)" }
                }
            }
            if matchedFile, hits.count == limit {
                return hits.joined(separator: "\n") + "\n… (stopped at \(limit) matches)"
            }
        }
        return hits.isEmpty ? "No matches." : hits.joined(separator: "\n")
    }

    /// Regular files under `folder`, leaving out hidden and generated folders, at most `cap`.
    static func files(under folder: URL, cap: Int = 20_000) -> [URL] {
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values?.isDirectory == true {
                if generatedFolders.contains(url.lastPathComponent) { walker.skipDescendants() }
            } else if values?.isRegularFile == true {
                files.append(url)
                if files.count == cap { break }
            }
        }
        return files
    }
}

/// What an edit changed: how many places, and the changed lines of the first one.
public struct EditResult: Equatable, Sendable {
    public var places: Int
    /// Line of the first changed line, counting from 1.
    public var line: Int
    public var removed: [String]
    public var added: [String]

    /// For the card: a line number, then removed lines as `- ` and added ones as `+ `, at most 40.
    public var diff: String {
        let lines = removed.map { "- " + $0 } + added.map { "+ " + $0 }
        let shown = lines.prefix(40) + (lines.count > 40 ? ["… \(lines.count - 40) more lines"] : [])
        return (["Line \(line)"] + shown).joined(separator: "\n")
    }

    /// For the model: where it landed, without the text it already knows.
    public var summary: String {
        places == 1 ? "Edited at line \(line)." : "Replaced \(places) places; the first at line \(line)."
    }
}

public enum WorkspaceError: Error, Equatable, LocalizedError {
    case outside(String)
    case notFound(String)
    case notText(String)
    case noMatch(String)
    case noMatchWithHint(String, String)
    case ambiguous(String, Int)
    case protected(String)

    public var errorDescription: String? {
        switch self {
        case let .outside(path): "\(path) is outside your workspace."
        case let .notFound(path): "There is no \(path) in your workspace."
        case let .notText(path): "\(path) is not a text file."
        case let .noMatch(path): "The text to replace is not in \(path). Read the file again and copy it exactly."
        case let .noMatchWithHint(path, hint): "The text to replace is not in \(path). Copy it exactly from the file.\n\(hint)"
        case let .ambiguous(path, count): "The text to replace appears \(count) times in \(path). Include more of the surrounding lines so it is unique, or set replace_all."
        case let .protected(path): "\(path) is inside .git, which only git itself may change."
        }
    }
}

public struct CommandResult: Equatable, Sendable {
    public var output: String
    public var exitCode: Int32
    public var timedOut: Bool
    /// The limit the command ran under, for the marker the model reads back.
    public var timeout: TimeInterval = 60
    /// Stopped on purpose, by the person or the teammate, before it ended on its own.
    public var stopped = false

    public init(output: String, exitCode: Int32, timedOut: Bool, timeout: TimeInterval = 60, stopped: Bool = false) {
        self.output = output
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.timeout = timeout
        self.stopped = stopped
    }

    /// What the model reads back: the output, then exactly one marker saying how the command ended.
    /// A model that checks the marker can tell "it worked" from "it printed the same and failed".
    public var summary: String {
        var text = output.isEmpty ? "(no output)" : output
        if timedOut {
            text += "\n[timed out after \(Self.seconds(timeout))]"
        } else if stopped {
            text += "\n[stopped]"
        } else {
            text += "\n[exit code: \(exitCode)]"
        }
        return text
    }

    static func seconds(_ value: TimeInterval) -> String {
        value == value.rounded() || value >= 10
            ? "\(Int(value.rounded()))s"
            : String(format: "%.1fs", value)
    }
}

/// Runs a shell command in a workspace. Under the sandbox macOS lets it read the system and use the
/// network, but it can only write inside the workspace and temporary folders. Full access drops the
/// sandbox and the command runs with the Mac's own permissions (see ADR 0006).
public enum CommandRunner {
    /// How much of a command's output goes straight into the model's context. More than this is
    /// saved for `read_output` by the harness (ADR 0033).
    public static let outputLimit = 12_000
    /// The most output kept at all: a build log fits; a runaway program is stopped here.
    static let bufferLimit = 1_000_000

    /// Whether Muster's command fence can work in this process.
    public enum SandboxState: Sendable, Equatable {
        /// Muster's own profile can be applied here.
        case available
        /// This process already runs inside another sandbox. macOS does not nest profiles, so
        /// commands run as they are and that outer sandbox is the fence.
        case nested
        /// `sandbox-exec` is missing or would not start. A command that needs the fence must not
        /// run unfenced.
        case unavailable
    }

    /// Probed once. macOS does not nest seatbelt profiles: inside another sandbox `sandbox-exec`
    /// is refused with EPERM (exit 71). The probe applies the same shape of profile a command gets,
    /// because a profile that allows everything can be accepted inside a permissive outer sandbox
    /// while the real one is still refused — and then the fallback would never fire.
    public static let sandboxState: SandboxState = probeSandbox()

    /// Whether Muster's own profile can be applied. False when nested (the outer sandbox is the
    /// fence) and when `sandbox-exec` is gone (nothing is).
    public static var sandboxIsAvailable: Bool { sandboxState == .available }

    #if os(macOS)
    private static let logger = Logger(subsystem: "app.muster.Muster", category: "sandbox")
    #endif
    private static let sandboxExecutable = "/usr/bin/sandbox-exec"

    private static func probeSandbox() -> SandboxState {
#if os(macOS)
        guard FileManager.default.isExecutableFile(atPath: sandboxExecutable) else {
            logger.error("The command sandbox is unavailable: \(sandboxExecutable, privacy: .public) is missing, so fenced commands will not run.")
            return .unavailable
        }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: sandboxExecutable)
        probe.arguments = ["-p", sandboxProfile(writableAt: FileManager.default.temporaryDirectory), "/usr/bin/true"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        probe.standardInput = FileHandle.nullDevice
        do {
            try probe.run()
        } catch {
            logger.error("The command sandbox is unavailable: \(sandboxExecutable, privacy: .public) would not start: \(error.localizedDescription, privacy: .public)")
            return .unavailable
        }
        probe.waitUntilExit()
        switch probe.terminationStatus {
        case 0:
            return .available
        case 71:
            logger.notice("Commands run without Muster's own sandbox: this process is already inside one, and macOS does not nest sandboxes.")
            return .nested
        default:
            logger.error("The command sandbox is unavailable: probing \(sandboxExecutable, privacy: .public) exited \(probe.terminationStatus).")
            return .unavailable
        }
#else
        // Muster's fence is macOS's. Without it a fenced command is refused, and a server runs none of its own:
        // they go to a workspace (ADR 0078).
        .unavailable
#endif
    }

    /// Runs a shell command with the fence: Muster's profile when it can be applied, the outer
    /// sandbox when this process is already inside one, and a refusal when the sandbox is gone.
    /// A command that needs the fence never runs unfenced because detection failed.
    public static func runFenced(
        _ command: String, in directory: URL, timeout: TimeInterval = 60
    ) async -> CommandResult {
        switch sandboxState {
        case .available:
            return await execute(["/bin/zsh", "-c", command], in: directory, timeout: timeout, sandboxed: true)
        case .nested:
            return await execute(["/bin/zsh", "-c", command], in: directory, timeout: timeout, sandboxed: false)
        case .unavailable:
            return CommandResult(
                output: "The command sandbox is unavailable on this Mac: \(sandboxExecutable) is missing or would not start, so Muster will not run commands without it.",
                exitCode: -1, timedOut: false, timeout: timeout
            )
        }
    }

    public static func run(
        _ command: String, in directory: URL, timeout: TimeInterval = 60, sandboxed: Bool
    ) async -> CommandResult {
        await execute(["/bin/zsh", "-c", command], in: directory, timeout: timeout, sandboxed: sandboxed)
    }

    /// Runs a program with its arguments as given, no shell in between. `sandboxed` wraps it in
    /// Muster's profile; false when the person chose full access, or, through `runFenced`/Git, when
    /// this process is already inside another sandbox and that one is the fence.
    static func execute(
        _ arguments: [String], in directory: URL, timeout: TimeInterval, environment extra: [String: String] = [:],
        sandboxed: Bool
    ) async -> CommandResult {
        let running = start(arguments, in: directory, timeout: timeout, environment: extra, sandboxed: sandboxed)
        return await withTaskCancellationHandler {
            await running.wait()
        } onCancel: {
            running.stop()
        }
    }

    /// Why a fenced command cannot start here, or nil when it can.
    static var fenceRefusal: String? {
        sandboxState == .unavailable
            ? "The command sandbox is unavailable on this Mac: \(sandboxExecutable) is missing or would not start, so Muster will not run commands without it."
            : nil
    }

    /// Starts a program and returns at once. Foreground runs wait on it; a job keeps it, with no
    /// timeout of its own and its output written to `output` as well (ADR 0038).
    static func start(
        _ arguments: [String], in directory: URL, timeout: TimeInterval?, environment extra: [String: String] = [:],
        sandboxed: Bool, output file: OutputFile? = nil
    ) -> RunningCommand {
        let process = Process()
        if sandboxed {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.arguments = ["-p", sandboxProfile(writableAt: directory)] + arguments
        } else {
            process.executableURL = arguments.first.map { URL(fileURLWithPath: $0) }
            process.arguments = Array(arguments.dropFirst())
        }
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment.merge(extra) { $1 }
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let buffer = file.map { OutputBuffer(tail: OutputFile.tailLimit, file: $0) } ?? OutputBuffer(limit: bufferLimit)
        let running = RunningCommand(process: process, buffer: buffer, timeout: timeout ?? 0)
        // One reader for the pipe. A readability handler plus a drain when the process ends can
        // lose the last chunk: the handler may still be appending when the drain resumes. This
        // queue reads to EOF, and the process handler answers after it, so every byte is in.
        let reading = DispatchQueue(label: "app.muster.command-output")
        reading.async {
            while true {
                let data = pipe.fileHandleForReading.availableData
                guard !data.isEmpty else {
                    running.buffer.close()
                    return
                }
                running.received(data)
            }
        }
        process.terminationHandler = { finished in
            reading.async { running.finish(exitCode: finished.terminationStatus) }
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            // Close the write end so the reader stops instead of waiting for a process
            // that never started.
            try? pipe.fileHandleForWriting.close()
            running.fail("Could not start the shell: \(error.localizedDescription)")
            return running
        }
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if running.finished == nil { running.stop(timedOut: true) }
            }
        }
        return running
    }

    /// Starts a shell command for a background job: fenced like `runFenced`, or unfenced for full
    /// access. Nil when the fence is needed and there is none.
    static func startJob(_ command: String, in directory: URL, fenced: Bool, output: OutputFile) -> RunningCommand? {
        let sandboxed: Bool
        if fenced {
            switch sandboxState {
            case .available: sandboxed = true
            case .nested: sandboxed = false
            case .unavailable: return nil
            }
        } else {
            sandboxed = false
        }
        return start(["/bin/zsh", "-c", command], in: directory, timeout: nil, sandboxed: sandboxed, output: output)
    }

    static func sandboxProfile(writableAt directory: URL) -> String {
        func quoted(_ path: String) -> String {
            "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let workspace = directory.resolvingSymlinksInPath().standardizedFileURL.path
        return """
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write*
            (subpath \(quoted(workspace)))
            (subpath "/private/tmp")
            (subpath "/private/var/folders")
            (literal "/dev/null")
            (regex #"^/dev/(tty|fd|stdout|stderr)"))
        """
    }
}

/// Where a job's whole output goes: a file, up to a cap, while memory keeps only the tail.
struct OutputFile: Sendable {
    let url: URL
    var cap: Int = 50_000_000
    /// What a job keeps in memory for its card.
    static let tailLimit = 8_192
}

/// What a command printed, readable while it runs. A foreground command keeps the first megabyte;
/// a job keeps the last few kilobytes and writes everything to its file, up to the file's cap.
final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int
    private let keepsTail: Bool
    private var cut = false
    private var handle: FileHandle?
    private var cap = 0
    /// Bytes received in all, kept or not.
    private(set) var total = 0

    init(limit: Int) {
        self.limit = limit
        keepsTail = false
    }

    init(tail: Int, file: OutputFile) {
        limit = tail
        keepsTail = true
        cap = file.cap
        try? FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = FileManager.default.createFile(atPath: file.url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: file.url)
    }

    func append(_ more: Data) {
        lock.withLock {
            total += more.count
            if keepsTail {
                data.append(more)
                if data.count > limit { data.removeFirst(data.count - limit) }
                guard let handle, !cut else { return }
                if total > cap {
                    cut = true
                    try? handle.write(contentsOf: more.prefix(max(0, cap - (total - more.count))))
                    try? handle.write(contentsOf: Data("\n… (output stopped at \(cap / 1_000_000) MB)\n".utf8))
                } else {
                    try? handle.write(contentsOf: more)
                }
                return
            }
            guard data.count < limit else { cut = true; return }
            data.append(more)
        }
    }

    /// The end of the stream: a job's file is complete.
    func close() {
        lock.withLock {
            try? handle?.close()
            handle = nil
        }
    }

    var text: String {
        lock.withLock {
            let string = String(decoding: data, as: UTF8.self)
            return cut && !keepsTail ? string + "\n… (output stopped at 1 MB)" : string
        }
    }

    var received: Int { lock.withLock { total } }
}

/// A command that has started: what it printed so far, a way to wait for its end, with or
/// without a limit, and a way to stop it together with everything it started.
public final class RunningCommand: @unchecked Sendable {
    private let process: Process?
    let buffer: OutputBuffer
    public let timeout: TimeInterval
    private let lock = NSLock()
    private var result: CommandResult?
    private var waiters: [UUID: CheckedContinuation<CommandResult?, Never>] = [:]
    /// Waits that also end when the output grows past a byte count.
    private var outputWaits: [UUID: Int] = [:]
    private var timedOut = false
    private var stopped = false

    init(process: Process, buffer: OutputBuffer, timeout: TimeInterval) {
        self.process = process
        self.buffer = buffer
        self.timeout = timeout
    }

    /// One that never ran, such as a command refused for want of a sandbox.
    init(finished: CommandResult) {
        process = nil
        buffer = OutputBuffer(limit: 0)
        timeout = finished.timeout
        result = finished
    }

    /// Everything printed so far.
    public var output: String { buffer.text }

    /// How it ended, or nil while it runs.
    public var finished: CommandResult? { lock.withLock { result } }

    /// Waits for the end.
    public func wait() async -> CommandResult {
        // With no limit and no cancellation, only `finish` answers, and always with a result.
        await wait(upTo: nil) ?? CommandResult(output: output, exitCode: -1, timedOut: false, timeout: timeout)
    }

    /// Waits for the end, but no longer than `seconds`: nil means it is still running. Cancelling a
    /// limited wait ends the wait, never the command.
    public func wait(upTo seconds: TimeInterval?) async -> CommandResult? {
        await wait(upTo: seconds, orOutputPast: nil)
    }

    /// Waits for the end or for output past `bytes`, whichever comes first, up to `seconds`.
    func wait(upTo seconds: TimeInterval?, orOutputPast bytes: Int?) async -> CommandResult? {
        let key = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CommandResult?, Never>) in
                enum Immediate { case finished(CommandResult), outputReady, wait }
                let state: Immediate = lock.withLock {
                    if let result { return .finished(result) }
                    // Re-check under the lock so output arriving concurrently cannot be missed.
                    if let bytes, buffer.received > bytes { return .outputReady }
                    waiters[key] = continuation
                    if let bytes { outputWaits[key] = bytes }
                    return .wait
                }
                switch state {
                case let .finished(done):
                    continuation.resume(returning: done)
                    return
                case .outputReady:
                    continuation.resume(returning: nil)
                    return
                case .wait:
                    break
                }
                guard let seconds else { return }
                if Task.isCancelled { release(key); return }
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { self.release(key) }
            }
        } onCancel: {
            if seconds != nil { release(key) }
        }
    }

    private func release(_ key: UUID) {
        let waiter = lock.withLock {
            outputWaits[key] = nil
            return waiters.removeValue(forKey: key)
        }
        waiter?.resume(returning: nil)
    }

    /// More output came in: keep it, and wake whoever waits for it.
    func received(_ data: Data) {
        buffer.append(data)
        let total = buffer.received
        let woken = lock.withLock { () -> [UUID] in
            outputWaits.filter { $0.value < total }.map(\.key)
        }
        for key in woken { release(key) }
    }

    /// Ends the command and whatever it started: the whole process group is asked to stop, and
    /// two seconds later whatever is left is killed.
    public func stop() { stop(timedOut: false) }

    /// For quitting: there is no later to send the kill from, so it waits a moment here.
    public func stopNow() {
        guard let process, process.isRunning else { return }
        let group = process.processIdentifier
        lock.withLock { stopped = true }
        kill(-group, SIGTERM)
        let deadline = Date().addingTimeInterval(0.5)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { kill(-group, SIGKILL) }
    }

    func stop(timedOut: Bool) {
        guard let process, finished == nil else { return }
        lock.withLock {
            if timedOut { self.timedOut = true } else { stopped = true }
        }
        // A launched process leads its own group, so the negative pid reaches background children too.
        let group = process.processIdentifier
        guard group > 0 else { return }
        kill(-group, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            if self.finished == nil { kill(-group, SIGKILL) }
        }
    }

    func finish(exitCode: Int32) {
        settle { [self] in
            CommandResult(
                output: buffer.text, exitCode: exitCode, timedOut: timedOut, timeout: timeout, stopped: stopped
            )
        }
    }

    func fail(_ message: String) {
        settle { [self] in CommandResult(output: message, exitCode: -1, timedOut: false, timeout: timeout) }
    }

    private func settle(_ make: () -> CommandResult) {
        let (ended, waiting) = lock.withLock { () -> (CommandResult, [CheckedContinuation<CommandResult?, Never>]) in
            let ended = make()
            result = ended
            outputWaits.removeAll()
            defer { waiters.removeAll() }
            return (ended, Array(waiters.values))
        }
        for waiter in waiting { waiter.resume(returning: ended) }
    }
}

public typealias WebReading = @Sendable (URL) async throws -> String

/// Fetches a page and hands back readable text, not markup.
public enum WebReader {
    /// More than fits the model's context is kept for `read_output`; this is only a runaway guard.
    public static let textLimit = 200_000

    public static func read(_ url: URL) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Muster (macOS) teammate", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ProviderError.http(status: http.statusCode, body: "")
        }
        let body = String(decoding: data, as: UTF8.self)
        let isHTML = (response.mimeType ?? "").contains("html") || body.lowercased().contains("<html")
        let text = isHTML ? plainText(fromHTML: body) : body
        return text.count > textLimit ? String(text.prefix(textLimit)) + "\n… (page cut)" : text
    }

    /// Drops scripts, styles and tags, decodes the common entities and collapses whitespace.
    public static func plainText(fromHTML html: String) -> String {
        var text = html
        for pattern in ["(?is)<(script|style|noscript|svg)[^>]*>.*?</\\1>", "(?s)<!--.*?-->"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "(?i)<(br|/p|/div|/li|/h[1-6]|/tr)[^>]*>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, character) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "[ \\t]*\\n[ \\t]*", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
