import Foundation

/// A tool call's arguments as lines a person reads before they allow it: "Location: Málaga",
/// never `{"location":"Málaga"}`.
public enum ArgumentFields {
    public struct Field: Equatable, Sendable {
        public let label: String
        public let value: String
    }

    /// What a person looks for first; anything else follows in alphabetical order.
    private static let order = ["title", "summary", "name", "subject", "to", "cc", "bcc", "start", "end",
                                "due", "due_date", "date", "time", "location", "calendar", "list", "notes", "body"]

    /// Nil when `json` is not an object.
    public static func parse(_ json: String) -> [Field]? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        let keys = object.keys.sorted { a, b in
            let left = order.firstIndex(of: a.lowercased()) ?? order.count
            let right = order.firstIndex(of: b.lowercased()) ?? order.count
            return left != right ? left < right : a < b
        }
        return keys.compactMap { key in
            guard let value = text(object[key]), !value.isEmpty else { return nil }
            return Field(label: label(key), value: value)
        }
    }

    /// The one argument that says what a call was about, for its line in the chat.
    public static func highlight(_ json: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        let telling = ["query", "q", "title", "subject", "name", "path", "url", "repo", "id"]
        return telling.lazy.compactMap { text(object[$0]) }.first { !$0.isEmpty } ?? parse(json)?.first?.value
    }

    /// `due_date` and `dueDate` both read "Due date".
    static func label(_ key: String) -> String {
        var words: [String] = []
        var current = ""
        for character in key {
            if character == "_" || character == "-" || character == " " {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else if character.isUppercase, !current.isEmpty {
                words.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        let sentence = words.map { $0.lowercased() }.joined(separator: " ")
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    static func text(_ value: Any?) -> String? {
        switch value {
        case let string as String: return string
        case let number as NSNumber:
            // JSON booleans arrive as NSNumber too.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "Yes" : "No" }
            return number.stringValue
        case let list as [Any]: return list.compactMap(text).joined(separator: ", ")
        case let object as [String: Any]:
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
            return String(data: data, encoding: .utf8)
        default: return nil
        }
    }
}

/// A calendar event a teammate wants to add, read from its arguments: a title and a start,
/// in Calendar's names or Google's.
public struct EventPreview: Equatable, Sendable {
    public let title: String
    public let start: Date
    public let end: Date?
    public let isAllDay: Bool
    public let location: String?

    /// Nil unless the arguments hold a title and a start Muster can read.
    public init?(json: String, timeZone: TimeZone = .current) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let title = (object["title"] ?? object["summary"]) as? String, !title.isEmpty,
              let startText = Self.dateText(object["start"]),
              let start = Self.date(startText, timeZone: timeZone)
        else { return nil }
        self.title = title
        self.start = start
        end = Self.dateText(object["end"]).flatMap { Self.date($0, timeZone: timeZone) }
        isAllDay = startText.count <= 10
        location = (object["location"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A plain string, or Google's `{"dateTime": …}` / `{"date": …}`.
    private static func dateText(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let object = value as? [String: Any] { return (object["dateTime"] ?? object["date"]) as? String }
        return nil
    }

    private static func date(_ text: String, timeZone: TimeZone) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            format.dateFormat = pattern
            if let date = format.date(from: text) { return date }
        }
        return nil
    }
}
