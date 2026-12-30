import Foundation

/// The OpenAI models Muster knows by name, for the ChatGPT plan and an OpenAI API key alike.
/// The ids are what the services take; the names are what the person reads.
public enum OpenAIModels {
    public struct Known: Sendable, Equatable {
        public let id: String
        public let name: String
    }

    /// Newest first, the order the picker offers them in. A model the account does not have is
    /// still listed, greyed out, so the person can see what the plan leaves out instead of guessing.
    public static let known: [Known] = [
        Known(id: "gpt-6.3-astra", name: "GPT-6.3 Astra"),
        Known(id: "gpt-6.2-sol", name: "GPT-6.2 Sol"),
        Known(id: "gpt-6.2-astra", name: "GPT-6.2 Astra"),
        Known(id: "gpt-6.1-luna", name: "GPT-6.1 Luna"),
        Known(id: "gpt-6.1-terra", name: "GPT-6.1 Terra"),
        Known(id: "gpt-6-luna", name: "GPT-6 Luna"),
        Known(id: "gpt-6-astra", name: "GPT-6 Astra"),
        Known(id: "gpt-5.6-terra", name: "GPT-5.6 Terra"),
        Known(id: "gpt-5.6-luna", name: "GPT-5.6 Luna"),
        Known(id: "gpt-5-mini", name: "GPT-5 Mini"),
    ]

    /// What to offer for a brain on OpenAI: the plan, or a provider pointed at its API. Every
    /// other provider lists its own models and keeps its own names.
    public static func suggestions(for provider: ProviderConfig) -> [String] {
        // ChatGPT's subscription catalog is account-specific and fetched live; never pad it with
        // API models that may not be enabled on that plan.
        guard provider.id != ChatGPTPlan.providerID, provider.baseURL.host() == "api.openai.com" else {
            return []
        }
        return known.map(\.id)
    }

    /// The words for an id, when Muster knows them.
    public static func name(for id: String) -> String? {
        known.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.name
    }
}
