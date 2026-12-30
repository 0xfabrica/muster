import Foundation

/// What an app sends back, without what no reader needs. Service APIs answer with links to
/// themselves, internal ids and empty fields around the few values that matter, and every one is paid
/// for on each later step of the answer. Order is kept, and text that is not JSON is left alone.
public enum LeanJSON {
    /// The same data on as few characters as it takes, one list item a line, so a saved copy can be
    /// read back by lines. Nil when `text` is not a JSON object or list.
    public static func compact(_ text: String) -> String? {
        guard let node = parse(text) else { return nil }
        return render(trimmed(node))
    }

    /// `compact` with long strings shortened until it fits, so a long list keeps all of its items
    /// instead of its first ones. Nil when it would not fit even so.
    public static func digest(_ text: String, limit: Int) -> String? {
        guard let node = parse(text).map(trimmed) else { return nil }
        for longest in [1_200, 400, 160] {
            let shown = render(clipped(node, to: longest))
            if shown.count <= limit { return shown }
        }
        return nil
    }

    private indirect enum Node {
        case object([(key: String, value: Node)])
        case array([Node])
        /// A string with its quotes, a number, true, false or null, as it was written.
        case leaf(String)
    }

    /// Named the same by many services, and never what a person or a model asks about.
    private static let internalKeys: Set<String> = ["node_id", "gravatar_id", "avatar_url"]

    private static func trimmed(_ node: Node) -> Node {
        switch node {
        case let .object(members):
            return .object(members.compactMap { key, value in
                if internalKeys.contains(key) { return nil }
                if case let .leaf(raw) = value, raw == "null" || raw == "\"\"" || isAPILink(raw) { return nil }
                return (key, trimmed(value))
            })
        case let .array(items): return .array(items.map(trimmed))
        case .leaf: return node
        }
    }

    /// A link to the service's own API, or a template for one. Links a person can open stay.
    private static func isAPILink(_ raw: String) -> Bool {
        raw.hasPrefix("\"https://api.") && !raw.contains("?") || raw.hasPrefix("\"https://") && raw.contains("{/")
    }

    private static func clipped(_ node: Node, to longest: Int) -> Node {
        switch node {
        case let .object(members): return .object(members.map { ($0.key, clipped($0.value, to: longest)) })
        case let .array(items): return .array(items.map { clipped($0, to: longest) })
        case let .leaf(raw):
            guard raw.hasPrefix("\""), raw.count > longest,
                  let value = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)), value.count > longest
            else { return node }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let short = "\(value.prefix(longest))… (+\(value.count - longest) characters)"
            return .leaf((try? encoder.encode(short)).map { String(decoding: $0, as: UTF8.self) } ?? raw)
        }
    }

    private static func render(_ node: Node) -> String {
        var out = ""
        write(node, depth: 0, into: &out)
        return out
    }

    private static func write(_ node: Node, depth: Int, into out: inout String) {
        switch node {
        case let .leaf(raw): out += raw
        case let .object(members):
            out += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { out += "," }
                out += "\"\(member.key)\":"
                write(member.value, depth: depth + 1, into: &out)
            }
            out += "}"
        case let .array(items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += depth <= 1 ? ",\n" : "," }
                write(item, depth: depth + 1, into: &out)
            }
            out += "]"
        }
    }

    // MARK: Reading

    private static func parse(_ text: String) -> Node? {
        let bytes = Array(text.utf8)
        var reader = Reader(bytes: bytes)
        reader.skipSpace()
        guard let first = reader.peek, first == UInt8(ascii: "{") || first == UInt8(ascii: "["),
              let node = reader.value(depth: 0) else { return nil }
        reader.skipSpace()
        return reader.peek == nil ? node : nil
    }

    /// Reads bytes rather than decoding into a dictionary, which would lose the order the service
    /// chose: totals come first in most answers.
    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func skipSpace() {
            while let byte = peek, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { index += 1 }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            skipSpace()
            guard peek == byte else { return false }
            index += 1
            return true
        }

        mutating func value(depth: Int) -> Node? {
            guard depth < 100 else { return nil }
            skipSpace()
            switch peek {
            case UInt8(ascii: "{"):
                index += 1
                var members: [(key: String, value: Node)] = []
                if take(UInt8(ascii: "}")) { return .object([]) }
                repeat {
                    skipSpace()
                    guard let key = string(), take(UInt8(ascii: ":")), let value = value(depth: depth + 1) else { return nil }
                    members.append((String(key.dropFirst().dropLast()), value))
                } while take(UInt8(ascii: ","))
                return take(UInt8(ascii: "}")) ? .object(members) : nil
            case UInt8(ascii: "["):
                index += 1
                var items: [Node] = []
                if take(UInt8(ascii: "]")) { return .array([]) }
                repeat {
                    guard let item = value(depth: depth + 1) else { return nil }
                    items.append(item)
                } while take(UInt8(ascii: ","))
                return take(UInt8(ascii: "]")) ? .array(items) : nil
            case UInt8(ascii: "\""):
                return string().map(Node.leaf)
            default:
                let start = index
                while let byte = peek, byte > 0x20, !"{}[]:,\"".utf8.contains(byte) { index += 1 }
                let word = String(decoding: bytes[start..<index], as: UTF8.self)
                return ["true", "false", "null"].contains(word) || Double(word) != nil ? .leaf(word) : nil
            }
        }

        /// A string as written, quotes and escapes included.
        mutating func string() -> String? {
            guard peek == UInt8(ascii: "\"") else { return nil }
            let start = index
            index += 1
            while let byte = peek {
                index += 1
                if byte == UInt8(ascii: "\\") { index += 1 }
                if byte == UInt8(ascii: "\"") { return String(decoding: bytes[start..<index], as: UTF8.self) }
            }
            return nil
        }
    }
}
