import Foundation

/// How times read in the sidebar and between messages.
public struct TimeLabels: Sendable {
    public var calendar: Calendar
    public var locale: Locale

    public init(calendar: Calendar = .autoupdatingCurrent, locale: Locale = Locale(identifier: "en_GB")) {
        self.calendar = calendar
        self.locale = locale
    }

    /// Sidebar: "14:30" today, "Yesterday", a weekday within the week, else "12 Oct".
    public func short(_ date: Date, now: Date = .now) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return time(date) }
        if isYesterday(date, now: now) { return "Yesterday" }
        if let days = days(from: date, to: now), days < 7 { return format(date, "EEE") }
        return format(date, "d MMM")
    }

    /// Between messages: "Today 14:30", "Yesterday 20:30", "Mon 09:12", "12 Oct 09:12".
    public func separator(_ date: Date, now: Date = .now) -> String {
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "Today"
        } else if isYesterday(date, now: now) {
            day = "Yesterday"
        } else if let days = days(from: date, to: now), days < 7 {
            day = format(date, "EEE")
        } else {
            day = format(date, "d MMM")
        }
        return "\(day) \(time(date))"
    }

    /// For what comes next: "Today 18:00", "Tomorrow 08:00", "Fri 18:00", "12 Dec 09:00".
    public func upcoming(_ date: Date, now: Date = .now) -> String {
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "Today"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            day = "Tomorrow"
        } else if let days = days(from: now, to: date), days < 7 {
            day = format(date, "EEE")
        } else {
            day = format(date, "d MMM")
        }
        return "\(day) \(time(date))"
    }

    /// A time separator goes before the first message and after any half-hour silence.
    public static func needsSeparator(before message: ChatMessage, after previous: ChatMessage?) -> Bool {
        guard let previous else { return true }
        return message.createdAt.timeIntervalSince(previous.createdAt) > 30 * 60
    }

    private func time(_ date: Date) -> String {
        format(date, "HH:mm")
    }

    private func isYesterday(_ date: Date, now: Date) -> Bool {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return false }
        return calendar.isDate(date, inSameDayAs: yesterday)
    }

    private func days(from date: Date, to now: Date) -> Int? {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day
    }

    private func format(_ date: Date, _ template: String) -> String {
        Self.formatters.string(from: date, template: template, calendar: calendar, locale: locale)
    }

    /// Every row and separator asks for a time on each redraw, many times a second while a reply
    /// streams; building a formatter from a template costs far more than using one.
    private static let formatters = Formatters()

    private final class Formatters: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: DateFormatter] = [:]

        func string(from date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
            let key = "\(template)|\(locale.identifier)|\(calendar.identifier)|\(calendar.timeZone.identifier)"
            lock.lock()
            defer { lock.unlock() }
            if let formatter = cache[key] { return formatter.string(from: date) }
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            cache[key] = formatter
            return formatter.string(from: date)
        }
    }
}

extension ChatMessage {
    /// One line for the sidebar: first non-empty line, without markdown emphasis.
    public var preview: String {
        if let choice {
            return !choice.isSettled ? "Asked: \(choice.question)" : choice.question
        }
        if let shipPR {
            return shipPR.isWaiting ? "Ship \(shipPR.slug): \(shipPR.title)" : "\(shipPR.slug): \(shipPR.title)"
        }
        if let draft {
            return draft.kind == .email
                ? "Drafted an email\(draft.to.first.map { " to \($0)" } ?? "")"
                : "Drafted a message\(draft.channel.map { " for \($0)" } ?? "")"
        }
        if let plan { return "Plan: \(plan.summary)" }
        // Line by line from the top, stopping at the first that reads: a reply being written is
        // long and asked for on every redraw, so it is never split whole.
        var inCode = false
        var line = ""
        var rest = content[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let trimmed = rest[..<end].trimmingCharacters(in: .whitespaces)
            rest = end == rest.endIndex ? "" : rest[rest.index(after: end)...]
            if trimmed.hasPrefix("```") { inCode.toggle(); continue }
            if !inCode, !trimmed.isEmpty, trimmed.contains(where: { $0.isLetter || $0.isNumber }), !trimmed.hasPrefix("|") {
                line = trimmed
                break
            }
        }
        var text = line.trimmingCharacters(in: .whitespaces)
        // Block marks at the start: headings, bullets, quotes, numbers.
        for mark in ["###### ", "##### ", "#### ", "### ", "## ", "# ", "- ", "* ", "• ", "> "] where text.hasPrefix(mark) {
            text.removeFirst(mark.count)
            break
        }
        if let dot = text.range(of: #"^\d{1,3}[.)] "#, options: .regularExpression) { text.removeSubrange(dot) }
        // A picture or a link reads as its words, not its address.
        text = text.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        return text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}

extension String {
    /// With a capital first letter: a model writes its reasons as fragments, and a card shows sentences.
    public var sentenceStart: String { prefix(1).uppercased() + dropFirst() }
}
