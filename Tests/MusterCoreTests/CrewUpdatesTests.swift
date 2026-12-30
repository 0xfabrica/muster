import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("What the island tells")
struct CrewUpdatesTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func model(_ provider: ScriptedProvider = ScriptedProvider(text: "ok")) throws -> AppModel {
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        try store.save(AppState.demo())
        return AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
    }

    @Test func whoeverWaitsComesFirstWithWhatItAsks() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try model(ScriptedProvider([[call("run_command", #"{"command":"ls","reason":"See"}"#)], [.text("Two files.")]]))
        let fleet = try #require(model.agents.first { $0.name == "Fleet" })
        model.setProject(directory, for: fleet.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model.send("list it", to: fleet.id)
        await eventually { model.isWaitingForApproval(fleet.id) }

        let first = try #require(model.crewUpdates.first)
        #expect(first.agentID == fleet.id && first.state == .waiting && first.line == "Run ls")
        // Each teammate has one line, however much it has to say.
        #expect(Set(model.crewUpdates.map(\.id)).count == model.crewUpdates.count)

        let card = try #require(model.pendingApproval(of: fleet.id))
        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(fleet.id)
        #expect(model.crewUpdate(about: fleet.id)?.line == "Two files.")
        #expect(model.crewUpdate(about: fleet.id)?.state == .news)
    }

    @Test func aQuietCrewOffersItsLastChats() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try model()
        for agent in model.agents { model.clearConversation(agent.id) }
        #expect(model.crewUpdates.isEmpty)
        let lead = try #require(model.agents.first)
        model.append(ChatMessage(role: .assistant, content: "All set for Monday."), to: lead.id)
        model.markRead(lead.id)
        #expect(model.crewUpdates.map(\.state) == [.quiet])
        #expect(model.crewUpdates.first?.line == "All set for Monday.")
    }
}
