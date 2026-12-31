import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Routines in the calendar")
struct CalendarFeedTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func dailyRoutinesRepeatWakeUpsAreSingleAndTheRestStayOut() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        let agent = UUID()
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 12)))
        let next = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: 8, minute: 30)))
        var paused = Routine(agentID: agent, title: "Paused", instructions: "x", schedule: .daily(hour: 9), nextRun: next)
        paused.enabled = false
        let routines = [
            Routine(agentID: agent, title: "Morning brief, inbox", instructions: "Read the inbox.\nThen summarise.",
                    schedule: .daily(hour: 8, minute: 30, weekdays: Schedule.workdays), nextRun: next),
            Routine(agentID: agent, title: "Check the deploy", instructions: "Is it up?", schedule: .once, nextRun: next),
            Routine(agentID: agent, title: "Every hour", instructions: "x", schedule: .every(hours: 1), nextRun: next),
            paused,
        ]

        let ics = RoutineCalendar.ics(routines, names: [agent: "Lead"], now: now, calendar: calendar)

        #expect(ics.hasPrefix("BEGIN:VCALENDAR\r\n"))
        #expect(ics.components(separatedBy: "BEGIN:VEVENT").count - 1 == 2)
        #expect(ics.contains("DTSTART:20261109T083000\r\n"))
        #expect(ics.contains("RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR\r\n"))
        #expect(ics.contains("SUMMARY:Morning brief\\, inbox · Lead\r\n"))
        #expect(ics.contains("DESCRIPTION:Read the inbox.\r\n"))
        // The wake-up is one event at its moment, in UTC.
        #expect(ics.contains("DTSTART:20261109T073000Z\r\n"))
        #expect(!ics.contains("Every hour"))
        #expect(!ics.contains("Paused"))
        // No line runs past 75 bytes.
        #expect(ics.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
    }

    @Test(.needsAMac) func calendarReadsTheFeedOnlyAtItsSecretAddress() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets()) { _, _ in ScriptedProvider(text: "ok") }

        await model.setCalendarFeed(true)
        let feed = try #require(model.calendarFeedURL)
        #expect(feed.scheme == "webcal")
        #expect(feed.host() == "127.0.0.1")

        var http = try #require(URLComponents(url: feed, resolvingAgainstBaseURL: false))
        http.scheme = "http"
        let (data, response) = try await URLSession.shared.data(from: try #require(http.url))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("X-WR-CALNAME:Muster routines"))

        http.path = "/routines.ics"
        let (_, wrong) = try await URLSession.shared.data(from: try #require(http.url))
        #expect((wrong as? HTTPURLResponse)?.statusCode == 404)

        await model.setCalendarFeed(false)
        #expect(model.calendarFeedURL == nil)
        #expect(!model.calendarFeedOn)
    }
}
