import Foundation

/// A year of the crew's work, day by day, for the person's profile. Counted from the messages in
/// chats and rooms: what was asked and what came back. No tokens: Muster does not keep them.
public struct ActivityHistory: Equatable, Sendable {
    public struct Day: Equatable, Sendable {
        public var date: Date
        public var count: Int
        /// 0 for none, then 1…4 by how busy it was compared with the busiest day.
        public var level: Int
    }

    public struct Teammate: Equatable, Sendable {
        public var id: UUID
        public var replies: Int
    }

    /// Oldest first, ending today; the first starts a week, so the grid has full columns.
    public var days: [Day]
    public var activeDays: Int
    public var currentStreak: Int
    public var longestStreak: Int
    public var busiest: Day?
    public var messages: Int
    /// Who answered most, most first.
    public var teammates: [Teammate]

    public static let span = 365

    /// The same count, made on the concurrent pool: a year of messages is too much to walk while
    /// the window waits. Called from a view's task, it inherits that task's priority and
    /// cancellation rather than detaching a root of its own.
    @concurrent public static func counted(_ state: AppState, now: Date) async -> ActivityHistory {
        ActivityHistory(state: state, now: now)
    }

    public init(state: AppState, now: Date, calendar: Calendar = .autoupdatingCurrent) {
        let today = calendar.startOfDay(for: now)
        // Back a year, then to the start of that week.
        let yearAgo = calendar.date(byAdding: .day, value: -(Self.span - 1), to: today)!
        let start = calendar.dateInterval(of: .weekOfYear, for: yearAgo)?.start ?? yearAgo

        var counts: [Date: Int] = [:]
        var replies: [UUID: Int] = [:]
        func add(_ message: ChatMessage, teammate: UUID?) {
            guard !message.isError, message.activity == nil, !message.isBlank else { return }
            let day = calendar.startOfDay(for: message.createdAt)
            guard day >= start, day <= today else { return }
            counts[day, default: 0] += 1
            if message.role == .assistant, let teammate { replies[teammate, default: 0] += 1 }
        }
        for conversation in state.conversations {
            for message in conversation.messages { add(message, teammate: conversation.agentID) }
        }
        for room in state.rooms {
            for message in room.messages { add(message, teammate: message.author) }
        }

        // Levels by quartile of the days with work, so one huge day does not wash out the rest.
        let busy = counts.values.filter { $0 > 0 }.sorted()
        func quartile(_ share: Double) -> Int { busy.isEmpty ? 0 : busy[min(busy.count - 1, Int(Double(busy.count) * share))] }
        let cuts = [quartile(0.25), quartile(0.5), quartile(0.75)]
        var days: [Day] = []
        var cursor = start
        while cursor <= today {
            let count = counts[cursor] ?? 0
            // The busiest day is always the brightest, however few days there are.
            let level = count == 0 ? 0 : count == busy.last ? 4 : min(3, 1 + cuts.filter { count > $0 }.count)
            days.append(Day(date: cursor, count: count, level: level))
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        self.days = days

        let lastYear = days.filter { $0.date >= yearAgo }
        activeDays = lastYear.filter { $0.count > 0 }.count
        messages = lastYear.reduce(0) { $0 + $1.count }
        busiest = lastYear.filter { $0.count > 0 }.max { $0.count < $1.count }

        var longest = 0, run = 0
        for day in lastYear {
            run = day.count > 0 ? run + 1 : 0
            longest = max(longest, run)
        }
        longestStreak = longest
        // Today without work yet does not break a streak that ran to yesterday.
        var streak = 0
        for day in lastYear.reversed().drop(while: { $0.date == today && $0.count == 0 }) {
            guard day.count > 0 else { break }
            streak += 1
        }
        currentStreak = streak

        let known = Set(state.agents.map(\.id))
        teammates = replies.filter { known.contains($0.key) }
            .map { Teammate(id: $0.key, replies: $0.value) }
            .sorted { $0.replies > $1.replies || ($0.replies == $1.replies && $0.id.uuidString < $1.id.uuidString) }
    }
}
