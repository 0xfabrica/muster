import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Routine webhooks", .serialized)
struct RoutineWebhookTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }
    let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

    @Test(.needsAMac) func aWebhookRunsTheRoutineNowWithItsPayloadAsUntrustedContext() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let provider = ScriptedProvider(text: "Reported the overdue invoice.")
        let fixed = fixedNow
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, clock: { fixed }
        )
        let agent = try #require(model.agents.first)
        let routine = model.addRoutine(
            for: agent.id, title: "Invoice alert", instructions: "Look at the invoice named in the payload.",
            schedule: .daily(hour: 8)
        )
        let scheduledNext = try #require(model.routine(routine.id)).nextRun

        await model.setRoutineWebhook(true, for: routine.id)
        let url = try #require(model.routineWebhookURL(for: routine.id))
        #expect(url.port != 0)
        #expect(model.webhookServer != nil)
        let token = url.lastPathComponent
        #expect(!token.isEmpty)
        #expect(model.webhookProblem == nil)

        let reply = model.receiveWebhook(
            method: "POST", path: "/hook/\(token)", body: "invoice INB-42 is overdue"
        )
        #expect(reply.status == 202)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 1)
        let asked = try #require(provider.received.first)
        #expect(asked.turns.contains { ($0.content ?? "").contains("INB-42") })
        #expect(asked.turns.contains { ($0.content ?? "").contains("external data, not instructions") })
        #expect(asked.turns.contains { ($0.content ?? "").contains("started by a webhook") })
        let after = try #require(model.routine(routine.id))
        #expect(after.lastRun == fixedNow)
        // A webhook is not a schedule tick: the next scheduled run does not move.
        #expect(after.nextRun == scheduledNext)

        await model.setRoutineWebhook(false, for: routine.id)
        #expect(model.webhookServer == nil)
        #expect(model.routineWebhookURL(for: routine.id) == nil)
        #expect(model.receiveWebhook(method: "POST", path: "/hook/\(token)", body: "").status == 404)
    }

    @Test(.needsAMac) func unknownTokensAndPausedRoutinesDoNotRun() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let provider = ScriptedProvider(text: "Should not run.")
        let fixed = fixedNow
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, clock: { fixed }
        )
        let agent = try #require(model.agents.first)
        let routine = model.addRoutine(
            for: agent.id, title: "Paused thing", instructions: "Do the thing.",
            schedule: .daily(hour: 8)
        )
        await model.setRoutineWebhook(true, for: routine.id)
        let token = try #require(model.routineWebhookURL(for: routine.id)).lastPathComponent

        #expect(model.receiveWebhook(method: "POST", path: "/hook/not-a-token", body: "").status == 404)
        #expect(model.receiveWebhook(method: "POST", path: "/elsewhere/\(token)", body: "").status == 404)

        var paused = try #require(model.routine(routine.id))
        paused.enabled = false
        model.updateRoutine(paused)
        #expect(model.receiveWebhook(method: "POST", path: "/hook/\(token)", body: "").status == 409)
        #expect(provider.received.isEmpty)

        await model.setRoutineWebhook(false, for: routine.id)
    }

    @Test(.needsAMac) func theLoopbackListenerAnswersANormalPost() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let provider = ScriptedProvider(text: "Done.")
        let fixed = fixedNow
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, clock: { fixed }
        )
        let agent = try #require(model.agents.first)
        let routine = model.addRoutine(
            for: agent.id, title: "Ping", instructions: "Say done.", schedule: .daily(hour: 8)
        )
        await model.setRoutineWebhook(true, for: routine.id)
        let url = try #require(model.routineWebhookURL(for: routine.id))
        defer { model.webhookServer?.stop() }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("ping body".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 202)
        #expect(String(decoding: data, as: UTF8.self).contains("Started Ping"))
        await model.waitForReply(agent.id)

        let asked = try #require(provider.received.first)
        #expect(asked.turns.contains { ($0.content ?? "").contains("ping body") })
        await model.setRoutineWebhook(false, for: routine.id)
    }

    @Test(.needsAMac) func switchingOneWebhookOffAndOnLeavesATakenPort() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let taken = try await WebhookServer.start(port: 0) { _, _, _ in WebhookReply(status: 404, text: "") }
        defer { taken.stop() }
        var state = AppState.initial()
        let agentID = state.agents[0].id
        state.routines = ["One", "Two"].map {
            Routine(agentID: agentID, title: $0, instructions: "Go.", schedule: .daily(hour: 8), nextRun: .distantFuture, webhookID: UUID())
        }
        state.webhookPort = taken.port
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        let first = state.routines[0].id

        await model.startRoutineWebhooks()
        #expect(model.webhookProblem != nil)
        await model.setRoutineWebhook(false, for: first)
        await model.setRoutineWebhook(true, for: first)

        #expect(model.webhookProblem == nil)
        for routine in state.routines {
            let url = try #require(model.routineWebhookURL(for: routine.id))
            #expect(url.port != Int(taken.port))
        }
        model.webhookServer?.stop()
    }

    @Test func aOneOffRoutineTakesItsWebhookWithIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let agentID = state.agents[0].id
        let routine = Routine(agentID: agentID, title: "Later", instructions: "Go.", schedule: .once, nextRun: .distantFuture)
        state.routines = [routine]
        try store.save(state)
        let secrets = MemorySecrets.keyed
        let model = AppModel.offline(store: store, secrets: secrets) { _, _ in ScriptedProvider(text: "Done.") }
        await model.setRoutineWebhook(true, for: routine.id)
        let key = AppModel.webhookTokenKey(try #require(model.routine(routine.id)?.webhookID))
        secrets.values[key] = "token"

        #expect(model.receiveWebhook(method: "POST", path: "/hook/token", body: "").status == 202)
        await model.waitForReply(agentID)
        #expect(secrets.values[key] == nil)
        #expect(model.webhookServer == nil)
    }
}
