import Foundation
import MusterCore
import Testing

@Suite("Chains")
struct ChainTests {
    @Test func handoffsInARowBecomeAChain() {
        func handoff() -> ChatMessage {
            ChatMessage(role: .assistant, content: "", handoff: Handoff(teammateID: UUID(), request: "x", reply: "y"))
        }
        let rows = TimelineRow.rows([
            ChatMessage(role: .user, content: "go"),
            handoff(), handoff(), handoff(),
            ChatMessage(role: .assistant, content: "Done."),
            handoff(),
        ])
        #expect(rows.count == 4)
        guard case let .chain(chain) = rows[1] else { Issue.record("expected a chain"); return }
        #expect(chain.count == 3)
        if case .chain = rows[3] { Issue.record("one handoff stays a card") }
    }

    @Test func theLastLineSaysHowAHandoffEnded() {
        let (reply, outcome) = HandoffOutcome.split("Both vans are booked.\n\nOutcome: done\n")
        #expect(reply == "Both vans are booked.")
        #expect(outcome == HandoffOutcome(.done))

        #expect(HandoffOutcome.split("Need a call.\n**Outcome:** needs decision — Van or minibus?").outcome
            == HandoffOutcome(.needsDecision, detail: "Van or minibus?"))
        #expect(HandoffOutcome.split("`Outcome: blocked: the bank login expired`").outcome
            == HandoffOutcome(.blocked, detail: "the bank login expired"))
        #expect(HandoffOutcome.split("Outcome: Nothing to do - already paid.").outcome
            == HandoffOutcome(.nothingToDo, detail: "already paid"))
        #expect(HandoffOutcome.split("Outcome: unfinished — the March invoices").outcome?.kind == .unfinished)
    }

    @Test func anAnswerWithoutAnOutcomeLineComesBackWhole() {
        for answer in ["All done.", "Outcome: fine", "Outcome: done.\nThen I left.", ""] {
            let (reply, outcome) = HandoffOutcome.split(answer)
            #expect(reply == answer)
            #expect(outcome == nil)
        }
    }

    @Test func theOutcomeIsReadBackWithTheAnswer() {
        let id = UUID()
        let card = ChatMessage(role: .assistant, content: "", handoff: Handoff(
            teammateID: id, request: "Quote?", reply: "Two options.",
            outcome: HandoffOutcome(.needsDecision, detail: "Van or minibus?")
        ))
        let turns = Conversation(agentID: UUID(), messages: [card]).turns(instructions: "", names: [id: "Fleet"])
        #expect(turns.first?.content == "[I asked Fleet: Quote?]\n[Fleet answered: Two options.]\n[Outcome: needs decision — Van or minibus?]")
    }

    @Test func aKeptAnswerIsNotReadBack() {
        let id = UUID()
        let kept = ChatMessage(role: .assistant, content: "", handoff: Handoff(teammateID: id, request: "Quote?", reply: "1,200 €", hold: .kept))
        let turns = Conversation(agentID: UUID(), messages: [kept]).turns(instructions: "", names: [id: "Fleet"])
        #expect(turns.first?.content == "[I asked Fleet: Quote?]\n[Fleet answered, but the person kept it back]")
    }
}

@MainActor
@Suite("Held work in the harness", .serialized)
struct HeldWorkTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func crew(_ scripts: [String: ScriptedProvider]) throws -> AppModel {
        try store.save(AppState.demo())
        return AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            scripts[config.name] ?? ScriptedProvider(text: "ok")
        }
    }

    @Test func aHeldAnswerWaitsAndTheAskerOnlyGetsItOncePassed() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([[ask("Fleet", "Quote for the minibus?")], [.text("Booking at 360 €.")]])
        let fleet = ScriptedProvider(text: "360 € both ways.")
        let model = try crew(["Anthropic": lead, "OpenAI": fleet])
        var fleetAgent = try #require(model.agents.first { $0.name == "Fleet" })
        fleetAgent.holdsWork = true
        model.updateAgent(fleetAgent)
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        model.clearConversation(leadID)

        model.send("get the minibus", to: leadID)
        await eventually { model.isWaitingForApproval(leadID) }
        let card = try #require(model.messages(for: leadID).last { $0.handoff != nil })
        #expect(card.handoff?.hold == .waiting)
        #expect(card.handoff?.reply == "360 € both ways.")
        #expect(lead.received.count == 1)

        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(leadID)
        #expect(model.messages(for: leadID).first { $0.id == card.id }?.handoff?.hold == .passed)
        #expect(lead.received.last?.turns.last?.content == "360 € both ways.")
    }

    @Test func aQuestionOnlyThePersonCanAnswerGoesToThePerson() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([[ask("Fleet", "Book transport for Friday.")], [.text("Van or minibus?")]])
        let fleet = ScriptedProvider(text: "Two fit: a van at 240 €, a minibus at 360 €.\nOutcome: needs decision — Van or minibus?")
        let model = try crew(["Anthropic": lead, "OpenAI": fleet])
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        model.clearConversation(leadID)

        model.send("sort Friday's transport", to: leadID)
        await model.waitForReply(leadID)

        // Fleet was asked for the line.
        let asked = try #require(fleet.received.first?.turns.last?.content)
        #expect(asked.hasPrefix("Lead, your teammate, writes: Book transport for Friday."))
        #expect(asked.contains("`Outcome: needs decision`"))

        let card = try #require(model.messages(for: leadID).last { $0.handoff != nil }?.handoff)
        #expect(card.reply == "Two fit: a van at 240 €, a minibus at 360 €.")
        #expect(card.outcome == HandoffOutcome(.needsDecision, detail: "Van or minibus?"))

        let result = try #require(lead.received.last?.turns.last { $0.role == .tool }?.content)
        #expect(result.hasPrefix("Two fit: a van at 240 €, a minibus at 360 €.\n\n[Outcome: needs decision — Van or minibus?]"))
        #expect(result.contains("Only \(model.userName) can decide this."))
    }

    @Test func aKeptAnswerNeverReachesTheAsker() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([[ask("Fleet", "Quote?")], [.text("Okay, stopping.")]])
        let fleet = ScriptedProvider(text: "360 €.")
        let model = try crew(["Anthropic": lead, "OpenAI": fleet])
        var fleetAgent = try #require(model.agents.first { $0.name == "Fleet" })
        fleetAgent.holdsWork = true
        model.updateAgent(fleetAgent)
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        model.clearConversation(leadID)

        model.send("quote please", to: leadID)
        await eventually { model.isWaitingForApproval(leadID) }
        let card = try #require(model.messages(for: leadID).last { $0.handoff != nil })
        model.resolveApproval(card.id, approve: false)
        await model.waitForReply(leadID)

        let result = try #require(lead.received.last?.turns.last?.content)
        #expect(result.contains("kept Fleet's answer back"))
        #expect(!result.contains("360"))
        #expect(model.messages(for: leadID).first { $0.id == card.id }?.handoff?.hold == .kept)
    }
}
