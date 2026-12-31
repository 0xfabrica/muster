import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Approval across a restart", .serialized)
struct ApprovalRestartTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func waitingCard(_ model: AppModel, _ agent: Agent) throws -> ChatMessage {
        try #require(model.messages(for: agent.id).last { $0.activity?.status == .waiting })
    }

    @Test(.needsAMac) func anApprovedCommandSurvivesQuitAndRunsOnceUnderItsOldCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let first = ScriptedProvider([
            [call("run_command", #"{"command":"echo hola","reason":"to say hi"}"#)],
        ])
        let before = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in first }.offeringEveryTool()
        let agent = try #require(before.agents.first)
        before.send("say hi", to: agent.id)
        await eventually { before.isWaitingForApproval(agent.id) }
        let waiting = try waitingCard(before, agent)
        before.flushSave()
        #expect(try store.load()?.pendingApprovals.count == 1)

        // Muster quits. The next launch is a fresh AppModel reading the state the writer left.
        let afterStore = store
        let second = ScriptedProvider([
            [call("run_command", #"{"command":"echo hola","reason":"to say hi"}"#, id: "again")],
            [.text("It said hola.")],
        ])
        let after = AppModel.offline(store: afterStore, secrets: MemorySecrets.keyed) { _, _ in second }
            .offeringEveryTool()
        let sameAgent = try #require(after.agents.first)
        #expect(after.isWaitingForApproval(sameAgent.id))
        #expect(after.pendingApproval(of: sameAgent.id)?.id == waiting.id)
        #expect(after.messages(for: sameAgent.id).first { $0.id == waiting.id }?.activity?.status == .waiting)

        after.resolveApproval(waiting.id, approve: true)
        await after.waitForReply(sameAgent.id)

        #expect(second.received.count == 2)
        let cards = after.messages(for: sameAgent.id).filter { $0.activity != nil }
        #expect(cards.count == 1)
        #expect(cards.first?.activity?.status == .done)
        #expect(cards.first?.activity?.output == "hola\n")
        #expect(after.messages(for: sameAgent.id).last?.content == "It said hola.")
        #expect(!after.isWaitingForApproval(sameAgent.id))
        after.flushSave()
        #expect(try afterStore.load()?.pendingApprovals.isEmpty == true)
    }

    @Test func aDenyAfterQuitAnswersTheWaitingCardWithoutRunningAnything() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let first = ScriptedProvider([
            [call("run_command", #"{"command":"echo nope","reason":"test"}"#)],
        ])
        let before = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in first }.offeringEveryTool()
        let agent = try #require(before.agents.first)
        before.send("go", to: agent.id)
        await eventually { before.isWaitingForApproval(agent.id) }
        let waiting = try waitingCard(before, agent)
        before.flushSave()

        let second = ScriptedProvider([[.text("Okay, I will not run it.")]])
        let after = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in second }.offeringEveryTool()
        let sameAgent = try #require(after.agents.first)
        after.resolveApproval(waiting.id, approve: false)
        await after.waitForReply(sameAgent.id)

        #expect(second.received.count == 1)
        #expect(after.messages(for: sameAgent.id).first { $0.id == waiting.id }?.activity?.status == .denied)
        #expect(after.messages(for: sameAgent.id).last?.content == "Okay, I will not run it.")
        #expect(!after.isWaitingForApproval(sameAgent.id))
    }

    @Test func anApprovalForOneCallNeverAnswersADifferentCall() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let first = ScriptedProvider([
            [call("run_command", #"{"command":"echo one","reason":"test"}"#)],
        ])
        let before = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in first }.offeringEveryTool()
        let agent = try #require(before.agents.first)
        before.send("go", to: agent.id)
        await eventually { before.isWaitingForApproval(agent.id) }
        let waiting = try waitingCard(before, agent)
        before.flushSave()

        let second = ScriptedProvider([
            [call("run_command", #"{"command":"echo two","reason":"a different action"}"#, id: "different")],
            [.text("Stopped.")],
        ])
        let after = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in second }.offeringEveryTool()
        let sameAgent = try #require(after.agents.first)
        after.resolveApproval(waiting.id, approve: true)
        await eventually { after.isWaitingForApproval(sameAgent.id) }

        let newCard = try #require(after.pendingApproval(of: sameAgent.id)?.id)
        #expect(newCard != waiting.id)
        #expect(after.messages(for: sameAgent.id).filter { $0.activity?.status == .waiting }.count == 1)
        // The different call was not auto-approved: it asks again, and nothing ran yet.
        #expect(second.received.count == 1)
        after.resolveApproval(newCard, approve: false)
        await after.waitForReply(sameAgent.id)
        #expect(after.messages(for: sameAgent.id).last?.content == "Stopped.")
    }

    @Test func aStalePendingRecordDoesNotKeepAnAnsweredCardWaiting() {
        var state = AppState.initial()
        let agent = state.agents[0]
        var card = ChatMessage(role: .assistant, content: "")
        card.activity = Activity(kind: .command, subject: "echo old", status: .waiting)
        state.conversations = [Conversation(agentID: agent.id, messages: [card])]
        state.pendingApprovals = [PendingApprovalRecord(
            id: UUID(), agentID: agent.id,
            call: ToolCall(id: "c", name: "run_command", arguments: #"{"command":"echo old"}"#)
        )]
        let migrated = state.migrated()
        #expect(migrated.pendingApprovals.isEmpty)
        #expect(migrated.conversations[0].messages[0].activity?.status == .failed)
    }

    /// A card left waiting by a quit, and the model that opens after it.
    func relaunched(_ provider: any ChatProvider) async throws -> (model: AppModel, agentID: UUID, card: UUID) {
        try store.save(AppState.initial())
        let first = ScriptedProvider([[call("run_command", #"{"command":"echo hola","reason":"to say hi"}"#)]])
        let before = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in first }.offeringEveryTool()
        let agent = try #require(before.agents.first)
        before.send("say hi", to: agent.id)
        await eventually { before.isWaitingForApproval(agent.id) }
        let card = try waitingCard(before, agent).id
        before.flushSave()
        let after = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }.offeringEveryTool()
        return (after, agent.id, card)
    }

    @Test(.needsAMac) func aYesGivenWhileTheTeammateAnswersSomethingElseIsKeptForAfter() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let busy = GatedProvider(answer: "Hello.")
        let then = ScriptedProvider([
            [call("run_command", #"{"command":"echo hola","reason":"to say hi"}"#, id: "again")],
            [.text("It said hola.")],
        ])
        let (model, agentID, card) = try await relaunched(FirstThen(busy, then))
        model.send("by the way, hello", to: agentID)
        await eventually { busy.isWaiting }
        model.resolveApproval(card, approve: true)
        busy.release()
        await eventually { model.messages(for: agentID).last?.content == "It said hola." }

        #expect(model.message(card, in: agentID)?.activity?.status == .done)
        #expect(model.message(card, in: agentID)?.activity?.output == "hola\n")
        #expect(model.messages(for: agentID).filter { $0.activity != nil }.count == 1)
    }

    @Test func aYesTheTeammateDoesNotUseSaysItDidNotRun() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, agentID, card) = try await relaunched(ScriptedProvider([[.text("Things changed.")]]))
        model.resolveApproval(card, approve: true)
        await model.waitForReply(agentID)

        #expect(model.message(card, in: agentID)?.activity?.status == .failed)
        #expect(model.message(card, in: agentID)?.activity?.output?.hasPrefix("Not run") == true)
        model.flushSave()
        // Nothing ran, so the next launch must not warn that it may have.
        #expect(try store.load()?.migrated().conversation(for: agentID).cutOff == nil)
    }

    @Test(.needsAMac) func queuedYesSurvivesASecondQuitAndIsConsumedBeforeExecution() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let busy = GatedProvider(answer: "Hello.")
        let (model, agentID, card) = try await relaunched(busy)
        model.send("hello", to: agentID)
        await eventually { busy.isWaiting }
        model.resolveApproval(card, approve: true)
        model.resolveApproval(card, approve: false)
        #expect(!model.isWaitingForApproval(agentID))
        model.flushSave()
        let queued = try #require(try store.load()?.migrated())
        #expect(queued.pendingApprovals.first?.queuedAt != nil)
        #expect(queued.conversation(for: agentID).cutOff == nil)

        let next = ScriptedProvider([
            [call("run_command", #"{"command":"echo hola","reason":"to say hi"}"#)],
            [.text("Done.")],
        ])
        let resumed = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in next }
        #expect(try store.load()?.pendingApprovals.isEmpty == true)
        await resumed.waitForReply(agentID)
        #expect(resumed.message(card, in: agentID)?.activity?.output == "hola\n")
        #expect(next.received.count == 2)
        resumed.flushSave()
        #expect(try store.load()?.migrated().pendingApprovals.isEmpty == true)
    }

    @Test func aBackupCannotReplayAQueuedYes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let busy = GatedProvider(answer: "Hello.")
        let (model, agentID, card) = try await relaunched(busy)
        model.send("hello", to: agentID)
        await eventually { busy.isWaiting }
        model.resolveApproval(card, approve: true)
        model.flushSave()
        let copy = StateStore(fileURL: directory.appendingPathComponent("copy/state.json"))
        try copy.backUp(model.state, now: .now)
        try Data("invalid".utf8).write(to: copy.fileURL)
        let recovered = AppModel.offline(store: copy, secrets: MemorySecrets.keyed)
        #expect(recovered.recoveryNote != nil)
        #expect(!recovered.isStreaming(agentID))
        #expect(recovered.state.pendingApprovals.isEmpty)
        #expect(recovered.message(card, in: agentID)?.activity?.status == .failed)
    }

    @Test func stoppingForgetsAYesThatWasWaitingItsTurn() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let busy = GatedProvider(answer: "Hello.")
        let (model, agentID, card) = try await relaunched(busy)
        model.send("hello", to: agentID)
        await eventually { busy.isWaiting }
        model.resolveApproval(card, approve: true)
        model.stop(agentID)
        await eventually { !model.isStreaming(agentID) }

        #expect(model.restartAnswers.isEmpty)
        #expect(model.restartedApproval.isEmpty)
        #expect(model.message(card, in: agentID)?.activity?.status == .failed)
    }
}

/// The first request goes to one provider and the rest to another.
private final class FirstThen: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var first: (any ChatProvider)?
    private let rest: any ChatProvider

    init(_ first: any ChatProvider, _ rest: any ChatProvider) {
        self.first = first
        self.rest = rest
    }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let next = lock.withLock { () -> any ChatProvider in
            defer { first = nil }
            return first ?? rest
        }
        return next.stream(model: model, turns: turns, tools: tools)
    }
}
