import Foundation

/// Read-only git for a project folder: its branch and changes for the panel, and status, diff and log
/// for teammates. Git runs with its arguments (no shell), under the command sandbox, with the
/// repository's hooks, filesystem monitor and diff drivers switched off, so nothing a repository
/// carries in its config runs when Muster looks at it.
public enum Git {
    public struct Status: Equatable, Sendable {
        public var branch: String
        public var changes: [Change]

        public struct Change: Equatable, Sendable {
            /// Git's short code: M, A, D, R, ?? …
            public var code: String
            public var path: String

            public init(code: String, path: String) {
                self.code = code
                self.path = path
            }
        }
    }

    public enum View: String, CaseIterable, Codable, Sendable {
        case status, diff, log, show, branches
    }

    /// Output longer than this reaches the model cut.
    public static let outputLimit = 20_000

    /// Rejects git flags (`-…`), whitespace, and control characters so a user/model ref can never
    /// inject options into git.
    public static func isSafeRef(_ ref: String) -> Bool {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200, !trimmed.hasPrefix("-") else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F && !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
    }

    public static func isRepository(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path)
    }

    static let safety = [
        "--no-pager", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "color.ui=never",
    ]

    static func run(_ arguments: [String], in folder: URL) async -> CommandResult {
        await CommandRunner.execute(
            ["/usr/bin/git"] + safety + arguments, in: folder, timeout: 15,
            environment: ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"],
            // Read-only git: it may run under the outer sandbox when Muster is nested, and without
            // one if `sandbox-exec` is gone, rather than leaving the git panel and read_git broken.
            sandboxed: CommandRunner.sandboxState == .available
        )
    }

    /// The branch and changed files, or nil when the folder is not a repository.
    public static func status(of folder: URL) async -> Status? {
        guard isRepository(folder) else { return nil }
        let result = await run(["status", "--porcelain=v1", "--branch", "--untracked-files=normal"], in: folder)
        guard result.exitCode == 0 else { return nil }
        return parseStatus(result.output)
    }

    /// Reads `git status --porcelain=v1 --branch` output.
    public static func parseStatus(_ porcelain: String) -> Status {
        var branch = ""
        var changes: [Status.Change] = []
        for line in porcelain.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("## ") {
                let header = line.dropFirst(3)
                if header.hasPrefix("No commits yet on ") {
                    branch = String(header.dropFirst("No commits yet on ".count))
                } else {
                    branch = String(header.split(separator: " ").first?.components(separatedBy: "...").first ?? "")
                }
            } else if line.count > 3 {
                let code = line.prefix(2).trimmingCharacters(in: .whitespaces)
                var path = String(line.dropFirst(3))
                if let arrow = path.range(of: " -> ") { path = String(path[arrow.upperBound...]) }
                changes.append(Status.Change(code: code, path: path))
            }
        }
        return Status(branch: branch, changes: changes)
    }

    /// What a teammate reads: short status, diff (working tree or a PR/branch range like
    /// `main...HEAD`), commit log, a commit via `show`, or local branches — optionally scoped to
    /// one path inside the project.
    public static func read(
        _ view: View, path: String? = nil, ref: String? = nil, limit: Int? = nil, in folder: URL
    ) async -> String {
        guard isRepository(folder) else { return "This project is not a git repository." }
        let cleanRef = ref?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanRef, !cleanRef.isEmpty, !isSafeRef(cleanRef) {
            return "Error: invalid git ref `\(cleanRef)`."
        }
        let validRef = cleanRef.flatMap { $0.isEmpty ? nil : $0 }
        let scope = path.map { ["--", $0] } ?? []
        let output: String
        switch view {
        case .status:
            output = await run(["status", "--short", "--branch"] + scope, in: folder).output
        case .diff:
            let flags = ["diff", "--no-ext-diff", "--no-textconv"]
            if let validRef {
                let stat = await run(flags + [validRef, "--stat"] + scope, in: folder)
                if stat.exitCode != 0 {
                    return "Error: git diff failed for `\(validRef)`: \(stat.output.trimmingCharacters(in: .whitespacesAndNewlines))"
                }
                let full = await run(flags + [validRef] + scope, in: folder).output
                output = stat.output.isEmpty ? "No changes for \(validRef)." : stat.output + "\n" + full
            } else {
                let againstHead = await run(flags + ["HEAD", "--stat"] + scope, in: folder)
                if againstHead.exitCode == 0 {
                    let full = await run(flags + ["HEAD"] + scope, in: folder).output
                    output = againstHead.output.isEmpty ? "No changes since the last commit." : againstHead.output + "\n" + full
                } else {
                    // No commit yet: everything is new.
                    output = await run(flags + scope, in: folder).output
                }
            }
        case .log:
            let count = min(max(limit ?? 20, 1), 100)
            let range = validRef.map { [$0] } ?? []
            output = await run(["log", "-n", "\(count)", "--date=short", "--format=%h %ad %an: %s"] + range + scope, in: folder).output
        case .show:
            let target = validRef ?? "HEAD"
            let result = await run(["show", "--no-ext-diff", "--no-textconv", "--stat", "--patch", target] + scope, in: folder)
            if result.exitCode != 0 {
                return "Error: git show failed for `\(target)`: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
            output = result.output
        case .branches:
            output = await run(["branch", "-vv", "--sort=-committerdate"], in: folder).output
        }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return view == .log ? "No commits yet." : "Nothing to show." }
        return text.count > outputLimit ? String(text.prefix(outputLimit)) + "\n… (cut at \(outputLimit) characters)" : text
    }
}
