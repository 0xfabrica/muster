import Foundation

/// A model a teammate can move to, with the provider it runs on.
public struct BrainChoice: Identifiable, Equatable, Sendable {
    public let provider: ProviderConfig
    public let name: String
    public var id: String { "\(provider.id)/\(name)" }
}

/// What the card under a teammate's name offers: a short list, and everything by search.
extension AppModel {
    /// The best and a lighter one from the provider in use. The current model is always on it, even
    /// when it is neither.
    public func ownBrainChoices(for agent: Agent) -> [BrainChoice] {
        provider(agent.providerID).map { essentials(of: $0, current: agent.model) } ?? []
    }

    /// The best of a few other providers that are ready.
    public func otherBrainChoices(for agent: Agent, brand: (ProviderConfig) -> String?) -> [BrainChoice] {
        FrontierModels.alternatives(to: agent.providerID, among: readyProviders(for: agent), usedBy: agents, brand: brand)
            .compactMap { essentials(of: $0, current: nil).first }
    }

    /// Every model whose name, title or provider has all the words typed, the provider in use
    /// first. Cut short: a longer word finds the rest.
    public func brainChoices(matching query: String, for agent: Agent, limit: Int = 40) -> [BrainChoice] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let ready = readyProviders(for: agent)
        let ordered = ready.filter { $0.id == agent.providerID } + ready.filter { $0.id != agent.providerID }
        var found: [BrainChoice] = []
        for provider in ordered {
            let offered = offered(by: provider)
            // The newest first; then the rest of the list, as the provider gives it.
            let frontier = frontierModelChoices(for: provider.id, including: nil)
            let names = frontier + modelChoices(for: provider.id).filter { !frontier.contains($0) }
            for name in names where offered?.contains(name) ?? true {
                let text = "\(name) \(displayModel(for: name, providerID: provider.id)) \(provider.name)"
                guard words.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) else { continue }
                found.append(BrainChoice(provider: provider, name: name))
                if found.count == limit { return found }
            }
        }
        return found
    }

    /// Asks every ready provider for its list, so a search reaches all of them.
    public func loadBrainChoices(for agent: Agent) async {
        for provider in readyProviders(for: agent) {
            guard !Task.isCancelled else { return }
            await loadModels(for: provider.id)
        }
    }

    private func readyProviders(for agent: Agent) -> [ProviderConfig] {
        providers.filter { provider in
            if provider.id == agent.providerID { return true }
            if provider.requiresKey { return !apiKey(for: provider.id).isEmpty }
            if provider.id == ChatGPTPlan.providerID { return isChatGPTSignedIn }
            return true
        }
    }

    private func essentials(of provider: ProviderConfig, current: String?) -> [BrainChoice] {
        var frontier = frontierModelChoices(for: provider.id, including: nil)
        if let brain = LocalBrain(providerID: provider.id), brain == .codex || brain == .gemini, frontier.isEmpty {
            frontier = [""]
        }
        let offered = offered(by: provider)
        var names = FrontierModels.essentials(of: frontier.filter { offered?.contains($0) ?? true })
        if let current, !names.contains(current) { names.insert(current, at: 0) }
        return names.map { BrainChoice(provider: provider, name: $0) }
    }

    /// What this account has, once the provider said so; nil when any name may be used.
    private func offered(by provider: ProviderConfig) -> Set<String>? {
        if LocalBrain(providerID: provider.id) != nil { return nil }
        if provider.id == ChatGPTPlan.providerID {
            return chatGPTAvailableModelIDs.map { $0.union([ChatGPTPlan.latestModel]) }
        }
        guard let names = offeredModels[provider.id], !names.isEmpty else { return nil }
        return Set(names)
    }
}
