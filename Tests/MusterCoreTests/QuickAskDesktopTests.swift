import Foundation
import MusterCore
import Testing

@MainActor
struct QuickAskDesktopTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test(arguments: [DesktopMode.guide, .preview, .background])
    func explicitModeOffersDesktopToolsWithoutCatalogSearch(_ mode: DesktopMode) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider(text: "Ready")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let id = try #require(model.agents.first?.id)
        model.setComputerUse(true)
        model.submitDesktopRequest("Help with TextEdit", to: id, intendedApp: nil, mode: mode)
        await model.waitForReply(id)
        let names = try #require(provider.received.first).tools.map(\.name)
        #expect(names.contains("look_at_app"))
        #expect(names.contains("point_at_control"))
        #expect(names.contains("preview_action"))
        #expect(names.contains("type_in_app") == mode.allowsMutation)
        #expect(names.contains("click_in_app") == mode.allowsMutation)
        #expect(names.count == Set(names).count)
    }

    @Test func chatOnlyBrainExplainsMissingDesktopToolsBeforeSending() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.demo()
        let brain = ProviderConfig(id: LocalBrain.openCode.providerID, name: "OpenCode",
            baseURL: URL(string: "https://local.invalid")!, defaultModel: "demo", requiresKey: false)
        state.providers.removeAll { $0.id == brain.id }
        state.providers.append(brain)
        state.agents[0].providerID = brain.id
        state.agents[0].fullAccess = false
        let id = state.agents[0].id
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.submitDesktopRequest("Help", to: id, intendedApp: nil, mode: .guide)
        await model.waitForReply(id)
        let message = try #require(model.messages(for: id).last)
        #expect(message.isError)
        #expect(message.content.contains("Other apps"))
    }

    @Test(arguments: [DesktopMode.guide, .preview, .background, .drive])
    func textOnlyBrainCannotStartScreenWork(_ mode: DesktopMode) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.demo()
        let deepSeek = try #require(state.providers.first { $0.brand == "deepseek" })
        state.agents[0].providerID = deepSeek.id
        state.agents[0].model = deepSeek.defaultModel
        try store.save(state)
        let provider = ScriptedProvider(text: "Ready")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        let issue = try #require(model.desktopBrainIssue(for: agent))
        #expect(issue.contains("multimodal"))
        model.submitDesktopRequest("Check Notes", to: agent.id, intendedApp: nil, mode: mode)
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).last?.content == issue)
        #expect(model.desktopMode(for: agent.id) == nil)
        model.beginPushToTalk(for: agent.id, intendedApp: nil, mode: mode)
        #expect(model.pushToTalkState == .failed(reason: issue, fallbackToText: true))
        model.startLive(for: agent.id, desktopMode: mode)
        #expect(model.liveSession == nil)
        #expect(provider.received.isEmpty)
    }

    @Test func routerRequiresAnImageModel() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        var agent = try #require(model.agents.first)
        agent.providerID = try #require(model.providers.first { $0.brand == "openrouter" }).id
        for name in ["deepseek/deepseek-flash", "openai/gpt-oss-120b", "openrouter/auto"] {
            agent.model = name
            #expect(model.desktopBrainIssue(for: agent) != nil)
        }
        agent.model = "openai/gpt-5-mini"
        #expect(model.desktopBrainIssue(for: agent) == nil)
    }
}
