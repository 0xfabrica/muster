import Foundation
@testable import MusterCore
import Testing

@MainActor @Suite(.serialized) struct Review27cTests {
    @Test(arguments: [false, true]) func recoveredResultReachesTheNextTurn(_ removeCard: Bool) async throws {
        let first = try await ServerScene([[command("make")],[.text("Received.")]])
        first.workspace.hold()
        await first.send("Build")
        let card = try await first.waiting()
        #expect(await first.answer(card,true) == taken)
        await eventually { first.workspace.commands.count == 1 }
        let s = try await first.killed(starting:false)
        defer { s.end() }
        var state = try s.onDisk()
        if removeCard {
            state.updateConversation(for:s.ada) { $0.messages.removeAll { $0.id == card } }
            try ServerFile(folder:s.configuration.data).store.save(state)
        }
        s.workspace.release()
        try await s.start()
        let status = await s.ended()
        #expect(s.workspace.commands == ["make"])
        #expect(s.workspace.operations.contains("status"))
        #expect(status == .done || status == .blocked)
        if status != .blocked {
            #expect(s.brain.requests.count == 2)
            #expect(s.model.unsettledSteps(of:s.ada).isEmpty)
            let last = try #require(s.brain.requests.last)
            let delivered = last.turns.contains { $0.content?.contains("ran make") == true }
            print("cardRemoved=\(removeCard) status=\(String(describing:status)) commands=\(s.workspace.commands.count) providerRequests=\(s.brain.requests.count) delivered=\(delivered)")
            #expect(delivered)
        }
    }

    @Test func duplicateMessageDoesNotClearABlock() async throws {
        let s = try await ServerScene([[command("make")]])
        defer { s.end() }
        let id = UUID()
        await s.send("start",id:id)
        s.workspace.loseNextAnswer(silent:true)
        #expect(await s.answer(try await s.waiting(),true) == taken)
        try #require(await s.ended() == .blocked)
        _ = await s.send("start",id:id)
        #expect(s.model.block(of:s.ada) != nil)
        #expect(s.brain.requests.count == 1)
    }
}
