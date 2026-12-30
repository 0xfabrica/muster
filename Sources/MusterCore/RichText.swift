import Foundation

/// A reply cut into the blocks a chat bubble draws: paragraphs, headings, lists, task lists,
/// quotes, code and tables. Inline marks (bold, links, `code`) stay in the text for the view to
/// render. Streaming-safe: an unclosed code fence is a code block that is still growing.
public enum RichBlock: Equatable, Sendable {
    public struct TaskItem: Equatable, Sendable {
        public var done: Bool
        public var text: String

        public init(done: Bool, text: String) {
            self.done = done
            self.text = text
        }
    }

    public enum MediaKind: Equatable, Sendable {
        case image
        case video
    }

    case paragraph(String)
    case heading(level: Int, text: String)
    case bullets([String])
    case tasks([TaskItem])
    case numbered(start: Int, items: [String])
    case quote(String)
    case code(language: String?, text: String)
    case table(header: [String], rows: [[String]])
    case media(kind: MediaKind, alt: String, url: String)
    case rule

    public static func parse(_ text: String) -> [RichBlock] {
        guard !text.isEmpty else { return [] }
        var blocks: [RichBlock] = []
        var paragraph: [String] = []
        let normalized = text.contains("\r") ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        let lines = normalized.components(separatedBy: "\n")
        var index = 0

        func flush() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code: ``` or ~~~, with an optional language.
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix(3))
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(language: language.isEmpty ? nil : language.lowercased(), text: code.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }

            if let heading = Self.heading(trimmed) {
                flush()
                blocks.append(heading)
                index += 1
                continue
            }

            if trimmed.count >= 3, Set(trimmed.replacingOccurrences(of: " ", with: "")).count == 1,
               let mark = trimmed.first, "-*_".contains(mark) {
                flush()
                blocks.append(.rule)
                index += 1
                continue
            }

            // Task list items (- [ ] / - [x]) before regular bullets.
            if Self.taskItem(trimmed) != nil {
                flush()
                var items: [TaskItem] = []
                while index < lines.count {
                    let current = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let item = Self.taskItem(current) else { break }
                    items.append(item)
                    index += 1
                    while index < lines.count, lines[index].hasPrefix("  ") {
                        let cont = lines[index].trimmingCharacters(in: .whitespaces)
                        guard !cont.isEmpty,
                              Self.taskItem(cont) == nil,
                              Self.bullet(cont) == nil,
                              Self.numbered(cont) == nil
                        else { break }
                        items[items.count - 1].text += " " + cont
                        index += 1
                    }
                }
                blocks.append(.tasks(items))
                continue
            }

            if Self.bullet(trimmed) != nil {
                flush()
                var items: [String] = []
                while index < lines.count {
                    let current = lines[index].trimmingCharacters(in: .whitespaces)
                    guard Self.taskItem(current) == nil, let item = Self.bullet(current) else { break }
                    items.append(item)
                    index += 1
                    // A wrapped line that is indented belongs to the item above it.
                    while index < lines.count, lines[index].hasPrefix("  ") {
                        let cont = lines[index].trimmingCharacters(in: .whitespaces)
                        guard !cont.isEmpty,
                              Self.taskItem(cont) == nil,
                              Self.bullet(cont) == nil,
                              Self.numbered(cont) == nil
                        else { break }
                        items[items.count - 1] += " " + cont
                        index += 1
                    }
                }
                blocks.append(.bullets(items))
                continue
            }

            if let first = Self.numbered(trimmed) {
                flush()
                var items: [String] = []
                while index < lines.count {
                    let current = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let item = Self.numbered(current) else { break }
                    items.append(item.text)
                    index += 1
                    while index < lines.count, lines[index].hasPrefix("  ") {
                        let cont = lines[index].trimmingCharacters(in: .whitespaces)
                        guard !cont.isEmpty,
                              Self.numbered(cont) == nil,
                              Self.bullet(cont) == nil
                        else { break }
                        items[items.count - 1] += " " + cont
                        index += 1
                    }
                }
                blocks.append(.numbered(start: first.number, items: items))
                continue
            }

            if trimmed.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while index < lines.count {
                    let current = lines[index].trimmingCharacters(in: .whitespaces)
                    guard current.hasPrefix(">") else { break }
                    quoted.append(String(current.dropFirst()).trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }

            // A table: a row of cells with |, then a |---|---| (or ---|---) divider line.
            if trimmed.contains("|"), index + 1 < lines.count, Self.isTableDivider(lines[index + 1]) {
                flush()
                let header = Self.cells(trimmed)
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let rowLine = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, rowLine.contains("|") else { break }
                    var row = Self.cells(rowLine)
                    if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
                    rows.append(Array(row.prefix(header.count)))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            if let media = Self.mediaBlock(trimmed) {
                flush()
                blocks.append(media)
                index += 1
                continue
            }

            paragraph.append(line)
            index += 1
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> RichBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return .heading(level: hashes, text: line.dropFirst(hashes).trimmingCharacters(in: .whitespaces))
    }

    private static func taskItem(_ line: String) -> TaskItem? {
        for prefix in ["- ", "* ", "+ "] where line.hasPrefix(prefix) {
            let rest = line.dropFirst(prefix.count)
            if rest.hasPrefix("[ ] ") {
                return TaskItem(done: false, text: String(rest.dropFirst(4)))
            }
            if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") {
                return TaskItem(done: true, text: String(rest.dropFirst(4)))
            }
        }
        return nil
    }

    private static func bullet(_ line: String) -> String? {
        for mark in ["- ", "* ", "• ", "+ "] where line.hasPrefix(mark) {
            return String(line.dropFirst(mark.count))
        }
        return nil
    }

    private static func numbered(_ line: String) -> (number: Int, text: String)? {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3, let number = Int(digits) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return (number, String(rest.dropFirst(2)))
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("|") && trimmed.contains("-")
            && trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static let videoExtensions: Set<String> = ["mp4", "mov", "webm", "m4v"]
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "avif", "tiff", "svg"]

    /// Parses a standalone media line: `![alt](url)`, a workspace path in place of the url, `[label](https://…/clip.mp4)`, or a bare
    /// direct video URL on its own line.
    private static func mediaBlock(_ line: String) -> RichBlock? {
        // 1. Markdown image: ![alt](url)
        if line.hasPrefix("!["),
           let mid = line.range(of: "]("),
           line.hasSuffix(")") {
            let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<mid.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let rawURL = String(line[mid.upperBound..<line.index(before: line.endIndex)])
                .trimmingCharacters(in: .whitespaces)
            if let path = workspacePath(rawURL) {
                let name = (path as NSString).lastPathComponent
                let video = videoExtensions.contains((path as NSString).pathExtension.lowercased())
                return .media(kind: video ? .video : .image, alt: alt.isEmpty ? name : alt, url: path)
            }
            guard let url = validMediaURL(rawURL) else { return nil }
            let kind: MediaKind = isVideoURL(url) ? .video : .image
            let caption = alt.isEmpty ? url.lastPathComponent : alt
            return .media(kind: kind, alt: caption, url: rawURL)
        }
        // 2. Markdown link pointing directly to a video file: [Title](https://.../out.mp4)
        if line.hasPrefix("["),
           let mid = line.range(of: "]("),
           line.hasSuffix(")") {
            let label = String(line[line.index(after: line.startIndex)..<mid.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let rawURL = String(line[mid.upperBound..<line.index(before: line.endIndex)])
                .trimmingCharacters(in: .whitespaces)
            guard let url = validMediaURL(rawURL), isVideoURL(url) else { return nil }
            let caption = label.isEmpty ? url.lastPathComponent : label
            return .media(kind: .video, alt: caption, url: rawURL)
        }
        // 3. Bare direct video URL on its own line.
        if !line.contains(" "), let url = validMediaURL(line), isVideoURL(url) {
            return .media(kind: .video, alt: url.lastPathComponent, url: line)
        }
        return nil
    }

    /// A picture or video named by its path, like `media/hero.png`. Whether it is there, and inside
    /// the teammate's folder, is for the view to check.
    private static func workspacePath(_ raw: String) -> String? {
        let path = raw.removingPercentEncoding ?? raw
        let ext = (path as NSString).pathExtension.lowercased()
        guard !path.contains(":"), !path.hasPrefix("//"), !path.hasPrefix("~"),
              videoExtensions.contains(ext) || imageExtensions.contains(ext) else { return nil }
        return path
    }

    private static func validMediaURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              url.user == nil, url.password == nil else { return nil }
        if scheme == "file" {
            guard url.host?.isEmpty != false, url.path.hasPrefix("/"),
                  isVideoURL(url) || imageExtensions.contains(url.pathExtension.lowercased())
            else { return nil }
        } else {
            guard scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return nil }
        }
        return url
    }

    private static func isVideoURL(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    /// Counts lines in O(n) without splitting into a temporary array.
    public static func lineCount(of text: String) -> Int {
        var count = 1
        for byte in text.utf8 where byte == 0x0A { count += 1 }
        return count
    }

    /// Returns the first `limit` lines of `text` without allocating an array of all lines.
    public static func firstLines(of text: String, limit: Int) -> String {
        guard limit > 0 else { return "" }
        var seen = 0
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "\n" {
                seen += 1
                if seen == limit { return String(text[..<idx]) }
            }
            idx = text.index(after: idx)
        }
        return text
    }

    /// Counts added and removed lines in a unified diff in a single pass with zero array allocation.
    public static func diffStats(in code: String) -> (added: Int, removed: Int) {
        var added = 0
        var removed = 0
        var start = code.startIndex
        while start < code.endIndex {
            let end = code[start...].firstIndex(of: "\n") ?? code.endIndex
            let line = code[start..<end]
            if line.hasPrefix("+") && !line.hasPrefix("+++") {
                added += 1
            } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                removed += 1
            }
            start = end < code.endIndex ? code.index(after: end) : end
        }
        return (added, removed)
    }

    private static func cells(_ line: String) -> [String] {
        var row = line
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// Colors for code, by token. A small lexer that knows comments, strings, numbers, diffs, JSON,
/// HTML/CSS, and the keywords most replies use (Swift, JS/TS, Python, shell, Go, Rust, SQL);
/// anything else is plain text, which is always correct if less colorful.
public enum CodeToken: Equatable, Sendable {
    case plain, keyword, string, number, comment, type, added, removed

    public struct Span: Equatable, Sendable {
        public var range: Range<String.Index>
        public var token: CodeToken
    }

    public static func spans(in code: String, language: String?) -> [Span] {
        let language = (language ?? "").lowercased()
        if language == "diff" || language == "patch" {
            return diffSpans(in: code)
        }
        if language == "json" || language == "jsonc" {
            return jsonSpans(in: code)
        }
        if language == "html" || language == "xml" || language == "svg" {
            return markupSpans(in: code)
        }
        let hashComments = ["python", "py", "bash", "sh", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml"].contains(language)
        let slashComments = !["python", "py", "bash", "sh", "zsh", "shell", "yaml", "yml", "toml", "sql"].contains(language)
        let dashComments = language == "sql"
        var spans: [Span] = []
        var index = code.startIndex

        func add(_ start: String.Index, _ end: String.Index, _ token: CodeToken) {
            if token != .plain { spans.append(Span(range: start..<end, token: token)) }
        }

        while index < code.endIndex {
            let char = code[index]
            let rest = code[index...]

            if (slashComments && rest.hasPrefix("//")) || (hashComments && char == "#")
                || (dashComments && rest.hasPrefix("--")) {
                let end = code[index...].firstIndex(of: "\n") ?? code.endIndex
                add(index, end, .comment)
                index = end
                continue
            }
            if slashComments && rest.hasPrefix("/*") {
                let end = code.range(of: "*/", range: code.index(index, offsetBy: 2)..<code.endIndex)?.upperBound ?? code.endIndex
                add(index, end, .comment)
                index = end
                continue
            }
            if char == "\"" || char == "'" || char == "`" {
                var end = code.index(after: index)
                while end < code.endIndex, code[end] != char, code[end] != "\n" || char == "`" {
                    if code[end] == "\\" { end = code.index(end, offsetBy: 2, limitedBy: code.endIndex) ?? code.endIndex; continue }
                    end = code.index(after: end)
                }
                end = end < code.endIndex ? code.index(after: end) : end
                add(index, end, .string)
                index = end
                continue
            }
            if char.isNumber {
                let end = code[index...].firstIndex { !($0.isNumber || $0 == "." || $0 == "_" || $0.isHexDigit || $0 == "x") } ?? code.endIndex
                add(index, end, .number)
                index = end
                continue
            }
            if char.isLetter || char == "_" || char == "@" || char == "$" {
                let end = code[code.index(after: index)...].firstIndex { !($0.isLetter || $0.isNumber || $0 == "_") } ?? code.endIndex
                let word = String(code[index..<end])
                if keywords.contains(word) || keywords.contains(word.lowercased()) && language == "sql" {
                    add(index, end, .keyword)
                } else if let first = word.first, first.isUppercase, word.count > 1, word.contains(where: \.isLowercase) {
                    add(index, end, .type)
                }
                index = end
                continue
            }
            index = code.index(after: index)
        }
        return spans
    }

    private static func diffSpans(in code: String) -> [Span] {
        var spans: [Span] = []
        var start = code.startIndex
        while start < code.endIndex {
            let end = code[start...].firstIndex(of: "\n") ?? code.endIndex
            let line = code[start..<end]
            if line.hasPrefix("@@") {
                spans.append(Span(range: start..<end, token: .type))
            } else if line.hasPrefix("+++") || line.hasPrefix("---") {
                spans.append(Span(range: start..<end, token: .comment))
            } else if line.hasPrefix("+") {
                spans.append(Span(range: start..<end, token: .added))
            } else if line.hasPrefix("-") {
                spans.append(Span(range: start..<end, token: .removed))
            }
            start = end < code.endIndex ? code.index(after: end) : end
        }
        return spans
    }

    private static func jsonSpans(in code: String) -> [Span] {
        var spans: [Span] = []
        var index = code.startIndex
        while index < code.endIndex {
            let char = code[index]
            let rest = code[index...]
            if rest.hasPrefix("//") {
                let end = code[index...].firstIndex(of: "\n") ?? code.endIndex
                spans.append(Span(range: index..<end, token: .comment))
                index = end
                continue
            }
            if char == "\"" {
                var end = code.index(after: index)
                while end < code.endIndex, code[end] != "\"", code[end] != "\n" {
                    if code[end] == "\\" { end = code.index(end, offsetBy: 2, limitedBy: code.endIndex) ?? code.endIndex; continue }
                    end = code.index(after: end)
                }
                end = end < code.endIndex ? code.index(after: end) : end
                // A quoted string followed by ':' is an object key.
                let next = code[end...].firstIndex { !$0.isWhitespace }
                let isKey = next.map { code[$0] == ":" } ?? false
                spans.append(Span(range: index..<end, token: isKey ? .type : .string))
                index = end
                continue
            }
            if char.isNumber || (char == "-" && code.index(after: index) < code.endIndex && code[code.index(after: index)].isNumber) {
                let end = code[code.index(after: index)...].firstIndex { !($0.isNumber || ".eE+-".contains($0)) } ?? code.endIndex
                spans.append(Span(range: index..<end, token: .number))
                index = end
                continue
            }
            if char.isLetter {
                let end = code[index...].firstIndex { !$0.isLetter } ?? code.endIndex
                let word = code[index..<end]
                if word == "true" || word == "false" || word == "null" {
                    spans.append(Span(range: index..<end, token: .keyword))
                }
                index = end
                continue
            }
            index = code.index(after: index)
        }
        return spans
    }

    private static func markupSpans(in code: String) -> [Span] {
        var spans: [Span] = []
        var index = code.startIndex
        while index < code.endIndex {
            let rest = code[index...]
            if rest.hasPrefix("<!--") {
                let searchStart = code.index(index, offsetBy: 4, limitedBy: code.endIndex) ?? code.endIndex
                let end = code.range(of: "-->", range: searchStart..<code.endIndex)?.upperBound ?? code.endIndex
                spans.append(Span(range: index..<end, token: .comment))
                index = end
                continue
            }
            if code[index] == "<" {
                let tagEnd = code[index...].firstIndex(of: ">") ?? code.endIndex
                var cursor = code.index(after: index)
                if cursor < tagEnd, code[cursor] == "/" || code[cursor] == "!" { cursor = code.index(after: cursor) }
                let nameStart = cursor
                while cursor < tagEnd, code[cursor].isLetter || code[cursor].isNumber || code[cursor] == "-" || code[cursor] == ":" {
                    cursor = code.index(after: cursor)
                }
                if nameStart < cursor {
                    spans.append(Span(range: nameStart..<cursor, token: .keyword))
                }
                while cursor < tagEnd {
                    let ch = code[cursor]
                    if ch == "\"" || ch == "'" {
                        var end = code.index(after: cursor)
                        while end < tagEnd, code[end] != ch { end = code.index(after: end) }
                        if end < tagEnd { end = code.index(after: end) }
                        spans.append(Span(range: cursor..<end, token: .string))
                        cursor = end
                    } else if ch.isLetter || ch == "-" || ch == ":" {
                        let attrStart = cursor
                        while cursor < tagEnd, code[cursor].isLetter || code[cursor].isNumber || code[cursor] == "-" || code[cursor] == ":" {
                            cursor = code.index(after: cursor)
                        }
                        spans.append(Span(range: attrStart..<cursor, token: .type))
                    } else {
                        cursor = code.index(after: cursor)
                    }
                }
                index = tagEnd < code.endIndex ? code.index(after: tagEnd) : tagEnd
                continue
            }
            index = code.index(after: index)
        }
        return spans
    }

    /// Built from an array so a word shared by two languages is listed once without trapping.
    private static let keywords = Set<String>([
        // Swift
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "import", "return", "if", "else",
        "guard", "switch", "case", "default", "for", "in", "while", "repeat", "break", "continue", "throw", "throws",
        "try", "catch", "do", "async", "await", "public", "private", "internal", "static", "self", "Self", "nil",
        "true", "false", "init", "some", "any", "where", "defer", "inout", "mutating", "@MainActor", "@State",
        // JavaScript / TypeScript
        "const", "function", "export", "from", "new", "this", "null", "undefined", "typeof", "instanceof", "interface",
        "type", "implements", "extends", "yield", "of", "delete", "void", "as",
        // Python
        "def", "lambda", "pass", "None", "True", "False", "and", "or", "not", "is", "with", "elif", "except",
        "finally", "raise", "global", "nonlocal", "assert", "print",
        // Shell
        "then", "fi", "done", "esac", "echo", "export", "local", "sudo", "cd",
        // Go / Rust
        "package", "go", "chan", "select", "fn", "mut", "impl", "trait", "pub", "use", "mod", "match", "loop", "crate",
        // SQL (matched case-insensitively for sql only)
        "select", "insert", "update", "delete", "into", "values", "join", "left", "right", "inner", "on", "group",
        "by", "order", "limit", "having", "create", "table", "alter", "drop", "and", "or", "not", "null", "distinct",
        "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "JOIN", "ON", "GROUP", "BY", "ORDER", "LIMIT",
    ])
}

/// A table taken out of the chat: as Markdown to paste into notes, or as CSV for a spreadsheet.
public enum TableExport {
    public static func markdown(header: [String], rows: [[String]]) -> String {
        func line(_ cells: [String]) -> String {
            "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        return ([line(header), "|" + header.map { _ in " --- |" }.joined()] + rows.map(line)).joined(separator: "\n")
    }

    /// RFC 4180: a cell with a comma, quote or line break is quoted, its quotes doubled. Bold and
    /// code marks are dropped; a spreadsheet would show them as stray characters.
    public static func csv(header: [String], rows: [[String]]) -> String {
        func cell(_ value: String) -> String {
            let plain = value.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            guard plain.contains(where: { ",\"\n\r".contains($0) }) else { return plain }
            return "\"" + plain.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return ([header] + rows).map { $0.map(cell).joined(separator: ",") }.joined(separator: "\n")
    }
}
