import Foundation

/// A teammate that checks in on its own: every so often, outside its quiet hours, it looks at
/// what it has open and writes only when there is something worth saying. Off unless set.
public struct Heartbeat: Codable, Equatable, Sendable {
    /// The fewest minutes between two beats: each one is a call to a model.
    public static let shortestMinutes = 15

    public var everyMinutes: Int
    /// Hours of the day with no beats, from `quietFrom` up to `quietUntil`, across midnight if
    /// need be. The same hour twice means none.
    public var quietFrom: Int
    public var quietUntil: Int
    /// The last beat, or when the heartbeat was switched on.
    public var lastBeat: Date?

    public init(everyMinutes: Int = 60, quietFrom: Int = 22, quietUntil: Int = 8, lastBeat: Date? = nil) {
        self.everyMinutes = max(Self.shortestMinutes, everyMinutes)
        self.quietFrom = quietFrom
        self.quietUntil = quietUntil
        self.lastBeat = lastBeat
    }

    public func isQuiet(at date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard quietFrom != quietUntil else { return false }
        let hour = calendar.component(.hour, from: date)
        return quietFrom < quietUntil
            ? (quietFrom..<quietUntil).contains(hour)
            : hour >= quietFrom || hour < quietUntil
    }

    public func isDue(at date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        nextBeat(after: date, calendar: calendar) <= date
    }

    /// When the next beat comes: a rhythm after the last one, moved to the end of the quiet
    /// hours if it falls inside them.
    public func nextBeat(after date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        // One missed while Muster was closed, or held back, is due now, not in the past.
        let due = max(date, (lastBeat ?? date).addingTimeInterval(TimeInterval(everyMinutes) * 60))
        guard isQuiet(at: due, calendar: calendar) else { return due }
        // The first whole hour that is no longer quiet.
        var hour = calendar.dateInterval(of: .hour, for: due)?.start ?? due
        for _ in 0..<24 where isQuiet(at: hour, calendar: calendar) {
            hour = hour.addingTimeInterval(3600)
        }
        return hour
    }

    /// "Every hour, quiet 22:00–08:00".
    public var summary: String {
        let rhythm = everyMinutes % 60 == 0
            ? (everyMinutes == 60 ? "Every hour" : "Every \(everyMinutes / 60) hours")
            : "Every \(everyMinutes) minutes"
        guard quietFrom != quietUntil else { return rhythm }
        return rhythm + String(format: ", quiet %02d:00–%02d:00", quietFrom, quietUntil)
    }
}

/// Something a teammate will do on its own before long, for its panel.
public struct ComingUp: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case checkIn, wakeUp, routine }

    public var kind: Kind
    public var title: String
    public var at: Date
}
