import Foundation

/// What a connected app sent back, read for a person: how many results, the first of them by name,
/// and the raw text laid out. Muster keeps the start and the end of a long result, so this reads
/// JSON that stops halfway too.
public struct ToolResult: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public let title: String
        public let detail: String?
    }

    /// "5 results", "No results"; nil when it is not a list.
    public private(set) var count: String?
    /// The items that arrived whole.
    public private(set) var rows: [Row] = []
    public let isJSON: Bool
    /// JSON on indented lines; any other text as it came.
    public let laidOut: String

    public init(_ output: String) {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("{") || text.hasPrefix("[") else {
            isJSON = false
            laidOut = output
            return
        }
        isJSON = true
        laidOut = Self.layOut(text)
        guard let list = Self.list(in: Array(text.utf8)) else { return }
        rows = list.items.compactMap(Self.row)
        if let total = Self.total(in: text) ?? (list.isWhole ? list.items.count : nil) {
            count = total == 0 ? "No results" : total == 1 ? "1 result" : "\(total) results"
        }
    }

    private static func total(in text: String) -> Int? {
        guard let range = text.prefix(400).range(of: #""(total_count|totalCount|total)"\s*:\s*\d+"#, options: .regularExpression) else { return nil }
        return Int(text[range].reversed().prefix { $0.isNumber }.reversed().map(String.init).joined())
    }

    /// The first list at the top, or one level in, and its objects up to where the text was cut.
    private static func list(in bytes: [UInt8]) -> (items: [[String: Any]], isWhole: Bool)? {
        var depth = 0, inString = false, escaped = false
        var listDepth: Int?, start: Int?
        var items: [[String: Any]] = []
        for (index, byte) in bytes.enumerated() {
            if inString {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                depth += 1
                if byte == UInt8(ascii: "["), listDepth == nil, depth <= 2 {
                    // A list of words (labels, say) is a detail, not the results.
                    let next = bytes[(index + 1)...].first { ![0x20, 0x0A, 0x0D, 0x09].contains($0) }
                    if next == UInt8(ascii: "{") || next == UInt8(ascii: "]") { listDepth = depth }
                } else if byte == UInt8(ascii: "{"), let listDepth, depth == listDepth + 1 {
                    start = index
                }
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                if let listDepth {
                    if byte == UInt8(ascii: "]"), depth == listDepth { return (items, true) }
                    if byte == UInt8(ascii: "}"), depth == listDepth + 1, let from = start {
                        guard let item = try? JSONSerialization.jsonObject(with: Data(bytes[from...index])) as? [String: Any]
                        else { return (items, false) }
                        items.append(item)
                        start = nil
                    }
                }
                depth -= 1
            default: break
            }
        }
        return listDepth == nil ? nil : (items, false)
    }

    private static func row(_ item: [String: Any]) -> Row? {
        func word(_ keys: [String]) -> String? {
            keys.lazy.compactMap { ArgumentFields.text(item[$0]) }.first { !$0.isEmpty }
        }
        guard let name = word(["title", "name", "full_name", "summary", "subject", "message", "path", "login", "id"]) else { return nil }
        let line = name.split(whereSeparator: \.isNewline).first.map(String.init) ?? name
        let number = ArgumentFields.text(item["number"]).map { "#\($0) " } ?? ""
        return Row(title: number + String(line.prefix(200)), detail: word(["state", "status"])?.lowercased())
    }

    /// Indents without parsing, so a result cut in the middle still reads as lines.
    private static func layOut(_ text: String) -> String {
        var result = "", depth = 0, inString = false, escaped = false
        var characters = text.makeIterator()
        var held = characters.next()
        func newLine() { result += "\n" + String(repeating: "  ", count: max(0, depth)) }
        while let character = held {
            held = characters.next()
            if inString {
                result.append(character)
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"":
                inString = true
                result.append(character)
            case "{", "[":
                result.append(character)
                while let next = held, next.isWhitespace { held = characters.next() }
                if held == "}" || held == "]" {
                    result.append(held!)
                    held = characters.next()
                } else {
                    depth += 1
                    newLine()
                }
            case "}", "]":
                depth -= 1
                newLine()
                result.append(character)
            case ",":
                result.append(character)
                newLine()
            case ":": result += ": "
            case _ where character.isWhitespace: break
            default: result.append(character)
            }
        }
        return result
    }
}

extension Activity {
    /// "search_pull_requests" and "searchPullRequests" both read "Search pull requests".
    public var toolLabel: String { ArgumentFields.label(subject) }

    /// What a search looked for, in words: the alternatives of a pattern apart, without the
    /// escapes. A pattern with groups or sets is left as written, since cutting it would lie.
    public static func searchTerms(_ pattern: String) -> [String] {
        var terms: [String] = [], current = "", escaped = false
        for character in pattern {
            if escaped {
                // `\(` is a parenthesis; `\b` or `\d` mean something, so they stay.
                if character.isLetter || character.isNumber { current.append("\\") }
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if "([{".contains(character) {
                return [pattern]
            } else if character == "|" {
                terms.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        terms.append(current)
        let shown = terms.filter { !$0.isEmpty }
        return escaped || shown.isEmpty ? [pattern] : shown
    }
}
