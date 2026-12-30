import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Scratchpad", .serialized)
struct ScratchpadTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func model() throws -> (AppModel, Agent) {
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if !FileManager.default.fileExists(atPath: store.fileURL.path) {
            try store.save(AppState.initial())
        }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        return (model, try #require(model.agents.first))
    }

    func tool(_ name: String, _ arguments: String = "{}") -> ToolCall {
        ToolCall(id: UUID().uuidString, name: name, arguments: arguments)
    }

    @Test func addListUpdateRemoveAndPersist() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, agent) = try model()

        let added = model.useScratchpad(tool("scratchpad_add", #"{"text":"Ask the supplier about the invoice"}"#), as: agent)
        #expect(added.hasPrefix("Added"))
        let item = try #require(model.agent(agent.id)?.scratchpad.first)
        let shortID = String(item.id.uuidString.prefix(8)).lowercased()
        #expect(added.contains(shortID))

        var listed = model.useScratchpad(tool("scratchpad_list"), as: agent)
        #expect(listed.contains("Ask the supplier about the invoice"))
        #expect(listed.contains("1 open, 0 done"))

        let updated = model.useScratchpad(tool("scratchpad_update", #"{"id":"\#(shortID)","done":true}"#), as: agent)
        #expect(updated.hasPrefix("Updated"))
        #expect(model.agent(agent.id)?.scratchpad.first?.done == true)
        listed = model.useScratchpad(tool("scratchpad_list"), as: agent)
        #expect(listed.contains("0 open, 1 done"))
        #expect(listed.contains("✓"))

        model.flushSave()
        let reloaded = try #require(try store.load())
        let savedAgent = reloaded.agents.first { $0.id == agent.id }
        #expect(savedAgent?.scratchpad.first?.text == "Ask the supplier about the invoice")
        #expect(savedAgent?.scratchpad.first?.done == true)

        let removed = model.useScratchpad(tool("scratchpad_remove", #"{"id":"\#(shortID)"}"#), as: agent)
        #expect(removed.contains("Removed"))
        #expect(model.agent(agent.id)?.scratchpad.isEmpty == true)
        #expect(model.useScratchpad(tool("scratchpad_list"), as: agent) == "Your scratchpad is empty.")
    }

    @Test func unknownIDsAndBadTextAreRefusedWithoutChangingTheList() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, agent) = try model()

        #expect(model.useScratchpad(tool("scratchpad_add", "{}"), as: agent).hasPrefix("Error:"))
        #expect(model.useScratchpad(tool("scratchpad_add", #"{"text":"   "}"#), as: agent).hasPrefix("Error:"))
        #expect(model.useScratchpad(tool("scratchpad_remove", #"{"id":"deadbeef"}"#), as: agent).hasPrefix("Error:"))
        #expect(model.useScratchpad(tool("scratchpad_update", #"{"id":"deadbeef","done":true}"#), as: agent).hasPrefix("Error:"))
        #expect(model.agent(agent.id)?.scratchpad.isEmpty == true)
    }

    @Test func scratchpadIsDeferredUntilLoadedAndShownInTheNextPrompt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try store.save(AppState.initial())
        let provider = ScriptedProvider([
            [call("tool_search", #"{"query":"select:scratchpad_add,scratchpad_list"}"#)],
            [call("scratchpad_add", #"{"text":"remember the invoice"}"#, id: "call_2")],
            [.text("Noted in my scratchpad.")],
            [.text("I still have it.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("remember the invoice", to: agent.id)
        await model.waitForReply(agent.id)

        let first = try #require(provider.received.first)
        #expect(!first.tools.contains { $0.name == "scratchpad_add" })
        #expect(first.turns.first?.content?.contains("scratchpad_add") == true)
        let second = try #require(provider.received.dropFirst().first)
        #expect(second.tools.contains { $0.name == "scratchpad_add" })
        #expect(model.agent(agent.id)?.scratchpad.first?.text == "remember the invoice")

        // A scratchpad entry is put in front of the teammate from the next answer on.
        model.send("what did I ask you to remember?", to: agent.id)
        await model.waitForReply(agent.id)
        let fourth = try #require(provider.received.dropFirst(3).first)
        #expect(fourth.turns.first?.content?.contains("remember the invoice") == true)
    }

    @Test func aCopyOfATeammateStartsWithAnEmptyScratchpad() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = StateStore(fileURL: folder.appendingPathComponent("state.json"))
        var state = AppState.initial()
        state.agents[0].scratchpad = [ScratchItem(text: "Mine only")]
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        let copy = try #require(model.duplicateAgent(state.agents[0].id))
        #expect(copy.scratchpad.isEmpty)
        #expect(model.agent(state.agents[0].id)?.scratchpad.count == 1)
    }
}
