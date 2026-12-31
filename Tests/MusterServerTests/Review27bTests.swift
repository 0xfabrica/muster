import Foundation
@testable import MusterCore
import Testing

@MainActor @Suite(.serialized) struct Review27bTests {
    @Test func aDueRoutineDoesNotClearABlockedTeammate() async throws {
        let s = try await ServerScene([[command("make")],[.text("Routine ran.")]])
        defer { s.end() }
        guard case .success = await s.ask("routine-add", {
            ($0.teammate,$0.title,$0.text,$0.schedule,$0.dryRun) = ("Ada","Scheduled","check",.every(minutes:5),false)
        }) else { Issue.record("setup failed"); return }
        await s.send("start")
        s.workspace.loseNextAnswer(silent:true)
        #expect(await s.answer(try await s.waiting(),true) == taken)
        try #require(await s.ended() == .blocked)
        s.clock.pass(301)
        _ = s.model.runDueRoutines()
        try await Task.sleep(for:.milliseconds(200))
        #expect(s.brain.requests.count == 1)
        #expect(s.run?.status == .blocked)
        #expect(s.workspace.commands == ["make"])
    }

    @Test(arguments: [1, 199, 200, 201]) func aLongConversationDoesNotHideAnUnconfirmedStep(_ count: Int) async throws {
        let first = try await ServerScene([[command("make")],[.text("Resumed without confirmation.")]])
        first.workspace.hold()
        await first.send("start")
        let card = try await first.waiting()
        #expect(await first.answer(card,true) == taken)
        await eventually { first.workspace.commands.count == 1 }
        let s = try await first.killed(starting:false)
        defer { s.end() }
        s.workspace.shut(true)
        s.workspace.release()
        s.workspace.restart()
        try await s.start()
        for i in 1...count {
            guard case .success = await s.send("queued \(i)") else { Issue.record("message not accepted"); return }
        }
        try #require(s.card(card)?.remote?.canBeAsked == true)
        s.workspace.shut(false)
        let result = await s.ended()
        #expect(result == .blocked, "Queued messages: \(count)")
        #expect(s.brain.requests.count == 1)
        #expect(s.workspace.commands == ["make"])
    }
}

extension Review27bTests {
    @Test func aBlockedRoutineDoesNotAskForTheSameCommandAgain() async throws {
        let s = try await ServerScene([[command("make")],[command("make")]])
        defer { s.end() }
        guard case .success = await s.ask("routine-add", {
            ($0.teammate,$0.title,$0.text,$0.schedule,$0.dryRun) = ("Ada","Scheduled","build",.every(minutes:5),false)
        }) else { Issue.record("setup failed"); return }
        s.clock.pass(301)
        let first = try await s.waiting()
        s.workspace.loseNextAnswer(silent:true)
        #expect(await s.answer(first,true) == taken)
        try #require(await s.ended() == .blocked)
        let original = try #require(s.run?.id)
        s.clock.pass(301)
        _ = s.model.runDueRoutines()
        try await Task.sleep(for:.milliseconds(200))
        let pending = s.model.pendingApproval(of:s.ada)
        #expect(pending == nil)
        #expect(s.run?.id == original)
        #expect(s.brain.requests.count == 1)
        #expect(s.workspace.commands == ["make"])
        if let pending { _ = await s.answer(pending.id,false) }
    }
}
