import Foundation
@testable import MusterCore
import Testing

@MainActor @Suite(.serialized) struct Review27Tests {
    private func startedJob() async throws -> ServerScene {
        let request = call("run_command", #"{"command":"make","background":true}"#)
        let s = try await ServerScene([[request], [.text("Started.")]])
        await s.send("start")
        #expect(await s.answer(try await s.waiting(), true) == taken)
        #expect(await s.ended() == .done)
        await eventually { s.model.rest.server?.jobs.last?.status == .running }
        return s
    }
    @Test func workerAloneRestarts() async throws {
        let s = try await startedJob()
        defer { s.end() }
        s.workspace.restart()
        for _ in 0..<100 {
            if s.model.rest.server?.jobs.last?.status == .lost { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(s.model.rest.server?.jobs.last?.status == .lost)
        #expect(s.workspace.commands == ["make"])
    }
    @Test func stopDuringAnOutage() async throws {
        let s = try await startedJob()
        defer { s.end() }
        s.workspace.shut(true)
        _ = await s.ask("stop") { $0.teammate = "Ada" }
        try await Task.sleep(for: .milliseconds(80))
        s.workspace.shut(false)
        for _ in 0..<100 {
            if s.model.rest.server?.jobs.last?.status == .stopped { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(s.model.rest.server?.jobs.last?.status == .stopped)
        #expect(s.workspace.commands == ["make"])
    }
    @Test func failedFollowUpIsNotQueued() async throws {
        let s = try await ServerScene([[command("make")],[.text("OK")]])
        defer { s.end() }
        await s.send("first")
        let card = try await s.waiting()
        try s.model.saveNow()
        let fm = FileManager.default
        let saved = s.base.appendingPathComponent("saved.json")
        try fm.moveItem(at:s.state,to:saved)
        try fm.createDirectory(at:s.state,withIntermediateDirectories:false)
        let id = UUID()
        let answer = await s.send("rejected follow-up",id:id)
        try fm.removeItem(at:s.state)
        try fm.moveItem(at:saved,to:s.state)
        guard case .failure = answer else { Issue.record("No storage error"); return }
        #expect(s.model.message(id,in:s.ada) == nil)
        #expect(await s.answer(card,false) == taken)
        _ = await s.ended()
        let persisted = try #require(try ServerFile(folder:s.configuration.data).open())
        #expect(!persisted.conversations.contains { $0.messages.contains { $0.id == id } })
        #expect(!s.brain.requests.contains { $0.turns.contains { $0.content?.contains("rejected follow-up") == true } })
    }
}

private struct LostReply: RemoteTransport {
    let line: MemoryWorkspace.Line
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
        let dict = try JSONSerialization.jsonObject(with: request) as? [String:Any]
        let op = dict?["op"] as? String
        if op == "status" { throw RemoteError.unreachable }
        let answer = try await line.exchange(request,timeout:timeout)
        if op == "command" { throw RemoteError.dropped }
        return answer
    }
}

extension Review27Tests {
    @Test func lostOutcomeBlocksEvenWithoutServerRestart() async throws {
        let s = try await ServerScene([[command("make")],[.text("finished")]])
        defer { s.end() }
        let line = LostReply(line: MemoryWorkspace.Line(s.workspace))
        s.model.reachWorkspace = { _ in line }
        try await s.model.connectRemoteWorkspace(s.workspace.id)
        await s.send("start")
        let card = try await s.waiting()
        #expect(await s.answer(card,true) == taken)
        let status = await s.ended()
        #expect(s.workspace.commands == ["make"])
        #expect(s.card(card)?.remote?.canBeAsked == true)
        #expect(status == .blocked)
        #expect(s.brain.requests.count == 1)
    }
}
