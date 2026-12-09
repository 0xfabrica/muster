import Foundation
import MusterCore
import Testing

@Suite("Activity history")
struct ActivityHistoryTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        calendar.firstWeekday = 2
        return calendar
    }

    func day(_ offset: Int, from now: Date) -> Date {
        calendar.date(byAdding: .day, value: -offset, to: now)!
    }

    @Test func streaksBusiestDayAndTeammatesComeFromMessages() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 12))!
        var state = AppState.initial()
        let lead = state.agents[0]
        let other = Agent(name: "Fleet", providerID: lead.providerID, model: "m")
        state.agents.append(other)
        func say(_ offset: Int, _ role: Role) -> ChatMessage {
            ChatMessage(role: role, content: "x", createdAt: day(offset, from: now))
        }
        // Yesterday and the two days before: a streak of three that today has not broken yet.
        // Ten days ago, the busiest day. Old work beyond a year is left out.
        state.conversations = [
            Conversation(agentID: lead.id, messages: [
                say(1, .user), say(1, .assistant), say(2, .assistant), say(3, .assistant),
                say(10, .user), say(10, .assistant), say(10, .assistant), say(10, .assistant),
                say(400, .assistant),
            ]),
            Conversation(agentID: other.id, messages: [say(3, .assistant)]),
        ]
        let history = ActivityHistory(state: state, now: now, calendar: calendar)
        #expect(history.activeDays == 4)
        #expect(history.currentStreak == 3)
        #expect(history.longestStreak == 3)
        #expect(history.messages == 9)
        #expect(history.busiest?.count == 4)
        #expect(history.busiest?.level == 4)
        #expect(history.teammates.map(\.id) == [lead.id, other.id])
        #expect(history.teammates.first?.replies == 6)
        // Full weeks: the grid starts on the first day of a week and ends today.
        #expect(calendar.component(.weekday, from: history.days[0].date) == 2)
        #expect(calendar.isDate(history.days.last!.date, inSameDayAs: now))
    }

    @Test func aQuietYearIsAllZeros() {
        let now = Date()
        let history = ActivityHistory(state: .initial(), now: now, calendar: calendar)
        #expect(history.activeDays == 0)
        #expect(history.currentStreak == 0)
        #expect(history.busiest == nil)
        #expect(history.days.allSatisfy { $0.level == 0 })
    }
}
