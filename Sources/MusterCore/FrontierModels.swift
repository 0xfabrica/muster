import Foundation

/// Curates a provider's model catalog down to current top frontier models for default pickers,
/// hiding legacy generations, dated snapshots, and noisy preview clutter unless the person
/// searches or types a model ID explicitly.
public enum FrontierModels {
    private static let sentinels: Set<String> = [
        ChatGPTPlan.latestModel,
        LocalBrain.openCodeAutoFreeModel,
        "openrouter/auto",
    ]

    private static let geminiCodenames = ["neon", "carbon", "helium", "hydrogen"]

    private static let noiseSubstrings = [
        "embedding", "whisper", "tts", "dall-e", "moderation", "babbage", "davinci",
        "curie", "ada-002", "sora", "imagen", "veo-", "aqa", "gpt-image", "chatgpt-image",
        "grok-2-image", "grok-imagine", "gpt-realtime", "gpt-audio", "transcribe", "rerank",
        "guard", "speech", "audio-preview", "realtime-preview", "search-preview",
        "deep-research", "chat-latest", "chatgpt-4o-latest", "learnlm", "text-bison",
        "chat-bison", "gemma-", "gemma2-",
    ]

    private static let legacyPrefixes = [
        "gpt-3.5", "claude-2", "claude-instant", "claude-3-", "claude-3.",
        "gemini-1.", "gemini-1-", "gemini-2.0", "gemini-2-0",
        "grok-1", "grok-2", "open-mistral-", "open-mixtral-", "mistral-7b",
        "mistral-tiny", "mixtral-",
    ]

    /// Fallback suggestions offered before a provider has returned its live model list.
    /// OpenAI API (`OpenAIModels`), ChatGPT plan (`ChatGPTPlan`), Claude Code, and OpenCode
    /// keep their own dedicated catalogs.
    public static func fallbackSuggestions(for provider: ProviderConfig) -> [String] {
        if provider.id == LocalBrain.gemini.providerID {
            return ["gemini-neon", "gemini-carbon", "gemini-helium"]
        }
        guard LocalBrain(providerID: provider.id) == nil,
              provider.id != ChatGPTPlan.providerID else { return [] }
        switch provider.baseURL.host()?.lowercased() {
        case "api.anthropic.com":
            return [
                "claude-opus-5-6",
                "claude-sonnet-5-6",
                "claude-opus-5-5",
                "claude-sonnet-5-5",
                "claude-haiku-5-5",
            ]
        case "generativelanguage.googleapis.com":
            return [
                "gemini-neon",
                "gemini-carbon",
                "gemini-helium",
                "gemini-3.8-pro",
                "gemini-3.8-flash",
            ]
        case "api.x.ai":
            return ["grok-4", "grok-4-fast"]
        case "api.deepseek.com":
            return ["deepseek-v4-pro", "deepseek-reasoner", "deepseek-flash"]
        case "api.mistral.ai":
            return ["mistral-large-latest", "mistral-medium-latest"]
        case "api.moonshot.ai", "api.moonshot.cn":
            return ["kimi-k3"]
        default:
            return []
        }
    }

    /// Returns only the top current frontier models from `models`, preserving sentinels and
    /// `currentModel` (so an active older/custom selection never vanishes from the menu).
    public static func filter(
        _ models: [String],
        provider: ProviderConfig? = nil,
        including currentModel: String? = nil
    ) -> [String] {
        var leadingSentinels: [String] = []
        var rawCandidates: [String] = []
        var seen = Set<String>()

        for id in models {
            guard seen.insert(id).inserted else { continue }
            if sentinels.contains(id) {
                leadingSentinels.append(id)
            } else if !id.isEmpty {
                rawCandidates.append(id)
            }
        }

        let filtered: [String]
        if rawCandidates.isEmpty {
            filtered = models.contains("") && leadingSentinels.isEmpty ? [""] : []
        } else if provider?.id == LocalBrain.openCode.providerID {
            filtered = Array(rawCandidates.prefix(5))
        } else {
            let cleaned = stripNoiseAndSnapshots(from: rawCandidates)
            let pool = cleaned.isEmpty ? rawCandidates : cleaned
            filtered = selectFrontier(from: pool, provider: provider)
        }

        var result = leadingSentinels + filtered
        if let current = currentModel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !current.isEmpty,
           !result.contains(current) {
            result.insert(current, at: leadingSentinels.count)
        }
        return result
    }

    private static let lightMarkers = ["haiku", "flash", "mini", "nano", "fast", "lite", "small", "helium"]

    /// The two a person chooses between most days, from an already filtered list: the best one, and
    /// a lighter one for everyday work. The rest are a search away.
    public static func essentials(of choices: [String]) -> [String] {
        guard let best = choices.first else { return [] }
        // An alias such as "latest" already stands for the best model, so its own name is skipped.
        let named = choices.filter { !sentinels.contains($0) }
        let others = sentinels.contains(best) ? Array(named.dropFirst()) : named.filter { $0 != best }
        let light = others.first { id in lightMarkers.contains { id.lowercased().contains($0) } }
        return [best] + [light ?? others.first].compactMap { $0 }
    }

    /// The other providers worth offering beside the one in use: one per brand, since a key, a plan
    /// and a coding tool often reach the same models, and first the ones the crew already runs on.
    public static func alternatives(
        to current: UUID, among ready: [ProviderConfig], usedBy crew: [Agent],
        limit: Int = 5, brand: (ProviderConfig) -> String?
    ) -> [ProviderConfig] {
        let used = Set(crew.map(\.providerID))
        let others = ready.filter { $0.id != current }
        var brands: Set<String> = []
        return Array((others.filter { used.contains($0.id) } + others.filter { !used.contains($0.id) })
            .filter { brands.insert(brand($0) ?? $0.id.uuidString).inserted }
            .prefix(limit))
    }

    // MARK: - Canonicalization & Snapshot Deduplication

    static func canonicalBase(of id: String) -> (base: String, snapshotDate: String?) {
        let lower = id.lowercased()
        // Strip trailing `-YYYY-MM-DD`.
        if let match = trailingMatch(lower, pattern: #"-(\d{4})-(\d{2})-(\d{2})$"#) {
            let date = match.groups.joined()
            return (String(lower[..<match.range.lowerBound]), date)
        }
        // Strip trailing `-YYYYMMDD`.
        if let match = trailingMatch(lower, pattern: #"-(\d{8})$"#) {
            return (String(lower[..<match.range.lowerBound]), match.groups[0])
        }
        // Strip trailing `-(preview|exp)-MM-DD`, `-(preview|exp)-MM-YYYY`, or `-(preview|exp)-MMDD`.
        if let match = trailingMatch(lower, pattern: #"-(?:preview|exp)-(\d{2,4})-(\d{2,4})$"#) {
            return (String(lower[..<match.range.lowerBound]), match.groups.joined())
        }
        if let match = trailingMatch(lower, pattern: #"-(?:preview|exp)-(\d{4})$"#) {
            return (String(lower[..<match.range.lowerBound]), match.groups[0])
        }
        // Strip trailing `-MMDD` (month 01..12, day 01..31, e.g. `grok-4-0709`).
        if let match = trailingMatch(lower, pattern: #"-((?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01]))$"#) {
            return (String(lower[..<match.range.lowerBound]), match.groups[0])
        }
        // Strip trailing Google numeric revision `-001`, `-002`.
        if let match = trailingMatch(lower, pattern: #"-(00\d)$"#) {
            return (String(lower[..<match.range.lowerBound]), match.groups[0])
        }
        // Strip trailing `-preview` / `-exp` when an undated stable sibling exists.
        if let match = trailingMatch(lower, pattern: #"-(preview|exp)$"#) {
            return (String(lower[..<match.range.lowerBound]), "0000")
        }
        return (lower, nil)
    }

    private static func stripNoiseAndSnapshots(from models: [String]) -> [String] {
        let nonNoise = models.filter { id in
            let lower = id.lowercased()
            let slug = unprefixed(lower)
            if lower.hasPrefix("ft:") || lower.contains(":ft-") { return false }
            if noiseSubstrings.contains(where: { lower.contains($0) }) { return false }
            if legacyPrefixes.contains(where: { slug.hasPrefix($0) }) { return false }
            return true
        }
        let working = nonNoise.isEmpty ? models : nonNoise

        // Collapse dated snapshots & `-latest` aliases to one canonical entry per base.
        struct Group {
            var order: Int
            var canonical: String?
            var latestSnapshot: (id: String, date: String)?
        }

        let presentBases = Set(working.map { canonicalBase(of: $0).base })
        var groups: [String: Group] = [:]

        for (index, id) in working.enumerated() {
            var (base, date) = canonicalBase(of: id)
            // Treat `foo-latest` as an alias of `foo` only if `foo` is already present.
            if date == nil, base.hasSuffix("-latest") {
                let withoutLatest = String(base.dropLast("-latest".count))
                if presentBases.contains(withoutLatest) {
                    base = withoutLatest
                    date = "0000"
                }
            }
            var group = groups[base] ?? Group(order: index, canonical: nil, latestSnapshot: nil)
            if let date {
                if group.latestSnapshot == nil || date > group.latestSnapshot!.date {
                    group.latestSnapshot = (id, date)
                }
            } else if group.canonical == nil {
                group.canonical = id
            }
            groups[base] = group
        }

        return groups.values
            .sorted { $0.order < $1.order }
            .compactMap { $0.canonical ?? $0.latestSnapshot?.id }
    }

    // MARK: - Family Routing

    private enum Family: CaseIterable {
        case claude, gpt, gemini, grok, deepseek, mistral, kimi, other
    }

    private static func family(of id: String) -> Family {
        let slug = unprefixed(id.lowercased())
        if slug.hasPrefix("claude-") { return .claude }
        if (slug.hasPrefix("gpt-") && !slug.hasPrefix("gpt-oss"))
            || slug.hasPrefix("codex-")
            || isOpenAIReasoning(slug) {
            return .gpt
        }
        if slug.hasPrefix("gemini-") { return .gemini }
        if slug.hasPrefix("grok-") { return .grok }
        if slug.hasPrefix("deepseek-") { return .deepseek }
        if slug.hasPrefix("mistral-") || slug.hasPrefix("magistral-")
            || slug.hasPrefix("codestral-") || slug.hasPrefix("devstral-") {
            return .mistral
        }
        if slug.hasPrefix("kimi-") || slug.hasPrefix("moonshot-") { return .kimi }
        return .other
    }

    private static func isOpenAIReasoning(_ slug: String) -> Bool {
        for prefix in ["o1", "o3", "o4"] {
            if slug == prefix || slug.hasPrefix("\(prefix)-") { return true }
        }
        return false
    }

    private static func selectFrontier(from pool: [String], provider: ProviderConfig?) -> [String] {
        var buckets: [Family: [String]] = [:]
        var familyOrder: [Family] = []
        for id in pool {
            let fam = family(of: id)
            if buckets[fam] == nil { familyOrder.append(fam) }
            buckets[fam, default: []].append(id)
        }

        let knownFamilies = familyOrder.filter { $0 != .other }
        let hasOther = !(buckets[.other] ?? []).isEmpty

        // Local/custom/open-weight endpoints (Ollama, Groq open weights, custom gateways):
        // never drop local models like `llama3.3` or `qwen3-coder` just because a sibling is
        // named `mistral-nemo` or `deepseek-r1`.
        if knownFamilies.isEmpty || (hasOther && !isSingleVendorCloudProvider(provider)) {
            if isOpenRouter(provider) {
                // OpenRouter still curates across frontier cloud families below.
            } else {
                return selectOpenWeightOrCustom(pool, provider: provider, limit: 8)
            }
        }

        // Single known cloud family (Anthropic, Claude Code, OpenAI, ChatGPT Plan, Codex, Gemini API, xAI, DeepSeek...).
        if knownFamilies.count == 1, let only = knownFamilies.first {
            return selectForFamily(only, from: buckets[only] ?? [], limit: only == .claude ? 5 : 6)
        }

        // Multi-family providers: Gemini plan (`agy`), OpenRouter, or custom multi-provider gateways.
        if provider?.id == LocalBrain.gemini.providerID {
            var picked: [String] = []
            if let gemini = buckets[.gemini] { picked += selectForFamily(.gemini, from: gemini, limit: 4) }
            if let claude = buckets[.claude] { picked += selectForFamily(.claude, from: claude, limit: 4) }
            if let gpt = buckets[.gpt] { picked += selectForFamily(.gpt, from: gpt, limit: 2) }
            for fam in knownFamilies where fam != .gemini && fam != .claude && fam != .gpt {
                picked += selectForFamily(fam, from: buckets[fam] ?? [], limit: 2)
            }
            return Array(picked.prefix(10))
        }

        let openRouter = isOpenRouter(provider)
        let orderedFamilies: [Family] = openRouter
            ? [.claude, .gpt, .gemini, .grok, .deepseek, .mistral, .kimi]
            : knownFamilies
        let perFamily = openRouter ? 2 : 3
        var picked: [String] = []
        for fam in orderedFamilies {
            guard let items = buckets[fam], !items.isEmpty else { continue }
            picked += selectForFamily(fam, from: items, limit: perFamily)
        }
        return Array(picked.prefix(10))
    }

    private static func isOpenRouter(_ provider: ProviderConfig?) -> Bool {
        provider?.baseURL.host()?.lowercased().contains("openrouter.ai") == true
    }

    private static func isSingleVendorCloudProvider(_ provider: ProviderConfig?) -> Bool {
        guard let provider else { return false }
        if provider.id == ChatGPTPlan.providerID { return true }
        if let brain = LocalBrain(providerID: provider.id) {
            return brain == .claudeCode || brain == .codex || brain == .gemini
        }
        let host = provider.baseURL.host()?.lowercased() ?? ""
        return [
            "api.anthropic.com",
            "api.openai.com",
            "generativelanguage.googleapis.com",
            "api.x.ai",
            "api.deepseek.com",
            "api.mistral.ai",
            "api.moonshot.ai",
            "api.moonshot.cn",
        ].contains(host)
    }

    private static func selectForFamily(_ family: Family, from models: [String], limit: Int) -> [String] {
        switch family {
        case .claude: filterClaude(models, limit: limit)
        case .gpt: filterGPT(models, limit: limit)
        case .gemini: filterGemini(models, limit: limit)
        case .grok: filterGrok(models, limit: limit)
        case .deepseek: filterDeepSeek(models, limit: limit)
        case .mistral: filterMistral(models, limit: limit)
        case .kimi: filterKimi(models, limit: limit)
        case .other: Array(models.prefix(limit))
        }
    }

    // MARK: - Per-Family Frontier Selectors

    private struct Version: Comparable, Hashable {
        let major: Int
        let minor: Int

        static func < (lhs: Version, rhs: Version) -> Bool {
            lhs.major != rhs.major ? lhs.major < rhs.major : lhs.minor < rhs.minor
        }
    }

    private static func filterClaude(_ models: [String], limit: Int) -> [String] {
        struct Entry {
            let id: String
            let tier: String
            let tierRank: Int
            let version: Version
            let order: Int
        }

        let entries: [Entry] = models.enumerated().compactMap { index, id in
            let slug = unprefixed(id.lowercased())
            guard let parsed = parseClaude(slug) else { return nil }
            let rank: Int = switch parsed.tier {
            case "opus": 0
            case "sonnet": 1
            case "haiku": 2
            case "fable": 3
            default: 4
            }
            return Entry(id: id, tier: parsed.tier, tierRank: rank, version: parsed.version, order: index)
        }
        guard !entries.isEmpty else { return Array(models.prefix(limit)) }

        let flagshipEntries = entries.filter { $0.tier == "opus" || $0.tier == "sonnet" }
        let topVersion = (flagshipEntries.map(\.version).max() ?? entries.map(\.version).max())!
        let previousMajorTop = entries
            .filter { $0.version.major == topVersion.major - 1 }
            .map(\.version)
            .max()

        func isFrontierVersion(_ v: Version) -> Bool {
            if v == topVersion { return true }
            if v.major == topVersion.major && topVersion.minor - v.minor == 1 { return true }
            if topVersion.minor == 0, let prev = previousMajorTop, v == prev { return true }
            return false
        }

        var selected: [Entry] = flagshipEntries.filter { isFrontierVersion($0.version) }
        if selected.isEmpty {
            selected = entries.filter { isFrontierVersion($0.version) }
        }

        // Add at most one newest fast companion (`haiku`) in the current major generation.
        if let topHaiku = entries
            .filter({ $0.tier == "haiku" && $0.version.major == topVersion.major })
            .sorted(by: { $0.version != $1.version ? $0.version > $1.version : $0.order < $1.order })
            .first,
           !selected.contains(where: { $0.id == topHaiku.id }) {
            selected.append(topHaiku)
        }

        // If fewer than 4 models so far, allow the single newest `fable` in the current major generation.
        if selected.count < 4,
           let topFable = entries
            .filter({ $0.tier == "fable" && $0.version.major == topVersion.major })
            .sorted(by: { $0.version != $1.version ? $0.version > $1.version : $0.order < $1.order })
            .first,
           !selected.contains(where: { $0.id == topFable.id }) {
            selected.append(topFable)
        }

        return selected
            .sorted { lhs, rhs in
                if lhs.version != rhs.version { return lhs.version > rhs.version }
                if lhs.tierRank != rhs.tierRank { return lhs.tierRank < rhs.tierRank }
                return lhs.order < rhs.order
            }
            .prefix(limit)
            .map(\.id)
    }

    private static func filterGPT(_ models: [String], limit: Int) -> [String] {
        struct Entry {
            let id: String
            let version: Version
            let variant: String
            let variantRank: Int
            let order: Int
        }

        let parsed: [Entry] = models.enumerated().compactMap { index, id in
            let slug = unprefixed(id.lowercased())
            guard let info = parseGPT(slug) else { return nil }
            let rank = gptVariantRank(info.variant)
            return Entry(id: id, version: info.version, variant: info.variant, variantRank: rank, order: index)
        }
        guard !parsed.isEmpty else { return Array(models.prefix(limit)) }

        let topVersion = parsed.map(\.version).max()!
        // When GPT-5+ exists, drop legacy GPT-4* and o1/o3/o4 entries.
        let candidates = topVersion.major >= 5
            ? parsed.filter { $0.version.major >= 5 }
            : parsed

        let previousMajorTop = candidates
            .filter { $0.version.major == topVersion.major - 1 }
            .map(\.version)
            .max()

        var selected = candidates.filter { entry in
            if entry.version == topVersion { return true }
            if entry.version.major == topVersion.major && topVersion.minor - entry.version.minor == 1 { return true }
            return false
        }

        // Drop `-nano` / `-codex-mini` clutter when stronger frontier models already fill the list.
        let withoutNano = selected.filter { !$0.variant.contains("nano") && $0.variant != "codex-mini" }
        if !withoutNano.isEmpty { selected = withoutNano }

        // If the top 2 minor steps only have 1-2 models (e.g. only 6.3-astra + 6.2-sol), pull the
        // next highest minor in the same major generation (e.g. 6.1) up to 4 models.
        if selected.count < 3 {
            let existingIDs = Set(selected.map(\.id))
            let sameMajorExtra = candidates
                .filter { $0.version.major == topVersion.major && !existingIDs.contains($0.id) && !$0.variant.contains("nano") }
                .sorted { lhs, rhs in
                    if lhs.version != rhs.version { return lhs.version > rhs.version }
                    if lhs.variantRank != rhs.variantRank { return lhs.variantRank < rhs.variantRank }
                    return lhs.order < rhs.order
                }
            if let nextMinor = sameMajorExtra.first?.version {
                selected += sameMajorExtra.filter { $0.version == nextMinor }
            } else if topVersion.minor == 0, let prev = previousMajorTop {
                selected += candidates.filter { $0.version == prev && !existingIDs.contains($0.id) && !$0.variant.contains("nano") }
            }
        }

        return selected
            .sorted { lhs, rhs in
                if lhs.version != rhs.version { return lhs.version > rhs.version }
                if lhs.variantRank != rhs.variantRank { return lhs.variantRank < rhs.variantRank }
                return lhs.order < rhs.order
            }
            .prefix(limit)
            .map(\.id)
    }

    private static func filterGemini(_ models: [String], limit: Int) -> [String] {
        struct CodenameEntry {
            let id: String
            let codenameRank: Int
            let suffixRank: Int
            let order: Int
        }

        var codenameEntries: [CodenameEntry] = []
        for (index, id) in models.enumerated() {
            let parts = unprefixed(id.lowercased()).split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == "." }).map(String.init)
            if let rank = geminiCodenames.firstIndex(where: { parts.contains($0) }) {
                let codename = geminiCodenames[rank]
                let rest = parts.filter { $0 != "gemini" && $0 != codename }
                let suffixRank: Int = if rest.isEmpty { 0 }
                    else if rest == ["high"] { 1 }
                    else if rest == ["pro"] { 1 }
                    else if rest == ["medium"] { 2 }
                    else if rest == ["xhigh"] { 3 }
                    else if rest == ["flash"] { 3 }
                    else if rest == ["low"] { 4 }
                    else { 5 }
                codenameEntries.append(CodenameEntry(id: id, codenameRank: rank, suffixRank: suffixRank, order: index))
            }
        }

        if !codenameEntries.isEmpty {
            let grouped = Dictionary(grouping: codenameEntries, by: \.codenameRank)
            let perCodename = grouped.count >= 3 ? 1 : 2
            var picked: [String] = []
            for rank in grouped.keys.sorted() {
                let sorted = (grouped[rank] ?? []).sorted {
                    if $0.suffixRank != $1.suffixRank { return $0.suffixRank < $1.suffixRank }
                    return $0.order < $1.order
                }
                // If a bare codename slug exists (e.g. `gemini-neon`), keep just the bare slug.
                if let bare = sorted.first, bare.suffixRank == 0 {
                    picked.append(bare.id)
                } else {
                    picked += sorted.prefix(perCodename).map(\.id)
                }
            }
            return Array(picked.prefix(limit))
        }

        // Numbered Gemini models (e.g. `gemini-3.8-pro`, `gemini-3.8-flash`, `gemini-2.5-pro`).
        struct Numbered {
            let id: String
            let version: Version
            let tierRank: Int
            let order: Int
        }

        let numbered: [Numbered] = models.enumerated().compactMap { index, id in
            let slug = unprefixed(id.lowercased())
            guard let version = parseLeadingVersion(after: "gemini-", in: slug) else { return nil }
            let tierRank: Int = if slug.contains("ultra") { 0 }
                else if slug.contains("pro") { 1 }
                else if slug.contains("flash-lite") || slug.contains("lite") { 4 }
                else if slug.contains("flash") { 2 }
                else { 3 }
            return Numbered(id: id, version: version, tierRank: tierRank, order: index)
        }
        guard !numbered.isEmpty else { return Array(models.prefix(limit)) }

        let topVersion = numbered.map(\.version).max()!
        var selected = numbered.filter { $0.version == topVersion && $0.tierRank < 4 }
        if selected.isEmpty { selected = numbered.filter { $0.version == topVersion } }
        if selected.count < 2 {
            let extra = numbered
                .filter { $0.version.major == topVersion.major && $0.version < topVersion && $0.tierRank < 4 }
                .sorted { $0.version != $1.version ? $0.version > $1.version : $0.tierRank < $1.tierRank }
            if let next = extra.first?.version {
                selected += extra.filter { $0.version == next }
            }
        }
        return selected
            .sorted { lhs, rhs in
                if lhs.version != rhs.version { return lhs.version > rhs.version }
                if lhs.tierRank != rhs.tierRank { return lhs.tierRank < rhs.tierRank }
                return lhs.order < rhs.order
            }
            .prefix(limit)
            .map(\.id)
    }

    private static func filterGrok(_ models: [String], limit: Int) -> [String] {
        struct Entry {
            let id: String
            let version: Version
            let rank: Int
            let order: Int
        }

        let entries: [Entry] = models.enumerated().compactMap { index, id in
            let slug = unprefixed(id.lowercased())
            guard let version = parseLeadingVersion(after: "grok-", in: slug) else { return nil }
            let rank: Int = if slug.contains("heavy") { 0 }
                else if !slug.contains("fast") && !slug.contains("mini") && !slug.contains("code") { 1 }
                else if slug.contains("fast") { 2 }
                else if slug.contains("code") { 3 }
                else { 4 }
            return Entry(id: id, version: version, rank: rank, order: index)
        }
        guard let topMajor = entries.map(\.version.major).max() else { return Array(models.prefix(limit)) }
        let current = entries.filter { $0.version.major == topMajor }
        return current
            .sorted { lhs, rhs in
                if lhs.version != rhs.version { return lhs.version > rhs.version }
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.order < rhs.order
            }
            .prefix(min(limit, 5))
            .map(\.id)
    }

    private static func filterDeepSeek(_ models: [String], limit: Int) -> [String] {
        let active = models.filter { unprefixed($0.lowercased()) != "deepseek-chat" }
        let pool = active.isEmpty ? models : active

        struct Entry {
            let id: String
            let series: String // "v", "r", or ""
            let version: Version
            let rank: Int
            let order: Int
        }

        let entries: [Entry] = pool.enumerated().map { index, id in
            let slug = unprefixed(id.lowercased())
            if let v = parseLeadingVersion(after: "deepseek-v", in: slug) {
                let rank = slug.contains("pro") ? 0 : slug.contains("flash") ? 2 : 1
                return Entry(id: id, series: "v", version: v, rank: rank, order: index)
            }
            if let r = parseLeadingVersion(after: "deepseek-r", in: slug) {
                let rank = slug.contains("pro") ? 0 : 1
                return Entry(id: id, series: "r", version: r, rank: rank, order: index)
            }
            let rank = slug == "deepseek-reasoner" ? 0 : slug == "deepseek-flash" ? 1 : 2
            return Entry(id: id, series: "", version: Version(major: 0, minor: 0), rank: rank, order: index)
        }

        let maxV = entries.filter { $0.series == "v" }.map(\.version.major).max()
        let maxR = entries.filter { $0.series == "r" }.map(\.version.major).max()

        let kept = entries.filter { entry in
            switch entry.series {
            case "v": return maxV == nil || entry.version.major == maxV
            case "r": return maxR == nil || entry.version.major == maxR
            default:
                // Keep `deepseek-reasoner` and `deepseek-flash` alongside top versioned models,
                // but drop old `deepseek-coder` when v3/v4+ exists.
                let slug = unprefixed(entry.id.lowercased())
                if slug.contains("coder"), maxV != nil { return false }
                return true
            }
        }

        return kept
            .sorted { lhs, rhs in
                if lhs.series != rhs.series {
                    let order = ["v": 0, "r": 1, "": 2]
                    return (order[lhs.series] ?? 3) < (order[rhs.series] ?? 3)
                }
                if lhs.version != rhs.version { return lhs.version > rhs.version }
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.order < rhs.order
            }
            .prefix(min(limit, 5))
            .map(\.id)
    }

    private static func filterMistral(_ models: [String], limit: Int) -> [String] {
        let ranked = models.enumerated().map { index, id -> (id: String, rank: Int, order: Int) in
            let slug = unprefixed(id.lowercased())
            let rank: Int = if slug.hasPrefix("mistral-large") { 0 }
                else if slug.hasPrefix("magistral-medium") { 1 }
                else if slug.hasPrefix("mistral-medium") { 2 }
                else if slug.hasPrefix("codestral") || slug.hasPrefix("devstral") { 3 }
                else if slug.hasPrefix("mistral-small") || slug.hasPrefix("magistral-small") { 4 }
                else { 5 }
            return (id, rank, index)
        }
        return ranked
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.order < $1.order }
            .prefix(min(limit, 5))
            .map(\.id)
    }

    private static func filterKimi(_ models: [String], limit: Int) -> [String] {
        let kimi = models.filter { unprefixed($0.lowercased()).hasPrefix("kimi-") }
        let pool = kimi.isEmpty ? models : kimi
        let parsed = pool.enumerated().map { index, id -> (id: String, version: Version, order: Int) in
            let slug = unprefixed(id.lowercased())
            let version = parseLeadingVersion(after: "kimi-k", in: slug) ?? Version(major: 0, minor: 0)
            return (id, version, index)
        }
        let maxMajor = parsed.map(\.version.major).max() ?? 0
        let kept = maxMajor > 0 ? parsed.filter { $0.version.major == maxMajor } : parsed
        return kept
            .sorted { $0.version != $1.version ? $0.version > $1.version : $0.order < $1.order }
            .prefix(min(limit, 5))
            .map(\.id)
    }

    private static func selectOpenWeightOrCustom(
        _ pool: [String],
        provider: ProviderConfig?,
        limit: Int
    ) -> [String] {
        guard pool.count > limit else { return pool }
        let preferred = ["gpt-oss-120b", "llama-4", "qwen3", "qwen-3", "llama-3.3-70b"]
        var picked: [String] = []
        if let def = provider?.defaultModel, !def.isEmpty, pool.contains(def) {
            picked.append(def)
        }
        for hint in preferred {
            for id in pool where id.lowercased().contains(hint) && !picked.contains(id) {
                picked.append(id)
                if picked.count >= limit { return picked }
            }
        }
        for id in pool where !picked.contains(id) {
            picked.append(id)
            if picked.count >= limit { break }
        }
        return picked
    }

    // MARK: - Parsers

    private static func unprefixed(_ lower: String) -> String {
        guard let slash = lower.lastIndex(of: "/") else { return lower }
        return String(lower[lower.index(after: slash)...])
    }

    private static func parseClaude(_ slug: String) -> (tier: String, version: Version)? {
        // `claude-opus-5-6`, `claude-sonnet-5.6`, `claude-opus-5`
        if let match = firstMatch(slug, pattern: #"^claude-(opus|sonnet|fable|haiku)-(\d+)(?:[.-](\d+))?"#),
           let major = Int(match.groups[1]) {
            let minor = match.groups.count > 2 ? (Int(match.groups[2]) ?? 0) : 0
            return (match.groups[0], Version(major: major, minor: minor))
        }
        // `claude-3-7-sonnet` / `claude-3.5-sonnet`
        if let match = firstMatch(slug, pattern: #"^claude-(\d+)(?:[.-](\d+))?-(opus|sonnet|fable|haiku)"#),
           let major = Int(match.groups[0]) {
            let minor = Int(match.groups[1]) ?? 0
            return (match.groups[2], Version(major: major, minor: minor))
        }
        return nil
    }

    private static func parseGPT(_ slug: String) -> (version: Version, variant: String)? {
        if isOpenAIReasoning(slug) {
            return (Version(major: 0, minor: 0), slug)
        }
        if let match = firstMatch(slug, pattern: #"^gpt-(\d+)(?:\.(\d+))?(?:-(.+))?$"#),
           let major = Int(match.groups[0]) {
            let minor = match.groups.count > 1 ? (Int(match.groups[1]) ?? 0) : 0
            let variant = match.groups.count > 2 ? match.groups[2] : ""
            return (Version(major: major, minor: minor), variant)
        }
        if slug.hasPrefix("codex-") {
            return (Version(major: 5, minor: 0), slug)
        }
        return nil
    }

    private static func gptVariantRank(_ variant: String) -> Int {
        if variant.isEmpty || variant == "pro" || variant == "astra" || variant == "sol" { return 0 }
        if variant == "codex" || variant == "luna" || variant == "terra" { return 1 }
        if variant == "mini" || variant == "fast" { return 2 }
        if variant.contains("nano") { return 4 }
        return 3
    }

    private static func parseLeadingVersion(after prefix: String, in slug: String) -> Version? {
        guard slug.hasPrefix(prefix) else { return nil }
        let rest = String(slug.dropFirst(prefix.count))
        guard let match = firstMatch(rest, pattern: #"^(\d+)(?:[.-](\d+))?"#),
              let major = Int(match.groups[0]) else { return nil }
        let minor = match.groups.count > 1 ? (Int(match.groups[1]) ?? 0) : 0
        return Version(major: major, minor: minor)
    }

    private struct RegexMatch {
        let range: Range<String.Index>
        let groups: [String]
    }

    private static func firstMatch(_ text: String, pattern: String) -> RegexMatch? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let fullRange = Range(match.range, in: text) else { return nil }
        var groups: [String] = []
        for idx in 1..<match.numberOfRanges {
            if let r = Range(match.range(at: idx), in: text) {
                groups.append(String(text[r]))
            } else {
                groups.append("")
            }
        }
        return RegexMatch(range: fullRange, groups: groups)
    }

    private static func trailingMatch(_ text: String, pattern: String) -> RegexMatch? {
        firstMatch(text, pattern: pattern)
    }
}
