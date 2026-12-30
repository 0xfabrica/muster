import Foundation
import MusterCore
import Testing

@Suite("Schedules")
struct ScheduleTests {
    let calendar = Calendar.autoupdatingCurrent

    /// November 2026: Monday the 2nd … Sunday the 8th.
    func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    @Test func weekdaysSkipTheWeekend() {
        let brief = Schedule.daily(hour: 8, weekdays: Schedule.workdays)
        #expect(brief.next(after: date(2, 7)) == date(2, 8))
        #expect(brief.next(after: date(2, 8)) == date(3, 8))
        #expect(brief.next(after: date(6, 18)) == date(9, 8)) // Friday evening → Monday
    }

    @Test func everyDayAndIntervals() {
        #expect(Schedule.daily(hour: 19, minute: 30).next(after: date(2, 20)) == date(3, 19, 30))
        #expect(Schedule.every(hours: 3).next(after: date(2, 10)) == date(2, 13))
    }

    @Test func minuteIntervals() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(Schedule.every(minutes: 15).next(after: start) == start.addingTimeInterval(15 * 60))
        // Never more often than every five minutes: each run is a call to a model.
        #expect(Schedule.every(minutes: 2) == Schedule.every(minutes: 5))
        // Whole hours are hours.
        #expect(Schedule.every(minutes: 120) == Schedule.every(hours: 2))
        #expect(Schedule.every(minutes: 15).summary == "Every 15 minutes")
        #expect(Schedule.every(minutes: 90).summary == "Every 90 minutes")
        #expect(Schedule.every(minutes: 90).intervalMinutes == 90)
        #expect(Schedule.every(hours: 3).intervalMinutes == 180)
    }

    @Test func summariesReadLikeSentences() {
        #expect(Schedule.daily(hour: 8, weekdays: Schedule.workdays).summary == "Weekdays at 08:00")
        #expect(Schedule.daily(hour: 19, minute: 30).summary == "Every day at 19:30")
        #expect(Schedule.daily(hour: 9, weekdays: [2]).summary == "Mondays at 09:00")
        #expect(Schedule.daily(hour: 9, weekdays: [5, 2]).summary.hasPrefix("Mon"))
        #expect(Schedule.every(hours: 1).summary == "Every hour")
        #expect(Schedule.every(hours: 6).summary == "Every 6 hours")
    }

    @Test func dayWordsFromAModel() {
        #expect(Schedule.weekdays(from: ["weekdays"]) == Schedule.workdays)
        #expect(Schedule.weekdays(from: ["Mon", "thursday"]) == [2, 5])
        #expect(Schedule.weekdays(from: ["every day"]).isEmpty)
        #expect(Schedule.weekdays(from: []).isEmpty)
    }
}

@MainActor
@Suite("Routines")
struct RoutineTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }
    let calendar = Calendar.autoupdatingCurrent

    func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute, second: second))!
    }

    func model(_ provider: ScriptedProvider, now: Locked<Date>) -> AppModel {
        AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, clock: { now.value })
    }

    @Test func switchingARoutinePreservesRehearsalAndSkipsMissedRuns() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 7))
        let model = model(ScriptedProvider(text: ""), now: now)
        let agent = try #require(model.agents.first)
        let brief = model.addRoutine(for: agent.id, title: "Draft", instructions: "Write a draft.",
                                     schedule: .every(hours: 2), dryRun: true)
        model.setRoutineEnabled(false, for: brief.id)
        now.value = date(2, 12)
        #expect(model.runDueRoutines().isEmpty)
        #expect(!model.comingUp(for: agent.id).contains { $0.title == brief.title })
        model.setRoutineEnabled(true, for: brief.id)
        now.value = date(2, 13)
        model.setRoutineEnabled(true, for: brief.id)
        var expected = brief
        expected.nextRun = date(2, 14)
        #expect(model.routine(brief.id) == expected)
        #expect(model.comingUp(for: agent.id).contains { $0.title == brief.title && $0.at == expected.nextRun })
    }

    @Test func switchingAWakeUpKeepsItsTimeAndDoesNotRestoreADeletedRoutine() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 7))
        let model = model(ScriptedProvider(text: ""), now: now)
        let agent = try #require(model.agents.first)
        var once = model.addRoutine(for: agent.id, title: "Check", instructions: "Check in.", schedule: .once)
        once.nextRun = date(2, 9)
        model.updateRoutine(once)
        model.setRoutineEnabled(false, for: once.id)
        now.value = date(2, 8)
        model.setRoutineEnabled(true, for: once.id)
        #expect(model.routine(once.id) == once)
        model.deleteRoutine(once.id)
        model.setRoutineEnabled(true, for: once.id)
        #expect(model.routine(once.id) == nil)
    }

    @Test func aRoutineRunsWhenItsTimeComes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 7))
        let provider = ScriptedProvider(text: "3 check-ins today.")
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)
        let finished = Locked<[String]>([])
        model.onRoutineFinished = { _, written in finished.value.append(written) }

        let brief = model.addRoutine(
            for: agent.id, title: "Morning brief", instructions: "Summarise today's bookings.",
            schedule: .daily(hour: 8, weekdays: Schedule.workdays)
        )
        #expect(brief.nextRun == date(2, 8))
        #expect(model.runDueRoutines().isEmpty)

        now.value = date(2, 8, 1)
        #expect(model.runDueRoutines() == [brief.id])
        await model.waitForReply(agent.id)

        let messages = model.messages(for: agent.id)
        #expect(messages.first?.routineID == brief.id)
        #expect(messages.last?.content == "3 check-ins today.")
        let asked = provider.received.first?.turns.last?.content ?? ""
        #expect(asked.hasPrefix("[Scheduled routine] Summarise today's bookings."))
        #expect(asked.contains("QUIET"))
        #expect(finished.value == ["3 check-ins today."])
        #expect(model.routines(of: agent.id).first?.lastRunQuiet == false)
        let after = try #require(model.routines(of: agent.id).first)
        #expect(after.lastRun == date(2, 8, 1))
        #expect(after.nextRun == date(3, 8))
    }

    @Test func aRunWithNothingToReportLeavesNoTraceAndNoNotification() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 7))
        let provider = ScriptedProvider([[.text("Hi.")], [.text("QUIET")], [.text("2 new invoices.")]])
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)
        let finished = Locked<[String]>([])
        model.onRoutineFinished = { _, written in finished.value.append(written) }
        model.send("hello", to: agent.id)
        await model.waitForReply(agent.id)
        let before = model.messages(for: agent.id)
        let sweep = model.addRoutine(for: agent.id, title: "Inbox sweep", instructions: "Sweep.", schedule: .every(hours: 1))

        now.value = date(2, 8, 1)
        #expect(model.runDueRoutines() == [sweep.id])
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id) == before)
        #expect(finished.value.isEmpty)
        let quiet = try #require(model.routines(of: agent.id).first)
        #expect(quiet.lastRunQuiet)
        #expect(quiet.lastRun == date(2, 8, 1))

        // The next run with something to say says it, and the mark goes.
        now.value = date(2, 9, 1)
        #expect(model.runDueRoutines() == [sweep.id])
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).last?.content == "2 new invoices.")
        #expect(finished.value == ["2 new invoices."])
        #expect(model.routines(of: agent.id).first?.lastRunQuiet == false)
    }

    @Test func aRunThatFailsIsNotTakenForQuiet() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 7))
        let provider = ScriptedProvider(failure: ProviderError.http(status: 401, body: "bad key"))
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)
        let sweep = model.addRoutine(for: agent.id, title: "Inbox sweep", instructions: "Sweep.", schedule: .every(hours: 1))

        now.value = date(2, 8, 1)
        #expect(model.runDueRoutines() == [sweep.id])
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).contains { $0.routineID == sweep.id })
        #expect(model.routines(of: agent.id).first?.lastRunQuiet == false)
    }

    @Test func aBusyTeammateRunsItOnTheNextCheck() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 7))
        let gate = ScriptedProvider(text: "ok")
        let model = model(gate, now: now)
        let agent = try #require(model.agents.first)
        let brief = model.addRoutine(for: agent.id, title: "Brief", instructions: "Go.", schedule: .daily(hour: 8))

        model.send("hello", to: agent.id)
        now.value = date(2, 8, 5)
        #expect(model.runDueRoutines().isEmpty)
        await model.waitForReply(agent.id)
        #expect(model.runDueRoutines() == [brief.id])
        await model.waitForReply(agent.id)
    }

    @Test func missedRunsHappenOnceAndPausedOnesNever() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 7))
        let provider = ScriptedProvider(text: "ok")
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)
        let hourly = model.addRoutine(for: agent.id, title: "Inbox sweep", instructions: "Sweep.", schedule: .every(hours: 1))
        var paused = model.addRoutine(for: agent.id, title: "Paused", instructions: "No.", schedule: .every(hours: 1))
        paused.enabled = false
        model.updateRoutine(paused)

        // Closed all day: twelve slots missed, one run.
        now.value = date(2, 19)
        #expect(model.runDueRoutines() == [hourly.id])
        await model.waitForReply(agent.id)
        #expect(model.runDueRoutines().isEmpty)
        #expect(model.messages(for: agent.id).filter { $0.routineID != nil }.count == 1)
        #expect(model.routines(of: agent.id).first { $0.id == hourly.id }?.nextRun == date(2, 20))
    }

    @Test func teammatesScheduleAndCancelWhenAsked() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 10))
        let provider = ScriptedProvider([
            [call("schedule_routine", #"{"title":"Morning brief","instructions":"Summarise bookings","time":"08:30","days":["weekdays"]}"#)],
            [.text("Done: weekdays at 08:30.")],
            [call("cancel_routine", #"{"title":"morning"}"#)],
            [.text("Cancelled.")],
        ])
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)

        model.send("every weekday at 8:30 summarise the bookings", to: agent.id)
        await model.waitForReply(agent.id)
        let routine = try #require(model.routines(of: agent.id).first)
        #expect(routine.title == "Morning brief")
        #expect(routine.schedule == .daily(hour: 8, minute: 30, weekdays: Schedule.workdays))
        #expect(routine.nextRun == date(3, 8, 30))
        #expect(model.messages(for: agent.id).compactMap(\.activity).last?.kind == .schedule)
        #expect(provider.received.first?.tools.contains { $0.name == "schedule_routine" } == true)

        model.send("stop the morning brief", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(model.routines(of: agent.id).isEmpty)
    }

    @Test func aTeammateComesBackToItsWorkWhenItSaidItWould() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 17))
        let provider = ScriptedProvider([
            [call("come_back_later", #"{"minutes":20,"note":"Check whether the deploy finished and tell Marta."}"#)],
            [.text("The deploy is running; I'll look again in 20 minutes.")],
            [.text("The deploy finished: all green.")],
        ])
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)

        model.send("deploy it and let me know", to: agent.id)
        await model.waitForReply(agent.id)
        let back = try #require(model.routines(of: agent.id).first)
        #expect(back.schedule.kind == .once)
        #expect(back.nextRun == date(2, 17, 20))
        #expect(model.messages(for: agent.id).compactMap(\.activity).last?.kind == .schedule)

        now.value = date(2, 17, 19)
        #expect(model.runDueRoutines().isEmpty)
        now.value = date(2, 17, 20, 30)
        #expect(model.runDueRoutines() == [back.id])
        await model.waitForReply(agent.id)

        // Woken with its own note, told it set this itself, and the wake-up is gone.
        let woke = try #require(model.messages(for: agent.id).last { $0.routineID == back.id })
        #expect(woke.content == "Check whether the deploy finished and tell Marta.")
        #expect(woke.routineTitle == "Back after 20 min")
        #expect(provider.received.last?.turns.last?.content?.contains("you planned") == true)
        #expect(model.messages(for: agent.id).last?.content == "The deploy finished: all green.")
        #expect(model.routines(of: agent.id).isEmpty)
        #expect(model.runDueRoutines().isEmpty)
    }

    @Test func comingBackAtATimeAndWithinLimits() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 16, 50))
        let provider = ScriptedProvider([
            [call("come_back_later", #"{"at":"17:30","note":"Remind Marta to call the cleaner."}"#)],
            [call("come_back_later", #"{"minutes":0,"note":"Too soon"}"#)],
            [.text("Set.")],
        ])
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)

        model.send("remind me at half five to call the cleaner", to: agent.id)
        await model.waitForReply(agent.id)
        let routines = model.routines(of: agent.id)
        // At a time later today, and never sooner than a minute from now.
        #expect(routines.count == 2)
        #expect(routines.contains { $0.nextRun == date(2, 17, 30) })
        #expect(routines.contains { $0.nextRun == date(2, 16, 51) })
    }

    @Test func teammatesScheduleEveryFewMinutes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 10))
        let provider = ScriptedProvider([
            [call("schedule_routine", #"{"title":"Watch the queue","instructions":"Look at the support queue","every_minutes":10}"#)],
            [.text("Every 10 minutes.")],
        ])
        let model = model(provider, now: now)
        let agent = try #require(model.agents.first)

        model.send("check the support queue every 10 minutes", to: agent.id)
        await model.waitForReply(agent.id)
        let routine = try #require(model.routines(of: agent.id).first)
        #expect(routine.schedule == .every(minutes: 10))
        #expect(routine.nextRun == date(2, 10, 10))
    }

    @Test func runNowKeepsTheSchedule() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 10))
        let model = model(ScriptedProvider(text: "ok"), now: now)
        let agent = try #require(model.agents.first)
        let brief = model.addRoutine(for: agent.id, title: "Brief", instructions: "Go.", schedule: .daily(hour: 8))

        model.runRoutineNow(brief.id)
        await model.waitForReply(agent.id)
        #expect(model.routines(of: agent.id).first?.nextRun == date(3, 8))
        #expect(model.routines(of: agent.id).first?.lastRun == date(2, 10))
    }

    @Test func deletingATeammateDropsItsRoutines() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(ScriptedProvider(text: "ok"), now: Locked(date(2, 10)))
        let second = model.addAgent()
        model.addRoutine(for: second.id, title: "x", instructions: "y", schedule: .every(hours: 2))
        model.deleteAgent(second.id)
        #expect(model.state.routines.isEmpty)
    }

    @Test func stateFromBeforeRoutinesStillOpens() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppState.initial())) as! [String: Any]
        json.removeValue(forKey: "routines")
        let state = try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(state.routines.isEmpty)
    }
}
