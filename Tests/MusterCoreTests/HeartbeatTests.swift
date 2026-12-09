import Foundation
@testable import MusterCore
import Testing

@Suite("Heartbeat rhythm")
struct HeartbeatRhythmTests {
    let calendar = Calendar.autoupdatingCurrent

    func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    @Test func quietHoursCanCrossMidnight() {
        let night = Heartbeat(everyMinutes: 60, quietFrom: 22, quietUntil: 8)
        #expect(night.isQuiet(at: date(2, 23), calendar: calendar))
        #expect(night.isQuiet(at: date(3, 7, 59), calendar: calendar))
        #expect(!night.isQuiet(at: date(3, 8), calendar: calendar))
        #expect(!night.isQuiet(at: date(3, 12), calendar: calendar))
        let lunch = Heartbeat(everyMinutes: 60, quietFrom: 13, quietUntil: 15)
        #expect(lunch.isQuiet(at: date(2, 14), calendar: calendar))
        #expect(!lunch.isQuiet(at: date(2, 15), calendar: calendar))
        // The same hour twice means no quiet hours at all.
        #expect(!Heartbeat(everyMinutes: 60, quietFrom: 0, quietUntil: 0).isQuiet(at: date(2, 3), calendar: calendar))
    }

    @Test func aBeatComesOnceItsTimeHasPassedAndOutsideQuietHours() {
        let beat = Heartbeat(everyMinutes: 60, quietFrom: 22, quietUntil: 8, lastBeat: date(2, 10))
        #expect(!beat.isDue(at: date(2, 10, 59), calendar: calendar))
        #expect(beat.isDue(at: date(2, 11), calendar: calendar))
        #expect(beat.nextBeat(after: date(2, 10, 30), calendar: calendar) == date(2, 11))
        // A beat that would fall in the quiet hours waits for them to end.
        let late = Heartbeat(everyMinutes: 60, quietFrom: 22, quietUntil: 8, lastBeat: date(2, 21, 30))
        #expect(!late.isDue(at: date(2, 22, 30), calendar: calendar))
        #expect(late.nextBeat(after: date(2, 22, 30), calendar: calendar) == date(3, 8))
    }

    @Test func aMissedBeatIsDueNowNotInThePast() {
        let missed = Heartbeat(everyMinutes: 60, quietFrom: 22, quietUntil: 8, lastBeat: date(2, 9))
        #expect(missed.nextBeat(after: date(2, 15), calendar: calendar) == date(2, 15))
        // Missed and now quiet: when the quiet hours end.
        #expect(missed.nextBeat(after: date(2, 23), calendar: calendar) == date(3, 8))
    }

    @Test func neverMoreOftenThanTheFloor() {
        #expect(Heartbeat(everyMinutes: 1).everyMinutes == Heartbeat.shortestMinutes)
    }
}

@MainActor
@Suite("Heartbeat")
struct HeartbeatTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }
    let calendar = Calendar.autoupdatingCurrent

    func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    /// A teammate that has talked with the person once, with its heartbeat on from 10:00.
    func beating(_ provider: ScriptedProvider, now: Locked<Date>) async throws -> (AppModel, Agent) {
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, clock: { now.value })
        let agent = try #require(model.agents.first)
        #expect(agent.heartbeat == nil)
        model.send("watch the deploy for me", to: agent.id)
        await model.waitForReply(agent.id)
        model.setHeartbeat(Heartbeat(everyMinutes: 60), for: agent.id)
        return (model, agent)
    }

    @Test func aQuietBeatLeavesNothingInTheChat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 10))
        let provider = ScriptedProvider([
            [.text("Watching it.")],
            [.text("QUIET")],
        ])
        let (model, agent) = try await beating(provider, now: now)
        let before = model.messages(for: agent.id)

        now.value = date(2, 10, 59)
        #expect(model.runDueBeats().isEmpty)
        now.value = date(2, 11)
        #expect(model.runDueBeats() == [agent.id])
        await model.waitForReply(agent.id)

        #expect(model.messages(for: agent.id) == before)
        let asked = provider.received.last?.turns.last?.content ?? ""
        #expect(asked.contains("on your own"))
        #expect(asked.contains("QUIET"))
        #expect(model.agent(agent.id)?.heartbeat?.lastBeat == date(2, 11))
        #expect(model.runDueBeats().isEmpty)
    }

    @Test func aBeatWithSomethingToSaySaysIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 10))
        let provider = ScriptedProvider([
            [.text("Watching it.")],
            [.text("The deploy finished: all green.")],
        ])
        let (model, agent) = try await beating(provider, now: now)

        now.value = date(2, 11, 5)
        #expect(model.runDueBeats() == [agent.id])
        await model.waitForReply(agent.id)

        #expect(model.messages(for: agent.id).last?.content == "The deploy finished: all green.")
        // Nothing the person can see asked for it.
        #expect(model.messages(for: agent.id).filter { $0.role == .user }.count == 1)
    }

    @Test func quietHoursOffAndAnEmptyChatMeanNoBeat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 21, 30))
        let provider = ScriptedProvider([[.text("Watching it.")]])
        let (model, agent) = try await beating(provider, now: now)

        now.value = date(2, 23)
        #expect(model.runDueBeats().isEmpty)

        model.setHeartbeat(nil, for: agent.id)
        now.value = date(3, 12)
        #expect(model.runDueBeats().isEmpty)

        let fresh = model.addAgent()
        model.setHeartbeat(Heartbeat(everyMinutes: 60), for: fresh.id)
        now.value = date(3, 14)
        #expect(model.runDueBeats().isEmpty)
    }

    @Test func switchedOnInSettingsTheFirstBeatIsARhythmAway() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 9))
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in ScriptedProvider([]) }, clock: { now.value })
        var agent = try #require(model.agents.first)
        agent.heartbeat = Heartbeat(everyMinutes: 30)
        model.updateAgent(agent)
        #expect(model.agent(agent.id)?.heartbeat?.lastBeat == date(2, 9))
        #expect(model.agent(agent.id)?.heartbeat?.nextBeat(after: date(2, 9)) == date(2, 9, 30))
    }

    @Test func comingUpListsTheNextCheckInAndTheNextRunInOrder() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Locked(date(2, 10))
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in ScriptedProvider([]) }, clock: { now.value })
        let agent = try #require(model.agents.first)
        #expect(model.comingUp(for: agent.id).isEmpty)

        model.setHeartbeat(Heartbeat(everyMinutes: 60), for: agent.id)
        _ = model.addRoutine(for: agent.id, title: "Evening wrap", instructions: "Wrap up", schedule: .daily(hour: 18))
        let paused = model.addRoutine(for: agent.id, title: "Paused one", instructions: "x", schedule: .every(minutes: 10))
        var off = paused
        off.enabled = false
        model.updateRoutine(off)
        _ = model.addRoutine(for: agent.id, title: "Morning", instructions: "y", schedule: .daily(hour: 8))

        let upcoming = model.comingUp(for: agent.id)
        // The check-in at 11:00, then the earliest run that is on: 18:00 today, not 08:00 tomorrow.
        #expect(upcoming.map(\.title) == ["Check-in", "Evening wrap"])
        #expect(upcoming.map(\.at) == [date(2, 11), date(2, 18)])
        #expect(upcoming.first?.kind == .checkIn)
    }
}
