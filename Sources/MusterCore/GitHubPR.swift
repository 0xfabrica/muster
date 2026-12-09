import Foundation

/// Fetches GitHub Pull Request metadata, comments, and unified diff for direct multi-model reviews
/// inside Code Rooms. Uses the person's local `gh` CLI when available (supporting private repos with
/// zero extra setup) and falls back to the public GitHub REST API otherwise.
public enum GitHubPR {
    public typealias Fetching = @Sendable (Reference) async throws -> Summary
    public typealias StatusFetching = @Sendable (Reference) async throws -> LiveState

    public enum LiveState: String, Equatable, Sendable {
        case open
        case merged
        case closed
    }

    public struct Reference: Equatable, Hashable, Sendable {
        public var owner: String
        public var repo: String
        public var number: Int

        public init(owner: String, repo: String, number: Int) {
            self.owner = owner
            self.repo = repo
            self.number = number
        }

        public var slug: String { "\(owner)/\(repo)#\(number)" }
        public var url: URL { URL(string: "https://github.com/\(owner)/\(repo)/pull/\(number)")! }
    }

    public struct Comment: Equatable, Sendable {
        public var author: String
        public var body: String

        public init(author: String, body: String) {
            self.author = author
            self.body = body
        }
    }

    public struct Summary: Equatable, Sendable {
        public var reference: Reference
        public var title: String
        public var author: String
        public var state: String
        public var baseRef: String
        public var headRef: String
        public var additions: Int
        public var deletions: Int
        public var changedFiles: Int
        public var body: String
        public var diff: String
        public var comments: [Comment]

        public init(
            reference: Reference,
            title: String,
            author: String,
            state: String = "OPEN",
            baseRef: String = "main",
            headRef: String = "",
            additions: Int = 0,
            deletions: Int = 0,
            changedFiles: Int = 0,
            body: String = "",
            diff: String = "",
            comments: [Comment] = []
        ) {
            self.reference = reference
            self.title = title
            self.author = author
            self.state = state
            self.baseRef = baseRef
            self.headRef = headRef
            self.additions = additions
            self.deletions = deletions
            self.changedFiles = changedFiles
            self.body = body
            self.diff = diff
            self.comments = comments
        }

        /// Compact one-line summary shown in the user's room message.
        public var headline: String {
            let stats = changedFiles > 0
                ? " (+\(additions) / -\(deletions), \(changedFiles) \(changedFiles == 1 ? "file" : "files"))"
                : ""
            return "\(reference.slug): \(title)\(stats)"
        }

        /// Structured context injected into the room message so every model in the room inspects the
        /// exact PR description, comments, and unified diff in parallel.
        public var formattedContext: String {
            var lines: [String] = [
                "[GitHub PR \(reference.slug)]",
                "Title: \(title)",
                "Author: \(author) · State: \(state)",
                "Branch: \(headRef.isEmpty ? "HEAD" : headRef) -> \(baseRef)",
                "Changes: +\(additions) / -\(deletions) across \(changedFiles) files",
                "URL: \(reference.url.absoluteString)",
            ]
            let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanBody.isEmpty {
                let clipped = cleanBody.count > 4_000 ? String(cleanBody.prefix(4_000)) + "\n… (description truncated)" : cleanBody
                lines.append("\nDescription:\n\(clipped)")
            }
            if !comments.isEmpty {
                let rendered = comments.prefix(12).map { comment -> String in
                    let text = comment.body.trimmingCharacters(in: .whitespacesAndNewlines)
                    let short = text.count > 600 ? String(text.prefix(600)) + "…" : text
                    return "- @\(comment.author): \(short)"
                }.joined(separator: "\n")
                lines.append("\nRecent comments:\n\(rendered)")
            }
            let cleanDiff = diff.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanDiff.isEmpty {
                let limit = 24_000
                let clipped = cleanDiff.count > limit
                    ? String(cleanDiff.prefix(limit)) + "\n… (diff truncated at \(limit) characters)"
                    : cleanDiff
                lines.append("\nDiff:\n```diff\n\(clipped)\n```")
            }
            return lines.joined(separator: "\n")
        }
    }

    public enum FetchError: LocalizedError, Equatable, Sendable {
        case invalidReference(String)
        case unavailable(String)

        public var errorDescription: String? {
            switch self {
            case let .invalidReference(input):
                "Could not read a GitHub PR from “\(input)”. Paste a URL like https://github.com/owner/repo/pull/123 or owner/repo#123."
            case let .unavailable(detail):
                detail
            }
        }
    }

    /// Finds the first GitHub pull request URL inside free-form text (e.g. a room message).
    public static func firstReference(in text: String) -> Reference? {
        let pattern = #"https?://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/pull/([0-9]+)(?:/[^\s)>]*)?(?:[?#][^\s)>]*)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 4,
              let ownerRange = Range(match.range(at: 1), in: text),
              let repoRange = Range(match.range(at: 2), in: text),
              let numRange = Range(match.range(at: 3), in: text),
              let number = Int(text[numRange]), number > 0
        else { return nil }
        return Reference(owner: String(text[ownerRange]), repo: String(text[repoRange]), number: number)
    }

    /// Parses an explicit user input: a full URL, `owner/repo#123`, or `#123` / `123` when
    /// `defaultRepo` (`owner/repo`) is known from the room's attached git remote.
    public static func parse(_ input: String, defaultRepo: (owner: String, repo: String)? = nil) -> Reference? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let urlRef = firstReference(in: trimmed) { return urlRef }

        // owner/repo#123
        let slugPattern = #"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)$"#
        if let regex = try? NSRegularExpression(pattern: slugPattern),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let ownerRange = Range(match.range(at: 1), in: trimmed),
           let repoRange = Range(match.range(at: 2), in: trimmed),
           let numRange = Range(match.range(at: 3), in: trimmed),
           let number = Int(trimmed[numRange]), number > 0 {
            return Reference(owner: String(trimmed[ownerRange]), repo: String(trimmed[repoRange]), number: number)
        }

        // #123 or 123 when the room already points at a GitHub repository.
        if let defaultRepo {
            let cleanNum = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
            if let number = Int(cleanNum), number > 0 {
                return Reference(owner: defaultRepo.owner, repo: defaultRepo.repo, number: number)
            }
        }
        return nil
    }

    /// Extracts `(owner, repo)` from a GitHub git remote URL (`git@github.com:o/r.git` or `https://github.com/o/r.git`).
    public static func parseGitHubRemote(_ remote: String) -> (owner: String, repo: String)? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let ownerRange = Range(match.range(at: 1), in: trimmed),
              let repoRange = Range(match.range(at: 2), in: trimmed)
        else { return nil }
        return (String(trimmed[ownerRange]), String(trimmed[repoRange]))
    }

    /// Reads the `origin` remote of a local git repo to infer `(owner, repo)` for `#123` shorthand.
    public static func remoteRepository(in folder: URL) async -> (owner: String, repo: String)? {
        guard Git.isRepository(folder) else { return nil }
        let result = await Git.run(["remote", "get-url", "origin"], in: folder)
        guard result.exitCode == 0 else { return nil }
        return parseGitHubRemote(result.output)
    }

    /// Fetches PR details & diff using `gh` CLI first (works on private repos), falling back to the
    /// public GitHub REST API.
    public static func fetch(_ ref: Reference) async throws -> Summary {
        if let ghPath = locateGH() {
            if let summary = try? await fetchWithGH(ref, executable: ghPath) {
                return summary
            }
        }
        return try await fetchWithPublicAPI(ref)
    }

    /// Lightweight live status check (open / merged / closed) for Ship PR cards.
    /// Uses `gh` CLI first so private repos work seamlessly, then falls back to the public REST API.
    public static func fetchStatus(_ ref: Reference) async throws -> LiveState {
        if let ghPath = locateGH() {
            let repo = "\(ref.owner)/\(ref.repo)"
            let result = await CommandRunner.execute(
                [ghPath, "pr", "view", "\(ref.number)", "--repo", repo, "--json", "state,mergedAt"],
                in: FileManager.default.temporaryDirectory,
                timeout: 12,
                sandboxed: false
            )
            if result.exitCode == 0, let data = result.output.data(using: .utf8) {
                struct StatePayload: Decodable {
                    let state: String?
                    let mergedAt: String?
                }
                if let payload = try? JSONDecoder().decode(StatePayload.self, from: data) {
                    if payload.mergedAt != nil || payload.state?.uppercased() == "MERGED" { return .merged }
                    if payload.state?.uppercased() == "CLOSED" { return .closed }
                    return .open
                }
            }
        }
        guard let url = URL(string: "https://api.github.com/repos/\(ref.owner)/\(ref.repo)/pulls/\(ref.number)") else {
            throw FetchError.invalidReference(ref.slug)
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Muster", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw FetchError.unavailable("GitHub status check failed for \(ref.slug)")
        }
        struct APIState: Decodable {
            let state: String?
            let merged: Bool?
            let merged_at: String?
        }
        let decoded = try JSONDecoder().decode(APIState.self, from: data)
        if decoded.merged == true || decoded.merged_at != nil { return .merged }
        if decoded.state?.lowercased() == "closed" { return .closed }
        return .open
    }

    private static func locateGH() -> String? {
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func fetchWithGH(_ ref: Reference, executable: String) async throws -> Summary {
        let repo = "\(ref.owner)/\(ref.repo)"
        let temp = FileManager.default.temporaryDirectory
        async let viewResult = CommandRunner.execute(
            [
                executable, "pr", "view", "\(ref.number)", "--repo", repo,
                "--json", "title,author,state,baseRefName,headRefName,additions,deletions,changedFiles,body,comments",
            ],
            in: temp, timeout: 20, sandboxed: false
        )
        async let diffResult = CommandRunner.execute(
            [executable, "pr", "diff", "\(ref.number)", "--repo", repo],
            in: temp, timeout: 20, sandboxed: false
        )
        let (view, diff) = await (viewResult, diffResult)
        guard view.exitCode == 0, let data = view.output.data(using: .utf8) else {
            throw FetchError.unavailable("gh pr view failed: \(view.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        struct Payload: Decodable {
            struct Author: Decodable { let login: String? }
            struct CommentItem: Decodable {
                let author: Author?
                let body: String?
            }
            let title: String?
            let author: Author?
            let state: String?
            let baseRefName: String?
            let headRefName: String?
            let additions: Int?
            let deletions: Int?
            let changedFiles: Int?
            let body: String?
            let comments: [CommentItem]?
        }
        let decoded = try JSONDecoder().decode(Payload.self, from: data)
        let comments = (decoded.comments ?? []).compactMap { item -> Comment? in
            guard let body = item.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty else { return nil }
            return Comment(author: item.author?.login ?? "unknown", body: body)
        }
        return Summary(
            reference: ref,
            title: decoded.title ?? "PR #\(ref.number)",
            author: decoded.author?.login ?? "unknown",
            state: decoded.state ?? "OPEN",
            baseRef: decoded.baseRefName ?? "main",
            headRef: decoded.headRefName ?? "",
            additions: decoded.additions ?? 0,
            deletions: decoded.deletions ?? 0,
            changedFiles: decoded.changedFiles ?? 0,
            body: decoded.body ?? "",
            diff: diff.exitCode == 0 ? diff.output : "",
            comments: comments
        )
    }

    private static func fetchWithPublicAPI(_ ref: Reference) async throws -> Summary {
        let base = "https://api.github.com/repos/\(ref.owner)/\(ref.repo)/pulls/\(ref.number)"
        guard let metaURL = URL(string: base) else {
            throw FetchError.invalidReference(ref.slug)
        }
        var metaReq = URLRequest(url: metaURL)
        metaReq.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        metaReq.setValue("Muster", forHTTPHeaderField: "User-Agent")
        metaReq.timeoutInterval = 20

        var diffReq = URLRequest(url: metaURL)
        diffReq.setValue("application/vnd.github.v3.diff", forHTTPHeaderField: "Accept")
        diffReq.setValue("Muster", forHTTPHeaderField: "User-Agent")
        diffReq.timeoutInterval = 20

        let (metaData, metaResp) = try await URLSession.shared.data(for: metaReq)
        guard let http = metaResp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (metaResp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 {
                throw FetchError.unavailable("GitHub returned 404 for \(ref.slug). For private repositories, sign in with `gh auth login`.")
            }
            throw FetchError.unavailable("GitHub API returned HTTP \(status) for \(ref.slug).")
        }
        struct APIPayload: Decodable {
            struct User: Decodable { let login: String? }
            struct Branch: Decodable { let ref: String? }
            let title: String?
            let user: User?
            let state: String?
            let base: Branch?
            let head: Branch?
            let additions: Int?
            let deletions: Int?
            let changed_files: Int?
            let body: String?
        }
        let decoded = try JSONDecoder().decode(APIPayload.self, from: metaData)
        let diffText: String
        if let (diffData, diffResp) = try? await URLSession.shared.data(for: diffReq),
           let diffHTTP = diffResp as? HTTPURLResponse, (200..<300).contains(diffHTTP.statusCode) {
            diffText = String(decoding: diffData, as: UTF8.self)
        } else {
            diffText = ""
        }
        return Summary(
            reference: ref,
            title: decoded.title ?? "PR #\(ref.number)",
            author: decoded.user?.login ?? "unknown",
            state: (decoded.state ?? "open").uppercased(),
            baseRef: decoded.base?.ref ?? "main",
            headRef: decoded.head?.ref ?? "",
            additions: decoded.additions ?? 0,
            deletions: decoded.deletions ?? 0,
            changedFiles: decoded.changed_files ?? 0,
            body: decoded.body ?? "",
            diff: diffText,
            comments: []
        )
    }
}
