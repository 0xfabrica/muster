import Foundation
import MusterCore
import Testing

/// Calendar, reminders and contacts kept in memory, so the harness never touches the real ones.
final class FakeMacApps: MacAppsBridge, @unchecked Sendable {
    var allowed: Set<MacApp> = []
    var deny: Set<MacApp> = []
    var asked: [MacApp] = []
    var events: [CalendarEvent] = []
    var addedEvents: [(CalendarEvent, String?)] = []
    var reminders: [ReminderItem] = []
    var addedReminders: [ReminderItem] = []
    var people: [ContactCard] = []
    var lastQuery = ""
    var lastIncludeDone = false
    var failAdds = false

    func access(_ app: MacApp) -> MacAppAccess {
        if allowed.contains(app) { return .allowed }
        if deny.contains(app) { return .denied }
        return .notAsked
    }

    func requestAccess(_ app: MacApp) async -> Bool {
        asked.append(app)
        guard !deny.contains(app) else { return false }
        allowed.insert(app)
        return true
    }

    func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        guard access(.calendar) == .allowed else { throw MacAppsError.noAccess(.calendar) }
        return events.filter { $0.start >= start && $0.start < end }
    }

    func addEvent(_ event: CalendarEvent, notes: String?) async throws {
        if failAdds { throw MacAppsError.noDefaultList(.calendar) }
        addedEvents.append((event, notes))
    }

    func reminders(includeDone: Bool) async throws -> [ReminderItem] {
        guard access(.reminders) == .allowed else { throw MacAppsError.noAccess(.reminders) }
        lastIncludeDone = includeDone
        return includeDone ? reminders : reminders.filter { !$0.isDone }
    }

    func addReminder(_ reminder: ReminderItem) async throws {
        if failAdds { throw MacAppsError.noDefaultList(.reminders) }
        addedReminders.append(reminder)
    }

    func contacts(matching query: String) async throws -> [ContactCard] {
        guard access(.contacts) == .allowed else { throw MacAppsError.noAccess(.contacts) }
        lastQuery = query
        return people.filter { $0.name.localizedStandardContains(query) }
    }
}

@Suite("Mac app dates")
struct MacAppDateTests {
    let madrid = TimeZone(identifier: "Europe/Madrid")!

    @Test func parsesLocalDatesAndInstants() {
        let ten = MacAppDates.parse("2026-11-04T10:00", timeZone: madrid)
        #expect(ten == Date(timeIntervalSince1970: 1_793_782_800))
        #expect(MacAppDates.parse("2026-11-04T10:00:00", timeZone: madrid) == ten)
        #expect(MacAppDates.parse("2026-11-04 10:00", timeZone: madrid) == ten)
        #expect(MacAppDates.parse("2026-11-04T09:00:00Z") == ten)
        let day = MacAppDates.parse("2026-11-04", timeZone: madrid)
        #expect(day == Date(timeIntervalSince1970: 1_793_746_800))
        #expect(MacAppDates.parse("Thursday") == nil)
    }

    @Test func readsBackInLocalWords() {
        let ten = Date(timeIntervalSince1970: 1_793_782_800)
        #expect(MacAppDates.readable(ten, withTime: true, timeZone: madrid) == "Wed 4 Nov 10:00")
        #expect(MacAppDates.readable(ten, withTime: false, timeZone: madrid) == "Wed 4 Nov")
    }
}

@MainActor
@Suite("Mac apps in the harness", .serialized)
struct MacAppHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func harness(_ provider: ScriptedProvider, apps: FakeMacApps) -> AppModel {
        AppModel.offline(
            store: store, secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider }, macApps: apps
        ).offeringEveryTool()
    }

    @Test func theyStayOffUntilSwitchedOn() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = FakeMacApps()
        let provider = ScriptedProvider([
            [call("calendar_events", "{}")],
            [.text("I can't see it.")],
        ])
        let model = harness(provider, apps: apps)
        let agent = try #require(model.agents.first)

        #expect(model.state.macApps.isEmpty)
        #expect(await model.setMacApp(.calendar, on: true))
        #expect(apps.asked == [.calendar])
        #expect(model.isMacAppOn(.calendar))
        model.flushSave()
        #expect(try store.load()?.macApps == [.calendar])

        apps.deny = [.reminders]
        #expect(await model.setMacApp(.reminders, on: true) == false)
        #expect(!model.isMacAppOn(.reminders))
        #expect(model.macAppAccess[.reminders] == .denied)

        let fresh = FakeMacApps()
        fresh.allowed = [.calendar]
        // The next model reads what this one saved.
        model.flushSave()
        let again = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, macApps: fresh).offeringEveryTool()
        #expect(again.isMacAppOn(.calendar))
        #expect(!again.isMacAppOn(.reminders))

        model.send("what's on?", to: agent.id)
        await model.waitForReply(agent.id)
        let names = provider.received.first?.tools.map(\.name) ?? []
        #expect(names.contains("calendar_events"))
        #expect(names.contains("add_calendar_event"))
        #expect(!names.contains("list_reminders"))
        #expect(provider.received.first?.turns.first?.content?.contains("Reading is free") == true)
        #expect(provider.received.first?.turns.first?.content?.contains("Calendar") == true)
        #expect(provider.received.first?.turns.first?.content?.contains("Reminders") == false)
    }

    @Test func aRevokedAppDropsOffTheSavedList() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        state.macApps = [.calendar, .contacts]
        try store.save(state)
        let apps = FakeMacApps()
        apps.allowed = [.contacts]
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in ScriptedProvider(text: "ok") }, macApps: apps).offeringEveryTool()
        #expect(model.state.macApps == [.contacts])
        model.flushSave()
        #expect(try store.load()?.macApps == [.contacts])
    }

    @Test func readsDoNotAsk() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = FakeMacApps()
        apps.allowed = [.calendar, .reminders, .contacts]
        let thursday = try #require(MacAppDates.parse("2026-11-05T10:00"))
        apps.events = [CalendarEvent(title: "Cleaner", start: thursday, end: thursday.addingTimeInterval(3600), location: "Málaga", calendar: "Home")]
        apps.reminders = [
            ReminderItem(title: "Call Ana", due: thursday, list: "Work"),
            ReminderItem(title: "Old one", isDone: true),
        ]
        apps.people = [ContactCard(name: "Lucía Gómez", organization: "Flats", emails: ["lucia@example.com"], phones: ["600111222"])]
        let provider = ScriptedProvider([
            [call("calendar_events", #"{"from":"2026-11-05","to":"2026-11-05"}"#)],
            [.text("Cleaner at 10.")],
        ])
        let model = harness(provider, apps: apps)
        try #require(await model.setMacApp(.calendar, on: true))
        try #require(await model.setMacApp(.reminders, on: true))
        try #require(await model.setMacApp(.contacts, on: true))
        let agent = try #require(model.agents.first)
        model.send("Thursday", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(!model.isWaitingForApproval(agent.id))
        let card = try #require(model.messages(for: agent.id).compactMap(\.activity).first)
        #expect(card.kind == .macApp)
        #expect(card.status == .done)
        #expect(card.arguments == nil)
        #expect(card.app == "Calendar")
        #expect(card.output?.contains("Cleaner") == true)
        #expect(card.output?.contains("Málaga") == true)
        #expect(provider.received.last?.turns.last?.content?.contains("Cleaner") == true)

        let reminders = ScriptedProvider([[call("list_reminders", #"{"include_done":true}"#)], [.text("ok")]])
        // The next model reads what this one saved.
        model.flushSave()
        let listed = harness(reminders, apps: apps)
        listed.send("reminders", to: agent.id)
        await listed.waitForReply(agent.id)
        #expect(apps.lastIncludeDone)
        let reminderCard = try #require(listed.messages(for: agent.id).compactMap(\.activity).last)
        #expect(reminderCard.arguments == nil)
        #expect(reminderCard.app == "Reminders")
        #expect(reminderCard.output?.contains("Old one") == true)
        #expect(reminderCard.output?.contains("[done]") == true)

        let contacts = ScriptedProvider([[call("find_contact", #"{"query":"Lucía"}"#)], [.text("ok")]])
        // The next model reads what this one saved.
        listed.flushSave()
        let found = harness(contacts, apps: apps)
        found.send("her number", to: agent.id)
        await found.waitForReply(agent.id)
        #expect(apps.lastQuery == "Lucía")
        let person = try #require(found.messages(for: agent.id).compactMap(\.activity).last)
        #expect(person.output?.contains("lucia@example.com") == true)
        #expect(person.output?.contains("600111222") == true)
    }

    @Test func addingWaitsAndANoWritesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = FakeMacApps()
        apps.allowed = [.calendar, .reminders]
        let provider = ScriptedProvider([
            [call("add_calendar_event", #"{"title":"Lunch with Lucía","start":"2026-11-05T13:00","location":"Málaga","notes":"both flats"}"#)],
            [.text("It's in.")],
        ])
        let model = harness(provider, apps: apps)
        try #require(await model.setMacApp(.calendar, on: true))
        try #require(await model.setMacApp(.reminders, on: true))
        let agent = try #require(model.agents.first)

        model.send("book lunch", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        #expect(apps.addedEvents.isEmpty)
        let waiting = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        #expect(waiting.activity?.status == .waiting)
        #expect(waiting.activity?.app == "Calendar")
        #expect(waiting.activity?.arguments?.contains("Lunch with Lucía") == true)
        #expect(waiting.activity?.subject.contains("Lunch with Lucía") == true)

        model.resolveApproval(waiting.id, approve: false)
        await model.waitForReply(agent.id)
        #expect(apps.addedEvents.isEmpty)
        #expect(model.messages(for: agent.id).first { $0.id == waiting.id }?.activity?.status == .denied)
        #expect(provider.received.last?.turns.last?.content?.contains("said no") == true)

        let again = ScriptedProvider([
            [call("add_calendar_event", #"{"title":"Lunch","start":"2026-11-05"}"#)],
            [.text("Added.")],
        ])
        // The next model reads what this one saved.
        model.flushSave()
        let second = harness(again, apps: apps)
        second.send("all day", to: agent.id)
        await eventually { second.isWaitingForApproval(agent.id) }
        let card = try #require(second.messages(for: agent.id).last { $0.activity != nil })
        second.resolveApproval(card.id, approve: true)
        await second.waitForReply(agent.id)
        let added = try #require(apps.addedEvents.first)
        #expect(added.0.title == "Lunch")
        #expect(added.0.isAllDay)
        let saved = second.messages(for: agent.id).first { $0.id == card.id }?.activity
        #expect(saved?.status == .done)

        let reminder = ScriptedProvider([
            [call("add_reminder", #"{"title":"Call Ana","due":"2026-11-05T09:00","list":"Work"}"#)],
            [.text("Noted.")],
        ])
        // The next model reads what this one saved.
        second.flushSave()
        let third = harness(reminder, apps: apps)
        third.send("remind me", to: agent.id)
        await eventually { third.isWaitingForApproval(agent.id) }
        #expect(apps.addedReminders.isEmpty)
        let ask = try #require(third.messages(for: agent.id).last { $0.activity != nil })
        third.resolveApproval(ask.id, approve: true)
        await third.waitForReply(agent.id)
        #expect(apps.addedReminders.first?.title == "Call Ana")
        #expect(apps.addedReminders.first?.list == "Work")
    }

    @Test func aMissingDetailNeverAsks() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = FakeMacApps()
        apps.allowed = [.calendar]
        let provider = ScriptedProvider([
            [call("add_calendar_event", #"{"title":"Lunch"}"#)],
            [.text("I need a time.")],
        ])
        let model = harness(provider, apps: apps)
        try #require(await model.setMacApp(.calendar, on: true))
        let agent = try #require(model.agents.first)
        model.send("add it", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(!model.isWaitingForApproval(agent.id))
        #expect(apps.addedEvents.isEmpty)
        #expect(model.messages(for: agent.id).compactMap(\.activity).isEmpty)
        #expect(provider.received.last?.turns.last?.content?.contains("needs a title and a start") == true)
    }

    @Test func olderStateWithoutTheListStillOpens() throws {
        let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppState.initial()))
        var object = try #require(raw as? [String: Any])
        object.removeValue(forKey: "macApps")
        let decoded = try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.macApps.isEmpty)
    }
}
