import Foundation
@testable import MusterCore
import Testing

@MainActor
struct FrontierModelsTests {
    @Test func essentialsAreTheBestAndALighterOne() {
        #expect(FrontierModels.essentials(of: ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"])
            == ["claude-opus-5-6", "claude-haiku-5-5"])
        // Without a light one, the next in line.
        #expect(FrontierModels.essentials(of: ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.2-astra"])
            == ["gpt-6.3-astra", "gpt-6.2-sol"])
        // "Latest" and the model it stands for are not both offered.
        #expect(FrontierModels.essentials(of: [ChatGPTPlan.latestModel, "gpt-6.3-astra", "gpt-6.2-sol"])
            == [ChatGPTPlan.latestModel, "gpt-6.2-sol"])
        #expect(FrontierModels.essentials(of: [""]) == [""])
        #expect(FrontierModels.essentials(of: []).isEmpty)
    }

    @Test func alternativesAreOnePerBrandAndTheCrewsFirst() {
        func provider(_ name: String) -> ProviderConfig {
            ProviderConfig(name: name, baseURL: URL(string: "https://\(name).test")!, defaultModel: "m")
        }
        let names = ["openai-key", "openai-plan", "deepseek", "xai", "google", "mistral", "kimi", "groq"]
        let ready = names.map(provider)
        let teammate = Agent(name: "Fleet", providerID: ready[1].id, model: "m")
        let offered = FrontierModels.alternatives(to: ready[2].id, among: ready, usedBy: [teammate]) {
            $0.name.components(separatedBy: "-").first
        }
        // The plan the crew runs on stands for the brand; the one in use is not offered again.
        #expect(offered.map(\.name) == ["openai-plan", "xai", "google", "mistral", "kimi"])
    }

    @Test func claudeFilterKeepsTopTwoFrontierMinorVersionsAndDropsLegacy() {
        let catalog = [
            "claude-opus-5-6",
            "claude-sonnet-5-6",
            "claude-opus-5-5",
            "claude-opus-5-5-20260901",
            "claude-sonnet-5-5",
            "claude-haiku-5-5",
            "claude-fable-5-2",
            "claude-fable-5-1",
            "claude-haiku-4-5-20251001",
            "claude-sonnet-5",
            "claude-opus-5",
            "claude-opus-4-8",
            "claude-opus-4-6",
            "claude-sonnet-4-6",
            "claude-3-7-sonnet-20250219",
            "claude-3-5-haiku-20241022",
        ]

        let frontier = FrontierModels.filter(catalog)
        #expect(frontier == [
            "claude-opus-5-6",
            "claude-sonnet-5-6",
            "claude-opus-5-5",
            "claude-sonnet-5-5",
            "claude-haiku-5-5",
        ])
    }

    @Test func openAIFilterKeepsTopFrontierAndStripsDatedAndLegacyModels() {
        let catalog = [
            "gpt-6.3-astra",
            "gpt-6.2-sol",
            "gpt-6.2-sol-2026-11-15",
            "gpt-6.2-astra",
            "gpt-6.1-luna",
            "gpt-5.6-terra",
            "gpt-5.4",
            "gpt-5.4-mini-2026-03-17",
            "gpt-5-mini",
            "gpt-4.1",
            "gpt-4o",
            "gpt-4o-2024-08-06",
            "gpt-3.5-turbo",
            "o3",
            "o4-mini",
            "ft:gpt-4o:acme:custom",
        ]

        let frontier = FrontierModels.filter(catalog)
        #expect(frontier == [
            "gpt-6.3-astra",
            "gpt-6.2-sol",
            "gpt-6.2-astra",
        ])
    }

    @Test func openAIAccountWithoutGPT6FiltersToItsOwnLiveFrontier() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-frontier-oai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = AppModel.offline(store: StateStore(fileURL: dir.appendingPathComponent("state.json")), secrets: MemorySecrets.keyed)
        let openAI = try #require(model.providers.first { $0.name == "OpenAI" })
        model.offeredModels[openAI.id] = [
            "gpt-5.4",
            "gpt-5.4-pro",
            "gpt-5.4-mini",
            "gpt-5.4-mini-2026-03-17",
            "gpt-5.4-nano",
            "gpt-5.3-codex",
            "gpt-5.2",
            "gpt-5",
            "gpt-4.1",
            "gpt-4o",
            "o3",
        ]

        let frontier = model.frontierModelChoices(for: openAI.id)
        #expect(frontier == ["gpt-5.4", "gpt-5.4-pro", "gpt-5.4-mini", "gpt-5.3-codex"])
        // Full searchable list still contains legacy & dated entries for the search box.
        let all = model.modelChoices(for: openAI.id)
        #expect(all.contains("gpt-5.4-mini-2026-03-17"))
        #expect(all.contains("gpt-4o"))
        #expect(all.contains("o3"))
    }

    @Test func geminiFilterPrefersCodenamesAndDropsLegacyNumberedModels() {
        let agyCatalog = [
            "gemini-helium",
            "gemini-2.5-flash",
            "gemini-neon",
            "gemini-2.0-flash",
            "gemini-carbon",
            "gemini-1.5-pro",
            "gemma-3-27b",
            "claude-opus-5-6",
            "claude-sonnet-5-6",
            "claude-opus-4-6",
        ]
        let geminiPlan = LocalBrain.gemini.preset()
        let frontier = FrontierModels.filter(agyCatalog, provider: geminiPlan)
        #expect(frontier == [
            "gemini-neon",
            "gemini-carbon",
            "gemini-helium",
            "claude-opus-5-6",
            "claude-sonnet-5-6",
        ])

        // Effort-suffixed codenames pick one clean top variant per codename.
        let effortCatalog = [
            "gemini-neon-low",
            "gemini-neon-high",
            "gemini-neon-medium",
            "gemini-carbon-medium",
            "gemini-carbon-high",
            "gemini-helium-high",
            "gemini-2.5-pro",
        ]
        #expect(FrontierModels.filter(effortCatalog) == [
            "gemini-neon-high",
            "gemini-carbon-high",
            "gemini-helium-high",
        ])

        // Pure numbered Gemini API catalog keeps only the top generation.
        let apiCatalog = [
            "gemini-3.8-pro",
            "gemini-3.8-flash",
            "gemini-3.8-flash-preview-09-2026",
            "gemini-2.5-pro",
            "gemini-2.5-flash",
            "gemini-2.0-flash",
            "gemini-1.5-pro",
            "gemma-3-27b",
        ]
        #expect(FrontierModels.filter(apiCatalog) == [
            "gemini-3.8-pro",
            "gemini-3.8-flash",
        ])
    }

    @Test func deepSeekGrokOpenRouterAndCustomProvidersStayClean() {
        #expect(FrontierModels.filter([
            "deepseek-v4-pro",
            "deepseek-v4",
            "deepseek-v3",
            "deepseek-chat",
            "deepseek-reasoner",
            "deepseek-flash",
        ]) == ["deepseek-v4-pro", "deepseek-v4", "deepseek-reasoner", "deepseek-flash"])

        #expect(FrontierModels.filter([
            "grok-4",
            "grok-4-0709",
            "grok-4-fast",
            "grok-3",
            "grok-2-1212",
        ]) == ["grok-4", "grok-4-fast"])

        let openRouter = ProviderConfig(
            name: "OpenRouter",
            baseURL: URL(string: "https://openrouter.ai/api/v1")!,
            defaultModel: "openrouter/auto"
        )
        let orFrontier = FrontierModels.filter([
            "openrouter/auto",
            "anthropic/claude-opus-5-6",
            "anthropic/claude-sonnet-5-6",
            "anthropic/claude-opus-4-6",
            "openai/gpt-6.3-astra",
            "openai/gpt-6.2-sol",
            "openai/gpt-4o",
            "google/gemini-neon",
            "google/gemini-2.0-flash",
            "x-ai/grok-4",
            "x-ai/grok-2",
        ], provider: openRouter)
        #expect(orFrontier.first == "openrouter/auto")
        #expect(orFrontier.contains("anthropic/claude-opus-5-6"))
        #expect(orFrontier.contains("openai/gpt-6.3-astra"))
        #expect(orFrontier.contains("google/gemini-neon"))
        #expect(!orFrontier.contains("anthropic/claude-opus-4-6"))
        #expect(!orFrontier.contains("openai/gpt-4o"))
        #expect(!orFrontier.contains("google/gemini-2.0-flash"))

        // Local/custom Ollama models without known cloud prefixes stay intact.
        let ollama = ["llama3.3", "qwen3-coder", "mistral-nemo"]
        #expect(FrontierModels.filter(ollama) == ollama)
    }

    @Test func activeLegacyModelIsAlwaysPreservedAfterSentinels() {
        let catalog = [
            ChatGPTPlan.latestModel,
            "gpt-6.3-astra",
            "gpt-6.2-sol",
            "gpt-5.4-mini-2026-03-17",
            "gpt-4o",
        ]
        let frontier = FrontierModels.filter(catalog, including: "gpt-5.4-mini-2026-03-17")
        #expect(frontier == [
            ChatGPTPlan.latestModel,
            "gpt-5.4-mini-2026-03-17",
            "gpt-6.3-astra",
            "gpt-6.2-sol",
        ])
    }

    @Test func displayNamesFormatNewFrontierModelsCleanly() {
        #expect(ModelName.display("claude-opus-5-6") == "Opus 5.6")
        #expect(ModelName.display("claude-sonnet-5-6") == "Sonnet 5.6")
        #expect(ModelName.display("gemini-neon") == "Gemini Neon")
        #expect(ModelName.display("gemini-carbon") == "Gemini Carbon")
        #expect(ModelName.display("gemini-helium") == "Gemini Helium")
        #expect(ModelName.display("gemini-neon-xhigh") == "Gemini Neon XHigh")
        #expect(ModelName.display("gpt-6.3-astra") == "GPT-6.3 Astra")
        #expect(ModelName.display("gpt-6.2-sol") == "GPT-6.2 Sol")
    }
}
