import Foundation

/// Rows the person can scan, with one action per row when the teammate offered one.
public struct DataTable: Codable, Equatable, Sendable {
    public static let maxColumns = 4
    public static let maxRows = 8

    public var title: String
    public var columns: [String]
    public var rows: [[String]]
    /// The button on each row. Nil when the table is only for reading.
    public var actionLabel: String?
    /// `draft` asks the teammate to write a draft for that row. `approve` records a yes.
    public var actionKind: String?
    /// Rows already used, so a button answers once.
    public var acted: [Int]

    public init(
        title: String, columns: [String], rows: [[String]],
        actionLabel: String? = nil, actionKind: String? = nil, acted: [Int] = []
    ) {
        self.title = title
        self.columns = columns
        self.rows = rows
        self.actionLabel = actionLabel
        self.actionKind = actionKind
        self.acted = acted
    }

    public var transcript: String {
        var lines = ["[\(title)]"]
        lines += rows.map { row in "- " + row.joined(separator: " · ") }
        return lines.joined(separator: "\n")
    }

    /// What the person did with one row, as a message back to the teammate.
    public func outcome(row index: Int) -> String? {
        guard rows.indices.contains(index) else { return nil }
        let summary = zip(columns, rows[index]).map { "\($0.0): \($0.1)" }.joined(separator: ", ")
        let label = actionLabel ?? "Do this"
        if actionKind == "approve" { return "Approved. \(summary)." }
        return "\(label). \(summary)."
    }
}

/// A small chart drawn from numbers the teammate passed.
public struct DataChart: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case bar, line }
    public struct Point: Codable, Equatable, Sendable, Identifiable {
        public var label: String
        public var value: Double
        public var id: String { label }
        public init(label: String, value: Double) {
            self.label = label
            self.value = value
        }
    }

    public static let maxPoints = 8

    public var title: String
    public var kind: Kind
    public var points: [Point]

    public init(title: String, kind: Kind, points: [Point]) {
        self.title = title
        self.kind = kind
        self.points = points
    }

    public var transcript: String {
        let body = points.map { "\($0.label) \($0.value)" }.joined(separator: ", ")
        return "[\(title): \(body)]"
    }
}

/// A longer write-up saved in the teammate's workspace, so the person can open it.
public struct WorkDocument: Codable, Equatable, Sendable {
    public var title: String
    public var path: String
    /// The opening lines, so the card says what it is without the whole file.
    public var preview: String

    public init(title: String, path: String, preview: String) {
        self.title = title
        self.path = path
        self.preview = preview
    }

    public var transcript: String { "[Document \(title), saved at \(path)]" }

    public static func preview(of body: String) -> String {
        body.split(whereSeparator: \.isNewline)
            .prefix(4)
            .map { String($0) }
            .joined(separator: "\n")
    }

    /// A file name made of the title, safe inside the workspace.
    public static func fileName(for title: String) -> String {
        let cleaned = title.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
        }
        let slug = String(cleaned).split(separator: "-").joined(separator: "-")
        let name = slug.isEmpty ? "note" : String(slug.prefix(40))
        return "notes/\(name).md"
    }
}
