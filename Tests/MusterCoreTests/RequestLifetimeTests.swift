import Foundation
@testable import MusterCore
import Testing

@MainActor
struct RequestLifetimeTests {
    enum Ending: CaseIterable, Sendable {
        case deny, disable, emergency, stop, changeMode
    }

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test(arguments: [DesktopMode.guide, .preview], Ending.allCases)
    func queuedMutation(_ mode: DesktopMode, _ ending: Ending) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = DeterministicDesktopFixture()
        // The provider returns a write even though the read-only catalog did not offer it.
        let provider = ScriptedProvider([
            [call("tool_search", #"{"query":"select:look_at_app"}"#, id: "load")],
            [
                call("look_at_app", #"{"app":"Notes"}"#, id: "read"),
                call("remember", #"{"fact":"review sentinel"}"#, id: "later"),
            ],
            [.text("Done")],
        ])
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider },
            desktop: FakeDesktop(), nativeDesktopObserver: desktop
        )
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)
        model.submitDesktopRequest("Help", to: id, intendedApp: desktop.windowATarget.app, mode: mode)
        await eventually { model.pendingApproval(of: id) != nil }
        let card = try #require(model.pendingApproval(of: id))
        switch ending {
        case .disable: model.setComputerUse(false)
        case .emergency: model.emergencyStopDesktopSessions()
        case .stop: model.stop(id)
        case .changeMode: model.setDesktopMode(.background, for: id)
        case .deny: model.resolveApproval(card.id, approve: false)
        }
        await model.waitForReply(id)
        #expect(!model.memories(of: id).contains { $0.text == "review sentinel" })
        #expect(provider.received.count == (ending == .deny ? 3 : 2))
    }

    @Test func stopDropsOfferedWritesAndHandoffsButNextChatCanWrite() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [
                call("look_at_app", #"{"app":"Notes"}"#, id: "read"),
                call("remember", #"{"fact":"cancelled"}"#, id: "write"),
                ask("New teammate", "Cancelled request", id: "handoff"),
            ],
            [call("remember", #"{"fact":"new chat"}"#)],
            [.text("Done")],
        ])
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider },
            desktop: FakeDesktop(), nativeDesktopObserver: DeterministicDesktopFixture()
        ).offeringEveryTool()
        let id = try #require(model.agents.first?.id)
        let other = model.addAgent()
        model.setComputerUse(true)
        model.submitDesktopRequest("Check Notes", to: id, intendedApp: nil, mode: .background)
        await eventually { model.pendingApproval(of: id) != nil }
        let offered = Set(try #require(provider.received.first).tools.map(\.name))
        #expect(offered.isSuperset(of: ["remember", "ask_teammate"]))
        model.emergencyStopDesktopSessions()
        await model.waitForReply(id)
        #expect(model.messages(for: id).allSatisfy { $0.handoff == nil })
        #expect(model.messages(for: other.id).isEmpty)
        #expect(provider.received.count == 1)
        model.send("Remember this", to: id)
        await model.waitForReply(id)
        #expect(model.memories(of: id).map(\.text) == ["new chat"])
    }

    @Test func modeBounceDuringParallelWaveInvalidatesFollowingWaveAndHandoff() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, desktop: FakeDesktop())
        let agent = try #require(model.agents.first)
        let other = model.addAgent()
        model.setComputerUse(true)
        model.setDesktopMode(.background, for: agent.id)
        let scope = model.answerScope(for: agent.id)
        // Force a suspended first wave with more work than a single wave can hold.
        let reads = (0...AppModel.maxParallelToolCalls).map {
            ToolCall(id: "read-\($0)", name: "look_at_app", arguments: #"{"app":"Notes"}"#)
        }
        let handoff = ToolCall(id: "handoff", name: "ask_teammate", arguments: #"{"teammate":"New teammate","message":"Cancelled"}"#)
        let batch = Task {
            await model.runTools(
                reads + [handoff], from: agent, scope: scope, depth: 0, connectors: [:],
                knownTools: ["look_at_app", "ask_teammate"], parallelReads: ["look_at_app"]
            )
        }
        await eventually { model.pendingDesktopApprovals[agent.id]?.count == AppModel.maxParallelToolCalls }
        #expect(model.pendingDesktopApprovals[agent.id]?.count == AppModel.maxParallelToolCalls)
        model.setDesktopMode(.guide, for: agent.id)
        model.setDesktopMode(.background, for: agent.id)
        let results = await batch.value
        #expect(results.count == reads.count + 1)
        #expect(model.messages(for: agent.id).filter { $0.activity?.kind == .lookAt }.count == AppModel.maxParallelToolCalls)
        #expect(model.messages(for: other.id).isEmpty)
    }

    @Test func disablingDesktopLeavesAnUnrelatedChatRunning() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = GatedProvider(answer: "Still here")
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }
        )
        let id = try #require(model.agents.first?.id)
        let other = model.addAgent()
        model.setComputerUse(true)
        model.setDesktopMode(.guide, for: other.id)
        model.send("Hello", to: id)
        await eventually { provider.isWaiting }
        try #require(provider.isWaiting)
        model.setComputerUse(false)
        provider.release()
        await model.waitForReply(id)
        #expect(model.messages(for: id).last?.content == "Still here")
        #expect(model.desktopMode(for: other.id) == nil)
    }

    @Test func disablingBeforeFirstRoundCannotStartAnOrdinaryAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[call("remember", #"{"fact":"cancelled"}"#)], [.text("Done")]])
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }
        )
        let id = try #require(model.agents.first?.id)
        model.setComputerUse(true)
        model.submitDesktopRequest("Help", to: id, intendedApp: nil, mode: .guide)
        model.setComputerUse(false)
        await model.waitForReply(id)
        #expect(provider.received.isEmpty)
        #expect(model.memories(of: id).isEmpty)
    }

    @Test(arguments: [true, false])
    func pendingDesktopDictationCannotResumeAsOrdinaryChat(disable: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider(text: "Unexpected")
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }
        )
        let listener = SyntheticPushToTalkListener(transcript: "Discard this")
        model.makeListener = { listener }
        let id = try #require(model.agents.first?.id)
        model.setComputerUse(true)
        model.beginPushToTalk(for: id, intendedApp: nil, mode: .guide)
        if disable {
            model.setComputerUse(false)
            model.setComputerUse(true)
        } else {
            model.stop(id)
        }
        _ = await model.releasePushToTalk()
        await model.waitForReply(id)
        #expect(provider.received.isEmpty)
        #expect(!model.pushToTalkState.isListening)
    }
}
