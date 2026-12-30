import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Background handoffs", .serialized)
struct BackgroundHandoffTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func backgroundAsk(_ teammate: String, _ message: String, id: String = "call_1") -> StreamEvent {
        let escaped = message.replacingOccurrences(of: "\"", with: "\\\"")
        return .toolCall(ToolCall(
            id: id, name: "ask_teammate",
            arguments: #"{"teammate":"\#(teammate)","message":"\#(escaped)","background":true}"#
        ))
    }

    @Test func theAskerMovesOnAndTheAnswerComesLaterAsAMessage() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let lead = ScriptedProvider([
            [backgroundAsk("Fleet", "Check the invoice")],
            [.text("I asked Fleet. I will follow up when the answer is in.")],
            [.text("Fleet says the invoice is paid.")],
        ])
        let fleet = GatedProvider(answer: "Fleet finished the check: the invoice is paid.\n\nOutcome: done")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            switch config.name {
            case "Anthropic": lead
            case "OpenAI": fleet
            default: ScriptedProvider(text: "ok")
            }
        }
        .offeringEveryTool()
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        let leadID = try #require(ids["Lead"])
        let fleetID = try #require(ids["Fleet"])

        model.send("Please coordinate the invoice check.", to: leadID)
        await model.waitForReply(leadID)
        await eventually { fleet.isWaiting }

        #expect(lead.received.count == 2)
        #expect(model.backgroundHandoffs.count == 1)
        let card = try #require(model.messages(for: leadID).last { $0.handoff != nil })
        #expect(card.handoff?.reply == nil)
        #expect(card.handoff?.failed == false)
        #expect(card.handoff?.request == "Check the invoice")
        #expect(model.isStreaming(fleetID))

        fleet.release()
        await eventually { lead.received.count == 3 }
        await model.waitForReply(leadID)

        let answered = try #require(model.messages(for: leadID).first { $0.id == card.id })
        #expect(answered.handoff?.reply?.contains("the invoice is paid") == true)
        #expect(answered.handoff?.outcome?.kind == .done)
        let result = try #require(model.messages(for: leadID).last { $0.author == fleetID })
        #expect(result.role == .user)
        #expect(result.content.contains("Background handoff result from Fleet"))
        #expect(model.messages(for: leadID).last?.content == "Fleet says the invoice is paid.")
        #expect(model.backgroundHandoffs.isEmpty)
        #expect(!model.isStreaming(fleetID))
    }

    @Test func stopHandoffCancelsTheWorkAndDeliversNothingToTheAsker() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let lead = ScriptedProvider([
            [backgroundAsk("Fleet", "Check something slow")],
            [.text("Started in the background.")],
        ])
        let fleet = GatedProvider(answer: "This should never arrive.")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            switch config.name {
            case "Anthropic": lead
            case "OpenAI": fleet
            default: ScriptedProvider(text: "ok")
            }
        }
        .offeringEveryTool()
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        let leadID = try #require(ids["Lead"])
        let fleetID = try #require(ids["Fleet"])

        model.send("Check this.", to: leadID)
        await model.waitForReply(leadID)
        await eventually { fleet.isWaiting }
        let id = try #require(model.backgroundHandoffs.keys.first)
        let stopped = model.useStopHandoff(
            ToolCall(id: "stop", name: "stop_handoff", arguments: #"{"handoffId":"\#(id.uuidString)"}"#),
            as: try #require(model.agent(leadID))
        )
        #expect(stopped.hasPrefix("Stopped background handoff"))
        fleet.release()
        await eventually { model.backgroundHandoffs.isEmpty && !model.isStreaming(fleetID) }

        let card = try #require(model.messages(for: leadID).first { $0.handoff?.request == "Check something slow" })
        #expect(card.handoff?.failed == true)
        #expect(card.handoff?.reply == "Stopped by you.")
        #expect(lead.received.count == 2)
        #expect(!model.messages(for: leadID).contains { $0.content.contains("Background handoff result") })
    }

    /// Lead hands work to Fleet in the background whenever it is woken; Fleet always answers.
    func crew(holds: Bool = false, fleetSays: String = "Checked.\n\nOutcome: done", lead: Looping) throws -> (model: AppModel, lead: UUID, fleet: UUID) {
        var state = AppState.demo()
        let fleetIndex = try #require(state.agents.firstIndex { $0.name == "Fleet" })
        state.agents[fleetIndex].holdsWork = holds
        try store.save(state)
        let fleet = Looping { _ in .text(fleetSays) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            switch config.name {
            case "Anthropic": lead
            case "OpenAI": fleet
            default: ScriptedProvider(text: "ok")
            }
        }
        .offeringEveryTool()
        return (model, try #require(model.agents.first { $0.name == "Lead" }).id, state.agents[fleetIndex].id)
    }

    @Test func oneRequestCannotKeepTwoTeammatesGoingForEver() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let again = backgroundAsk("Fleet", "And again")
        let lead = Looping { turns in turns.last?.role == .tool ? .text("Waiting.") : again }
        let (model, leadID, fleetID) = try crew(lead: lead)
        func handoffs() -> Int { model.messages(for: leadID).filter { $0.handoff?.request == "And again" }.count }
        func idle() -> Bool {
            model.backgroundHandoffs.isEmpty && !model.isStreaming(leadID) && !model.isStreaming(fleetID)
        }

        model.send("Check it.", to: leadID)
        await eventually { handoffs() >= AppModel.maxBackgroundHandoffsPerRequest && idle() }
        #expect(handoffs() == AppModel.maxBackgroundHandoffsPerRequest)
        #expect(idle())

        // A new message from the person is a new request.
        model.send("Once more.", to: leadID)
        await eventually { handoffs() >= 2 * AppModel.maxBackgroundHandoffsPerRequest && idle() }
        #expect(handoffs() == 2 * AppModel.maxBackgroundHandoffsPerRequest)
        #expect(idle())
    }

    @Test func stoppingTheAskerWhileAnAnswerIsHeldDoesNotWakeIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = backgroundAsk("Fleet", "Check it")
        let lead = Looping { turns in turns.last?.role == .tool ? .text("Waiting.") : start }
        let (model, leadID, _) = try crew(holds: true, lead: lead)
        model.send("Check it.", to: leadID)
        await eventually { model.messages(for: leadID).contains { $0.handoff?.hold == .waiting } && !model.isStreaming(leadID) }
        let asked = lead.count

        model.stop(leadID)
        await eventually { model.backgroundHandoffs.isEmpty }
        #expect(model.backgroundHandoffs.isEmpty)
        #expect(!model.isStreaming(leadID))
        #expect(lead.count == asked)
        #expect(!model.messages(for: leadID).contains { $0.content.contains("Background handoff result") })
    }

    @Test func aDecisionOnlyThePersonCanTakeIsMarkedAsTheirs() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = backgroundAsk("Fleet", "Check it")
        let lead = Looping { turns in
            turns.contains { ($0.content ?? "").contains("handoff result") } || turns.last?.role == .tool ? .text("Noted.") : start
        }
        let (model, leadID, _) = try crew(fleetSays: "Two ways.\n\nOutcome: needs decision — pay now or wait?", lead: lead)
        model.send("Check it.", to: leadID)
        await eventually { model.messages(for: leadID).contains { $0.content.contains("Background handoff result") } }
        let result = try #require(model.messages(for: leadID).first { $0.content.contains("Background handoff result") })
        #expect(result.content.contains("can decide this"))
        await model.waitForReply(leadID)
    }
}

/// Answers every request from the conversation it is given, for as long as it is asked.
final class Looping: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0
    private let answer: @Sendable ([ChatTurn]) -> StreamEvent

    init(_ answer: @escaping @Sendable ([ChatTurn]) -> StreamEvent) { self.answer = answer }

    var count: Int { lock.withLock { requests } }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        lock.withLock { requests += 1 }
        let event = answer(turns)
        return AsyncThrowingStream { continuation in
            continuation.yield(event)
            continuation.finish()
        }
    }
}
