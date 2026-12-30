import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Brain choices")
struct BrainChoicesTests {
    func model() throws -> AppModel {
        let store = StateStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("state.json"))
        try store.save(AppState.demo())
        return AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
    }

    @Test func theCurrentModelIsAlwaysOffered() throws {
        let model = try model()
        var agent = try #require(model.agents.first)
        agent.model = "a-model-nobody-lists"
        #expect(model.ownBrainChoices(for: agent).first?.name == "a-model-nobody-lists")
        #expect(model.otherBrainChoices(for: agent, brand: \.brand).allSatisfy { $0.provider.id != agent.providerID })
    }

    @Test func searchReachesEveryReadyProvider() throws {
        let model = try model()
        let agent = try #require(model.agents.first)
        let other = try #require(model.otherBrainChoices(for: agent, brand: \.brand).first)
        let found = model.brainChoices(matching: other.provider.name.lowercased(), for: agent)
        #expect(found.contains { $0.provider.id == other.provider.id })
        #expect(model.brainChoices(matching: "  ", for: agent).isEmpty)
        #expect(model.brainChoices(matching: "no such model at all", for: agent).isEmpty)
    }

    @Test func aRowReadsAsWordsNotMarkdown() {
        #expect(ChatMessage(role: .assistant, content: "![Opening frame](https://example.com/a.png)").preview == "Opening frame")
        #expect(ChatMessage(role: .assistant, content: "See [the brief](notes/a.md) first").preview == "See the brief first")
        #expect("reload the page".sentenceStart == "Reload the page")
    }
}
