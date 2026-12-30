import MusterCore
import Foundation
import Testing

@Suite("State")
struct StateTests {
    @Test func firstLaunchHasALead() throws {
        let state = AppState.initial()
        let agent = try #require(state.agents.first)
        let provider = try #require(state.providers.first { $0.id == agent.providerID })
        #expect(agent.name == "Lead")
        #expect(agent.model == provider.defaultModel)
        #expect(!state.providers.contains { $0.name.contains("Ollama") })
    }

    @Test func handoffsAndTeammateMessagesReplayAsText() {
        let lead = UUID(), fleet = UUID()
        let mine = Conversation(agentID: lead, messages: [
            ChatMessage(role: .assistant, content: "", handoff: Handoff(teammateID: fleet, request: "invoices?", reply: "2")),
        ])
        #expect(mine.turns(instructions: "", names: [fleet: "Fleet"]) == [
            ChatTurn(role: .assistant, content: "[I asked Fleet: invoices?]\n[Fleet answered: 2]"),
        ])
        let theirs = Conversation(agentID: fleet, messages: [
            ChatMessage(role: .user, content: "invoices?", author: lead),
        ])
        #expect(theirs.turns(instructions: "", names: [lead: "Lead"]) == [
            ChatTurn(role: .user, content: "Lead, your teammate, writes: invoices?"),
        ])
    }

    @Test func turnsSkipErrorsAndEmptyReplies() {
        let conversation = Conversation(agentID: UUID(), messages: [
            ChatMessage(role: .user, content: "hola"),
            ChatMessage(role: .assistant, content: "The provider answered 401.", isError: true),
            ChatMessage(role: .user, content: "otra vez"),
            ChatMessage(role: .assistant, content: ""),
        ])

        #expect(conversation.turns(instructions: "Be brief.") == [
            ChatTurn(role: .system, content: "Be brief."),
            ChatTurn(role: .user, content: "hola"),
            ChatTurn(role: .user, content: "otra vez"),
        ])
        #expect(conversation.turns(instructions: "").first?.role == .user)
    }

    @Test func updateConversationCreatesItOnce() {
        var state = AppState.initial()
        let id = state.agents[0].id
        state.updateConversation(for: id) { $0.messages.append(ChatMessage(role: .user, content: "a")) }
        state.updateConversation(for: id) { $0.messages.append(ChatMessage(role: .user, content: "b")) }
        #expect(state.conversations.count == 1)
        #expect(state.conversation(for: id).messages.map(\.content) == ["a", "b"])
    }

    @Test func storeRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))

        #expect(try store.load() == nil)

        var state = AppState.initial()
        state.agents[0].daytonaEnabled = true
        state.updateConversation(for: state.agents[0].id) {
            $0.messages.append(ChatMessage(role: .user, content: "hola", createdAt: Date(timeIntervalSince1970: 1_800_000_000)))
        }
        try store.save(state)
        #expect(try store.load() == state)
    }

    @Test func daytonaAccessIsOffByDefaultAndPersistsPerTeammate() throws {
        var agent = AppState.initial().agents[0]
        #expect(agent.daytonaEnabled == false)
        agent.daytonaEnabled = true

        let data = try JSONEncoder().encode(agent)
        let restored = try JSONDecoder().decode(Agent.self, from: data)
        #expect(restored.daytonaEnabled)
    }

    @Test func corruptFileThrowsInsteadOfResetting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("state.json")
        try Data("not json".utf8).write(to: file)

        #expect(throws: (any Error).self) { try StateStore(fileURL: file).load() }
    }
}

@Suite("A first launch")
struct FirstLaunchTests {
    @Test func theLeadThinksWithAToolAlreadyOnThisMac() {
        let state = AppState.initial(localBrains: [.openCode, .claudeCode])
        let lead = state.agents.first
        #if MUSTER_PERSONAL_CLI_BRAINS
        // Claude Code first when opted in for personal builds; it needs no key.
        #expect(lead?.providerID == LocalBrain.claudeCode.providerID)
        #expect(lead?.model == LocalBrain.claudeCode.preset().defaultModel)
        #expect(lead?.fullAccess == true)
        #else
        // Public builds only expose open-source local CLIs (OpenCode), never consumer-plan CLIs.
        #expect(lead?.providerID == LocalBrain.openCode.providerID)
        #expect(lead?.model == LocalBrain.openCode.preset().defaultModel)
        let presetIDs = Set(state.providers.map(\.id))
        #expect(!presetIDs.contains(LocalBrain.claudeCode.providerID))
        #expect(!presetIDs.contains(LocalBrain.codex.providerID))
        #expect(!presetIDs.contains(LocalBrain.gemini.providerID))
        #endif
    }

    @Test func openCodeFreeModelSelectionsMigrateToAutoFree() {
        var state = AppState.initial(localBrains: [.openCode])
        state.agents[0].model = "opencode/glm-5.3-flash-free"
        let migrated = state.migrated()
        #expect(migrated.agents[0].model == LocalBrain.openCodeAutoFreeModel)
        #expect(migrated.providers.first(where: { $0.id == LocalBrain.openCode.providerID })?.defaultModel == LocalBrain.openCodeAutoFreeModel)
    }

    @Test func chatGPTPlanDefaultMigratesFromItsPreviousModelToLiveLatest() {
        var state = AppState.initial()
        state.chatGPT = ChatGPTLink(hostID: "urn:uuid:test", model: "gpt-6-luna")
        let providerIndex = state.providers.firstIndex { $0.id == ChatGPTPlan.providerID }!
        state.providers[providerIndex].defaultModel = "gpt-6-luna"
        state.agents[0].providerID = ChatGPTPlan.providerID
        state.agents[0].model = "gpt-6-luna"

        let migrated = state.migrated()
        #expect(migrated.providers.first(where: { $0.id == ChatGPTPlan.providerID })?.defaultModel == ChatGPTPlan.latestModel)
        #expect(migrated.agents[0].model == ChatGPTPlan.latestModel)
    }

    @Test func claudeCodeKeepsExactVersionsAndUpgradesLegacyAliases() {
        var state = AppState.initial()
        if !state.providers.contains(where: { $0.id == LocalBrain.claudeCode.providerID }) {
            state.providers.append(LocalBrain.claudeCode.preset())
        }
        state.agents[0].providerID = LocalBrain.claudeCode.providerID
        // Explicit versioned IDs stay exact instead of being collapsed to bare family aliases.
        state.agents[0].model = "claude-fable-5-1"
        #expect(state.migrated().agents.first?.model == "claude-fable-5-1")
        state.agents[0].model = "claude-opus-4-8"
        #expect(state.migrated().agents.first?.model == "claude-opus-4-8")
        // Legacy bare aliases upgrade to the newest exact versioned ID for that family.
        state.agents[0].model = "opus"
        #expect(state.migrated().agents.first?.model == "claude-opus-5-6")
        state.agents[0].model = "fable"
        #expect(state.migrated().agents.first?.model == "claude-fable-5-2")
        // A custom model the app does not know is left as typed.
        state.agents[0].model = "my-model"
        #expect(state.migrated().agents.first?.model == "my-model")
    }

    @Test func withoutOneTheLeadStartsOnTheFirstPreset() {
        let state = AppState.initial()
        #expect(state.agents.first?.providerID == state.providers.first?.id)
    }
}
