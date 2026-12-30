import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Computer-use model", .serialized)
struct ComputerUseModelTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func configuredState(_ on: Bool) -> AppState {
        var state = AppState.demo()
        state.computerUse = true
        if on {
            let screen = state.providers.first { $0.name == "OpenAI" }!
            let lead = state.agents.firstIndex { $0.name == "Lead" }!
            state.agents[lead].computerProviderID = screen.id
            state.agents[lead].computerModel = "gpt-5"
        }
        return state
    }

    @Test func theMainBrainHandsScreenWorkToTheComputerModelAndGetsItsSummary() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(configuredState(true))
        let main = ScriptedProvider([
            [call("enter_computer_mode", #"{"goal":"Find the export button and say where it is."}"#)],
            [call("tool_search", #"{"query":"select:show_table"}"#, id: "after-screen")],
            [.text("The screen model found it.")],
        ])
        let screen = ScriptedProvider([
            [.text("I see the export button at the top right. I did not click it.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            switch config.name {
            case "Anthropic": main
            case "OpenAI": screen
            default: ScriptedProvider(text: "ok")
            }
        }
        let lead = try #require(model.agents.first { $0.name == "Lead" })
        let originalProvider = lead.providerID
        let originalModel = lead.model

        model.send("Help me find the export button.", to: lead.id)
        await model.waitForReply(lead.id)

        let first = try #require(main.received.first)
        #expect(first.tools.contains { $0.name == "enter_computer_mode" })
        #expect(main.received.count == 3)
        #expect(main.received.last?.tools.contains { $0.name == "show_table" } == true)
        #expect(screen.received.count == 1)

        let offered = Set(screen.received[0].tools.map(\.name))
        let computer = Set(AppModel.computerTools.map(\.name))
        #expect(!offered.isEmpty)
        #expect(offered.isSubset(of: computer))
        #expect(!offered.contains("run_command"))
        #expect(!offered.contains("ask_teammate"))
        #expect(!offered.contains("enter_computer_mode"))
        #expect(screen.received[0].turns.contains {
            ($0.content ?? "").contains("Find the export button")
        })
        #expect(screen.received[0].turns.contains {
            ($0.content ?? "").contains("Computer mode")
        })

        let after = try #require(main.received.dropFirst().first)
        #expect(after.turns.contains {
            $0.role == .tool && ($0.content ?? "").contains("I see the export button at the top right")
        })
        #expect(model.messages(for: lead.id).last?.content == "The screen model found it.")
        // The main brain and model are back for the next turn, and computer mode is over.
        #expect(model.agent(lead.id)?.providerID == originalProvider)
        #expect(model.agent(lead.id)?.model == originalModel)
        #expect(model.computerModes.isEmpty)
    }

    @Test func aTeammateWithoutAComputerUseModelIsNotOfferedTheTool() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(configuredState(false))
        let main = ScriptedProvider([[.text("Done.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in main }
        let lead = try #require(model.agents.first { $0.name == "Lead" })

        model.send("hello", to: lead.id)
        await model.waitForReply(lead.id)
        #expect(main.received.first?.tools.contains { $0.name == "enter_computer_mode" } == false)
    }

    @Test func withoutOtherAppsTurnedOnTheToolIsNotOffered() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = configuredState(true)
        state.computerUse = false
        try store.save(state)
        let main = ScriptedProvider([[.text("Done.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in main }
        let lead = try #require(model.agents.first { $0.name == "Lead" })

        model.send("hello", to: lead.id)
        await model.waitForReply(lead.id)
        #expect(main.received.first?.tools.contains { $0.name == "enter_computer_mode" } == false)
    }

    @Test func theSavedTeammateKeepsItsOwnBrainWhileTheScreenModelWorks() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(configuredState(true))
        let main = ScriptedProvider([
            [call("enter_computer_mode", #"{"goal":"Look."}"#)],
            [.text("Done.")],
        ])
        let screen = GatedProvider(answer: "Seen.")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            if config.name == "Anthropic" { return main }
            return screen
        }
        let lead = try #require(model.agents.first { $0.name == "Lead" })
        model.send("Look at it.", to: lead.id)
        await eventually { screen.isWaiting }

        // A quit now leaves the teammate as the person set it.
        model.save()
        model.flushSave()
        let saved = try #require(try store.load()?.agents.first { $0.id == lead.id })
        #expect(saved.providerID == lead.providerID)
        #expect(saved.model == lead.model)

        // And a change the person makes meanwhile stays.
        var edited = try #require(model.agent(lead.id))
        edited.model = "picked-by-the-person"
        model.updateAgent(edited)
        screen.release()
        await model.waitForReply(lead.id)
        #expect(model.agent(lead.id)?.model == "picked-by-the-person")
    }

    @Test func aLocalCodingToolCannotBeTheScreenModel() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = configuredState(true)
        let local = LocalBrain.claudeCode.preset()
        state.providers.removeAll { $0.id == local.id }
        state.providers.append(local)
        let lead = try #require(state.agents.firstIndex { $0.name == "Lead" })
        state.agents[lead].computerProviderID = local.id
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        #expect(!model.computerUseProviders.contains { $0.id == local.id })
        #expect(!model.computerUseProviders.isEmpty)
        #expect(!model.hasComputerUseModel(model.agents[lead]))
    }
}
