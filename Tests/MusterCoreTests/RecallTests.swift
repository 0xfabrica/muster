import Foundation
import MusterCore
import Testing

/// A teammate is one character across places: in a room it remembers its private chat with the
/// person, and in that chat it remembers the rooms it sits in. Nobody else's chats leak in.
@MainActor
@Suite("Recall across conversations")
struct RecallTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// Monday 2 November 2026, 21:30 in the Mac's time zone.
    nonisolated static let now: Date = {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour, components.minute) = (2026, 11, 2, 21, 30)
        return Calendar.current.date(from: components)!
    }()

    func crew(_ scripts: [String: ScriptedProvider]) throws -> (AppModel, [String: UUID]) {
        var state = AppState.demo(now: Self.now)
        state.conversations = []
        state.rooms = []
        try store.save(state)
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in scripts[config.name] ?? ScriptedProvider(text: "ok") },
            clock: { Self.now }
        )
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        return (model, ids)
    }

    @Test func inARoomATeammateRemembersItsPrivateChat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Lead runs on Anthropic, Rentals on xAI, Fleet on OpenAI.
        let lead = ScriptedProvider([
            [.text("Noted: deposits go out on Fridays.")],
            [.text("Yes, yesterday we talked about the Friday deposits.")],
        ])
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])
        let rentalsID = try #require(ids["Rentals"])

        model.send("pay the cleaning deposits every Friday", to: leadID)
        await model.waitForReply(leadID)
        model.send("Rentals only: the villa code is 4411", to: rentalsID)
        await model.waitForReply(rentalsID)

        let room = model.addRoom(name: "Oficina", memberIDs: [leadID, rentalsID])
        model.post("do you remember what we talked about in private?", to: room.id)
        await model.waitForRoom(room.id)

        let system = try #require(lead.received.last?.turns.compactMap(\.content).joined(separator: "\n"))
        #expect(system.contains("Now: Monday 2 November 2026"))
        #expect(system.contains("Your private chat with"))
        #expect(system.contains("pay the cleaning deposits every Friday"))
        #expect(system.contains("Noted: deposits go out on Fridays."))
        // Another teammate's private chat stays with that teammate.
        #expect(!system.contains("villa code"))
    }

    @Test func inAPrivateChatATeammateRemembersItsRooms() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider(text: "ok")
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])
        let rentalsID = try #require(ids["Rentals"])
        let fleetID = try #require(ids["Fleet"])

        let shared = model.addRoom(name: "Oficina", memberIDs: [leadID, rentalsID])
        model.post("the offsite is in Málaga", to: shared.id)
        await model.waitForRoom(shared.id)
        let elsewhere = model.addRoom(name: "Garage", memberIDs: [rentalsID, fleetID])
        model.post("the van needs new tyres", to: elsewhere.id)
        await model.waitForRoom(elsewhere.id)

        model.send("what did we decide?", to: leadID)
        await model.waitForReply(leadID)

        let system = try #require(lead.received.last?.turns.compactMap(\.content).joined(separator: "\n"))
        #expect(system.contains("The room \"Oficina\""))
        #expect(system.contains("the offsite is in Málaga"))
        // Lead is not in Garage.
        #expect(!system.contains("tyres"))
        // The chat it is in is the conversation itself, not a recollection.
        #expect(!system.contains("Your private chat with"))
    }

    @Test func recollectionsAreDatedAndShort() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider(text: "ok")
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])

        model.send(String(repeating: "long ", count: 400), to: leadID)
        await model.waitForReply(leadID)
        let room = model.addRoom(name: "Oficina", memberIDs: [leadID])
        model.post("hi", to: room.id)
        await model.waitForRoom(room.id)

        let system = try #require(lead.received.last?.turns.compactMap(\.content).joined(separator: "\n"))
        let recalled = try #require(system.components(separatedBy: "\n").first { $0.contains("long long") })
        #expect(recalled.count < AppModel.recallCharacters + 60)
        #expect(recalled.contains("Mon 2 Nov"))
    }
}
