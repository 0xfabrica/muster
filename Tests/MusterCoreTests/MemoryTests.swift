import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Memory")
struct MemoryTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// The demo crew without its demo memories, so each test starts from a clean slate.
    func crew(_ scripts: [String: ScriptedProvider]) throws -> (AppModel, [String: UUID]) {
        var demo = AppState.demo()
        demo.memories = []
        try store.save(demo)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            scripts[config.name] ?? ScriptedProvider(text: "ok")
        }
        return (model, Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) }))
    }

    func system(_ provider: ScriptedProvider, call index: Int = 0) -> String {
        provider.received[index].turns.first?.content ?? ""
    }

    @Test func aRememberedFactComesBackNextTime() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Lead runs on Anthropic in the demo.
        let lead = ScriptedProvider([
            [call("remember", #"{"fact":"Marta wants totals in euros"}"#), .text("Noted.")],
            [.text("Noted.")],
            [.text("4,200 €")],
        ])
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])

        model.send("always give me totals in euros", to: leadID)
        await model.waitForReply(leadID)
        #expect(model.memories(of: leadID).map(\.text) == ["Marta wants totals in euros"])
        let line = try #require(model.messages(for: leadID).compactMap(\.activity).last)
        #expect(line.kind == .remember)

        model.clearConversation(leadID)
        model.send("what's the offsite total?", to: leadID)
        await model.waitForReply(leadID)
        #expect(system(lead, call: 2).contains("- Marta wants totals in euros"))
        // Remembering is part of the job description.
        #expect(system(lead).contains("remember"))
        #expect(lead.received[0].tools.contains { $0.name == "remember" })
    }

    @Test func sharedFactsReachEveryTeammate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([[call("remember", #"{"fact":"Office closes 24 Dec","share_with_crew":true}"#)], [.text("ok")]])
        let fleet = ScriptedProvider(text: "ok")
        let (model, ids) = try crew(["Anthropic": lead, "OpenAI": fleet])

        model.send("tell everyone we close on the 24th", to: ids["Lead"]!)
        await model.waitForReply(ids["Lead"]!)
        #expect(model.crewMemories.map(\.text) == ["Office closes 24 Dec"])
        #expect(model.memories(of: ids["Lead"]!).isEmpty)

        model.send("anything I should know?", to: ids["Fleet"]!)
        await model.waitForReply(ids["Fleet"]!)
        let fleetSystem = system(fleet)
        #expect(fleetSystem.contains("What the whole crew knows:\n- Office closes 24 Dec"))
        #expect(!fleetSystem.contains("What you remember"))
    }

    @Test func forgettingFindsTheClosestFact() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([[call("forget", #"{"fact":"lucía"}"#)], [.text("Done.")]])
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])
        model.addMemory("Lucía cleans both flats on Thursdays", owner: leadID)
        model.addMemory("Marta signs contracts herself", owner: leadID)

        model.send("Lucía quit, forget her", to: leadID)
        await model.waitForReply(leadID)

        #expect(model.memories(of: leadID).map(\.text) == ["Marta signs contracts herself"])
        #expect(lead.received.last?.turns.last?.content == "Forgot: Lucía cleans both flats on Thursdays")
    }

    @Test func theSameFactIsKeptOnce() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try crew([:])
        let first = model.addMemory("Marta wants totals in euros", owner: ids["Lead"])
        let again = model.addMemory("  marta wants TOTALS in euros ", owner: ids["Lead"])
        #expect(first?.id == again?.id)
        #expect(model.memories(of: ids["Lead"]!).count == 1)
        // Editing a memory to nothing removes it.
        var edited = try #require(first)
        edited.text = "  "
        model.updateMemory(edited)
        #expect(model.memories(of: ids["Lead"]!).isEmpty)
    }

    @Test func onlyRecentMessagesGoToTheModel() {
        let messages = (0..<(Conversation.window + 15)).map { ChatMessage(role: .user, content: "m\($0)") }
        let turns = Conversation(agentID: UUID(), messages: messages).turns(instructions: "sys")
        // The oldest drop off half a window at a time, so the opening stays cached for longer.
        #expect(turns.count == Conversation.window + 1 - Conversation.window / 2 + 15)
        #expect(turns[1].content == "m20")
        #expect(turns.last?.content == "m\(Conversation.window + 14)")
    }

    @Test func theWindowsOpeningHoldsStillForHalfAWindow() {
        let window = 10
        func opening(_ count: Int) -> String? {
            let messages = (0..<count).map { ChatMessage(role: .user, content: "m\($0)") }
            return Conversation(agentID: UUID(), messages: messages).turns(instructions: "", window: window).first?.content
        }
        #expect(opening(10) == "m0")
        #expect(opening(11) == "m5")
        #expect(opening(15) == "m5")
        #expect(opening(16) == "m10")
    }

    @Test func deletingATeammateForgetsItsMemoriesButNotTheCrews() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try crew([:])
        model.addMemory("Fleet's own note", owner: ids["Fleet"])
        model.addMemory("Crew fact", owner: nil)
        model.deleteAgent(ids["Fleet"]!)
        #expect(model.state.memories.map(\.text) == ["Crew fact"])
    }

    @Test func roomsCarryMemoryToo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider(text: "ok")
        let (model, ids) = try crew(["Anthropic": lead])
        model.addMemory("Marta prefers two options, never more", owner: ids["Lead"])
        let room = model.addRoom(name: "Plans", memberIDs: [ids["Lead"]!, ids["Fleet"]!])

        model.post("ideas?", to: room.id)
        await model.waitForRoom(room.id)
        #expect(system(lead).contains("- Marta prefers two options, never more"))
    }

    @Test func stateFromBeforeMemoryStillOpens() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppState.initial())) as! [String: Any]
        json.removeValue(forKey: "memories")
        let state = try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(state.memories.isEmpty)
    }

    @Test func clearConversationPreservesTeammateAndCrewMemories() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider(text: "Got it.")
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                                     secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)
        model.addMemory("Uses strict Swift 6.", owner: agent.id)
        model.addMemory("Ships in euros.", owner: nil)

        model.send("Hello", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(!model.messages(for: agent.id).isEmpty)

        model.clearConversation(agent.id)
        #expect(model.messages(for: agent.id).isEmpty)
        #expect(model.memories(of: agent.id).map(\.text) == ["Uses strict Swift 6."])
        #expect(model.crewMemories.map(\.text) == ["Ships in euros."])
    }

    @Test func roomMemoriesAreIsolatedPerRoomAndSurviveClearRoom() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                                     secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)
        let roomA = model.addRoom(name: "Welcomd Office", memberIDs: [agent.id])
        let roomB = model.addRoom(name: "Personal", memberIDs: [agent.id])

        model.addMemory("Target launch date is Friday.", owner: nil, roomID: roomA.id)
        model.addMemory("Global rule.", owner: nil)

        #expect(model.memories(in: roomA.id).map(\.text) == ["Target launch date is Friday."])
        #expect(model.memories(in: roomB.id).isEmpty)
        #expect(model.crewMemories.map(\.text) == ["Global rule."])
        #expect(model.memories(of: agent.id).isEmpty)

        model.clearRoom(roomA.id)
        #expect(model.memories(in: roomA.id).map(\.text) == ["Target launch date is Friday."])

        model.deleteRoom(roomA.id)
        #expect(model.memories(in: roomA.id).isEmpty)
        #expect(model.crewMemories.map(\.text) == ["Global rule."])
    }
}
