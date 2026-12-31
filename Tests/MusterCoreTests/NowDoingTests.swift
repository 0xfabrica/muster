import Foundation
import Testing
@testable import MusterCore

@MainActor
@Suite("What a teammate is doing now", .serialized)
struct NowDoingTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func eachStepSaysWhatItDoesInAFewWords() {
        #expect(Activity(kind: .read, subject: "src/components/chat/GuestChat.tsx", status: .running).present == "Reading GuestChat.tsx")
        #expect(Activity(kind: .connector, subject: "execute_sql", status: .running, app: "Supabase").present == "Using Supabase")
        #expect(Activity(kind: .web, subject: "https://app.example.com/dashboard", status: .running).present == "Reading app.example.com")
    }

    @Test(.needsAMac) func theLineFollowsTheStepThatWaitsThenTheWrapUp() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"ls","reason":"See the files"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)
        model.setProject(directory, for: agent.id)

        model.send("list it", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let card = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        #expect(model.nowDoing(forReply: card.id) == "Waiting for your OK")

        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(agent.id)
        #expect(model.nowDoing(forReply: card.id) == "Putting it together")
    }
}

@MainActor
@Suite("Full access", .serialized)
struct FullAccessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test(.needsAMac) func aCommandRunsWithoutAskingAndTheMarkLeavesTheBody() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"echo hola","reason":"Say hi"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        var agent = try #require(model.agents.first)
        agent.fullAccess = true
        model.updateAgent(agent)
        model.setProject(directory, for: agent.id)

        model.send("say hi", to: agent.id)
        await model.waitForReply(agent.id)

        let step = try #require(model.messages(for: agent.id).compactMap(\.activity).first { $0.kind == .command })
        #expect(step.status == .done)
        #expect(!model.isWaitingForApproval(agent.id))
    }

    @Test func aFullAccessCommandLeavesTheSandbox() async throws {
        // Proving "outside the sandbox" needs a process that is not inside one already.
        guard CommandRunner.sandboxIsAvailable else { return }
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"sandbox-exec -p '(version 1)(allow default)' /usr/bin/true; echo \"sandboxed=$?\"","reason":"Try its own sandbox"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        var agent = try #require(model.agents.first)
        agent.fullAccess = true
        model.updateAgent(agent)

        model.send("try it", to: agent.id)
        await model.waitForReply(agent.id)

        let step = try #require(model.messages(for: agent.id).compactMap(\.activity).first { $0.kind == .command })
        #expect(step.status == .done)
        // The command is not wrapped by Muster, so the first sandbox it opens is allowed.
        #expect(step.output?.contains("sandboxed=0") == true)
        #expect(!model.isWaitingForApproval(agent.id))
    }

    @Test func aFullAccessCommandCanWriteOutsideItsFolder() async throws {
        // The copy says full access runs anywhere on this Mac; inside another sandbox the outer
        // fence still wins, so only a free process can show it.
        guard CommandRunner.sandboxIsAvailable else { return }
        defer { try? FileManager.default.removeItem(at: directory) }
        let outside = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("muster-full-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: outside) }
        let command = "echo hola > '\(outside.path)' && cat '\(outside.path)'"
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"\#(command)","reason":"Write outside the folder"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        var agent = try #require(model.agents.first)
        agent.fullAccess = true
        model.updateAgent(agent)

        model.send("write it", to: agent.id)
        await model.waitForReply(agent.id)

        let step = try #require(model.messages(for: agent.id).compactMap(\.activity).first { $0.kind == .command })
        #expect(step.status == .done)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "hola\n")
    }
}
