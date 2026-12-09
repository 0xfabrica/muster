import Foundation
import MusterCore
import Testing

@Suite("Presentation")
struct PresentationTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return calendar
    }

    func date(_ day: Int, _ hour: Int, _ minute: Int, month: Int = 11) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func sidebarTimes() {
        let labels = TimeLabels(calendar: calendar)
        let now = date(2, 18, 4) // Monday 2 November
        #expect(labels.short(date(2, 9, 5), now: now) == "09:05")
        #expect(labels.short(date(1, 23, 59), now: now) == "Yesterday")
        #expect(labels.short(date(31, 12, 0, month: 10), now: now) == "Sat")
        #expect(labels.short(date(20, 12, 0, month: 10), now: now) == "20 Oct")
    }

    @Test func upcomingTimes() {
        let labels = TimeLabels(calendar: calendar)
        let now = date(2, 18, 4) // Monday
        #expect(labels.upcoming(date(2, 19, 0), now: now) == "Today 19:00")
        #expect(labels.upcoming(date(3, 8, 0), now: now) == "Tomorrow 08:00")
        #expect(labels.upcoming(date(6, 18, 0), now: now) == "Fri 18:00")
        #expect(labels.upcoming(date(20, 9, 0), now: now) == "20 Nov 09:00")
    }

    @Test func separators() {
        let labels = TimeLabels(calendar: calendar)
        let now = date(2, 18, 4)
        #expect(labels.separator(date(2, 9, 14), now: now) == "Today 09:14")
        #expect(labels.separator(date(1, 20, 30), now: now) == "Yesterday 20:30")

        let first = ChatMessage(role: .user, content: "a", createdAt: date(2, 9, 0))
        let soon = ChatMessage(role: .assistant, content: "b", createdAt: date(2, 9, 29))
        let later = ChatMessage(role: .user, content: "c", createdAt: date(2, 10, 0))
        #expect(TimeLabels.needsSeparator(before: first, after: nil))
        #expect(!TimeLabels.needsSeparator(before: soon, after: first))
        #expect(TimeLabels.needsSeparator(before: later, after: soon))
    }

    @Test func modelNames() {
        #expect(ModelName.display("claude-opus-5-5") == "Opus 5.5")
        #expect(ModelName.display("claude-sonnet-5-5") == "Sonnet 5.5")
        #expect(ModelName.display("grok-4") == "Grok 4")
        #expect(ModelName.display("grok-4-fast") == "Grok 4 Fast")
        #expect(ModelName.display("deepseek-reasoner") == "DeepSeek Reasoner")
        #expect(ModelName.display("gpt-5") == "GPT-5")
        #expect(ModelName.display("gpt-5-mini") == "GPT-5 Mini")
        #expect(ModelName.display("gpt-6-luna") == "GPT-6 Luna")
        #expect(ModelName.display("gpt-5.6-terra") == "GPT-5.6 Terra")
        #expect(ModelName.display("gpt-6-astra") == "GPT-6 Astra")
        #expect(ModelName.display("deepseek-chat") == "DeepSeek")
        #expect(ModelName.display("gemini-3.8-flash") == "Gemini 3.8 Flash")
        #expect(ModelName.display("gemini-2-5-pro") == "Gemini 2.5 Pro")
        #expect(ModelName.display("llama3.2") == "llama3.2")
    }

    @Test func openAIModelsAreNamedAndSuggestedToItsAPI() {
        #expect(OpenAIModels.name(for: "gpt-6-luna") == "GPT-6 Luna")
        #expect(OpenAIModels.name(for: "Gpt-6-Astra") == "GPT-6 Astra")
        #expect(OpenAIModels.suggestions(for: ChatGPTPlan.preset()).isEmpty)
        let api = ProviderConfig(
            name: "OpenAI", baseURL: URL(string: "https://api.openai.com/v1")!, defaultModel: "gpt-5-mini"
        )
        #expect(OpenAIModels.suggestions(for: api).contains("gpt-6.1-terra"))
        let other = ProviderConfig(
            name: "DeepSeek", baseURL: URL(string: "https://api.deepseek.com/v1")!, defaultModel: "deepseek-flash"
        )
        #expect(OpenAIModels.suggestions(for: other).isEmpty)
    }

    @Test func previewIsTheFirstLineWithoutMarkdown() {
        let message = ChatMessage(role: .assistant, content: "\n✓ **Venue** → booked `today`\nsecond line")
        #expect(message.preview == "✓ Venue → booked today")
    }

    @Test func stateFromBeforeTintsStillOpens() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"General","providerID":"\(UUID().uuidString)","model":"llama3.2"}
        """
        let agent = try JSONDecoder().decode(Agent.self, from: Data(json.utf8))
        #expect(agent.tint == .sage)
        #expect(agent.look == Look(matching: .sage))
        #expect(agent.role.isEmpty)
    }

    @Test func newPresetsReachOldStates() {
        var old = AppState.initial()
        old.providers.removeAll { $0.name == "DeepSeek" }
        let upgraded = old.migrated()
        #expect(upgraded.providers.contains { $0.name == "DeepSeek" })
        #expect(upgraded.migrated().providers.count == upgraded.providers.count)
    }

    @Test func retiredOllamaMovesItsTeammatesToTheFirstPreset() throws {
        var old = AppState.initial()
        let ollama = ProviderConfig(name: "Ollama (local)", baseURL: URL(string: "http://localhost:11434/v1")!,
                                    defaultModel: "llama3.2", requiresKey: false)
        old.providers.insert(ollama, at: 0)
        old.agents[0].providerID = ollama.id
        old.agents[0].model = "llama3.2"

        let upgraded = old.migrated()
        #expect(!upgraded.providers.contains { $0.name == "Ollama (local)" })
        let provider = try #require(upgraded.providers.first { $0.id == upgraded.agents[0].providerID })
        #expect(provider.name == ProviderConfig.presets()[0].name)
        #expect(upgraded.agents[0].model == provider.defaultModel)
    }

    @Test func newTeammatesGetAnUnusedColor() {
        let state = AppState.demo()
        let used = Set(state.agents.prefix(3).map(\.tint))
        #expect(!used.contains(Agent.nextTint(after: Array(state.agents.prefix(3)))))
    }
}
