import Foundation

/// A teammate: one job, its own instructions, its own model.
public struct Agent: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// One line shown under the name, e.g. "Inbox and invoices".
    public var role: String
    /// System prompt.
    public var instructions: String
    public var providerID: UUID
    public var model: String
    /// SF Symbol name. Kept for older state files; the avatar is now drawn from `look` and `tint`.
    public var symbol: String
    public var tint: Tint
    /// The silhouette of the teammate's character.
    public var look: Look
    /// Expressive eye personality; nil defaults to `.classic` so older state files decode unchanged.
    public var eyeStyle: EyeStyle?
    /// An explicit finish takes precedence over the default for this silhouette.
    public var avatarFinish: AvatarFinish?
    /// Reads web pages without asking first. Commands always ask unless the teammate is in full access.
    public var trustsWeb: Bool
    /// Runs commands, reads the web and uses its connectors without asking, and drops the command
    /// sandbox: commands run with the Mac's own permissions and can write anywhere the app can.
    /// Mail, posts and connector tools marked as destructive still ask.
    public var fullAccess: Bool = false
    /// The connectors this teammate may use, and which of them it may read without asking.
    public var connectors: [AgentConnector]
    /// The skills this teammate may load, by folder name.
    public var skills: [String]
    /// A folder of the person's (a code project, say) the teammate works in instead of its own.
    public var project: String?
    /// Where its tools act (ADR 0075). Changed only through `AppModel.setDestination`, which stops
    /// what was under way and drops what was approved for the old one.
    public internal(set) var destination: Destination = .local
    /// Goes up when the teammate moves or what it may do without asking changes, so a copy an
    /// editor took earlier can be told apart. Copies do not outlive a launch, so it is not saved.
    var accessRevision = 0
    /// When another teammate hands it work, its answer waits for the person's OK before going back.
    public var holdsWork: Bool
    /// A shape the person imported, drawn instead of `look` when set.
    public var customLook: CustomLook?
    /// Shown first in the sidebar, above folders.
    public var isPinned: Bool
    /// Kept out of the sidebar until the person shows hidden teammates. It still works.
    public var isHidden: Bool
    /// The brain it answers with when its own fails for good (no credit, down, a wrong key).
    public var backupProviderID: UUID?
    public var backupModel: String?
    /// How hard it thinks before it answers, on brains that let the person choose.
    public var reasoningEffort: ReasoningEffort
    /// The Google account it reads and writes; nil is the first, the person's own.
    public var googleAccountID: UUID?
    /// Checks in on its own every so often; nil, the default, is off.
    public var heartbeat: Heartbeat?
    /// Whether Daytona's approval-gated cloud computer tool is available in this teammate's chats.
    public var daytonaEnabled: Bool
    /// Notes and checklist items this teammate keeps for itself across chats (ADR 0067).
    public var scratchpad: [ScratchItem]
    /// The provider and model that do screen work for this teammate when its own brain cannot
    /// see, or when it is told to hand a computer task over (ADR 0068). Nil means its own brain.
    public var computerProviderID: UUID?
    public var computerModel: String?

    public init(
        id: UUID = UUID(),
        name: String,
        role: String = "",
        instructions: String = "",
        providerID: UUID,
        model: String,
        symbol: String = "person.crop.circle",
        tint: Tint = .sage,
        look: Look? = nil,
        eyeStyle: EyeStyle? = nil,
        avatarFinish: AvatarFinish? = nil,
        trustsWeb: Bool = false,
        connectors: [AgentConnector] = [],
        skills: [String] = [],
        project: String? = nil,
        holdsWork: Bool = false,
        customLook: CustomLook? = nil,
        isPinned: Bool = false,
        isHidden: Bool = false,
        backupProviderID: UUID? = nil,
        backupModel: String? = nil,
        reasoningEffort: ReasoningEffort = .automatic,
        daytonaEnabled: Bool = false,
        scratchpad: [ScratchItem] = [],
        computerProviderID: UUID? = nil,
        computerModel: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.instructions = instructions
        self.providerID = providerID
        self.model = model
        self.symbol = symbol
        self.tint = tint
        self.look = look ?? Look(matching: tint)
        self.eyeStyle = eyeStyle
        self.avatarFinish = avatarFinish
        self.trustsWeb = trustsWeb
        self.connectors = connectors
        self.skills = skills
        self.project = project
        self.holdsWork = holdsWork
        self.customLook = customLook
        self.isPinned = isPinned
        self.isHidden = isHidden
        self.backupProviderID = backupProviderID
        self.backupModel = backupModel
        self.reasoningEffort = reasoningEffort
        self.daytonaEnabled = daytonaEnabled
        self.scratchpad = scratchpad
        self.computerProviderID = computerProviderID
        self.computerModel = computerModel
    }

    /// The project folder, when it still exists and the teammate works on this Mac.
    public var projectURL: URL? {
        guard destination.isLocal, let project else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return URL(fileURLWithPath: project, isDirectory: true)
    }

    /// Resolved eye personality (defaults to `.classic` for teammates saved before eye styles existed).
    public var resolvedEyeStyle: EyeStyle { eyeStyle ?? .classic }

    /// Imported silhouettes keep their original treatment unless the person chooses another.
    public var resolvedFinish: AvatarFinish {
        avatarFinish ?? (customLook == nil ? .flat : .plush)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, role, instructions, providerID, model, symbol, tint, look, eyeStyle, avatarFinish
        case trustsWeb, fullAccess, connectors, skills, project, holdsWork, customLook
        case isPinned, isHidden, backupProviderID, backupModel, reasoningEffort, heartbeat, googleAccountID, daytonaEnabled, scratchpad, computerProviderID, computerModel, destination
    }

    /// Fields added after the first release decode with defaults, so older state files still open.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        role = try container.decodeIfPresent(String.self, forKey: .role) ?? ""
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        providerID = try container.decode(UUID.self, forKey: .providerID)
        model = try container.decode(String.self, forKey: .model)
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol) ?? "person.crop.circle"
        tint = try container.decodeIfPresent(Tint.self, forKey: .tint) ?? .sage
        look = try container.decodeIfPresent(Look.self, forKey: .look) ?? Look(matching: tint)
        eyeStyle = try container.decodeIfPresent(EyeStyle.self, forKey: .eyeStyle)
        avatarFinish = try container.decodeIfPresent(AvatarFinish.self, forKey: .avatarFinish)
        trustsWeb = try container.decodeIfPresent(Bool.self, forKey: .trustsWeb) ?? false
        fullAccess = try container.decodeIfPresent(Bool.self, forKey: .fullAccess) ?? false
        connectors = try container.decodeIfPresent([AgentConnector].self, forKey: .connectors) ?? []
        skills = try container.decodeIfPresent([String].self, forKey: .skills) ?? []
        project = try container.decodeIfPresent(String.self, forKey: .project)
        holdsWork = try container.decodeIfPresent(Bool.self, forKey: .holdsWork) ?? false
        customLook = try container.decodeIfPresent(CustomLook.self, forKey: .customLook)
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        backupProviderID = try container.decodeIfPresent(UUID.self, forKey: .backupProviderID)
        backupModel = try container.decodeIfPresent(String.self, forKey: .backupModel)
        reasoningEffort = try container.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort) ?? .automatic
        googleAccountID = try container.decodeIfPresent(UUID.self, forKey: .googleAccountID)
        heartbeat = try container.decodeIfPresent(Heartbeat.self, forKey: .heartbeat)
        daytonaEnabled = try container.decodeIfPresent(Bool.self, forKey: .daytonaEnabled) ?? false
        scratchpad = try container.decodeIfPresent([ScratchItem].self, forKey: .scratchpad) ?? []
        computerProviderID = try container.decodeIfPresent(UUID.self, forKey: .computerProviderID)
        computerModel = try container.decodeIfPresent(String.self, forKey: .computerModel)
        destination = try container.decodeDestination(forKey: .destination)
    }

    /// The avatar color a new teammate gets: the first one nobody uses yet.
    public static func nextTint(after agents: [Agent]) -> Tint {
        let used = Set(agents.map(\.tint))
        return Tint.allCases.first { !used.contains($0) } ?? Tint.allCases[agents.count % Tint.allCases.count]
    }
}

/// How long a brain thinks before answering. Automatic sends nothing and lets the model decide.
public enum ReasoningEffort: String, Codable, CaseIterable, Sendable {
    case automatic, low, medium, high

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    /// Thinking tokens for providers that take a budget instead of a level.
    public var thinkingBudget: Int? {
        switch self {
        case .automatic: nil
        case .low: 2_048
        case .medium: 8_192
        case .high: 24_576
        }
    }
}

/// Avatar colors. The app maps each to a color that works in light and dark.
public enum Tint: String, Codable, CaseIterable, Sendable {
    // Original six stay first so default tint ordering and existing tests remain stable.
    case sage, amber, iris, sky, coral, rose
    // Six extra curated tones: vivid enough for avatars, warm enough for light and dark themes.
    case mint, cobalt, orchid, terracotta, sand, slate

    /// Spectrum order for color pickers: warm reds/oranges/yellows through greens, blues, violets, pink, caramel and graphite.
    public static let paletteOrder: [Tint] = [
        .coral, .terracotta, .amber, .mint, .sage, .sky,
        .cobalt, .iris, .orchid, .rose, .sand, .slate,
    ]

    /// Human-readable color name matching the vibrant avatar palette.
    public var displayName: String {
        switch self {
        case .coral: "Red"
        case .terracotta: "Orange"
        case .amber: "Yellow"
        case .mint: "Green"
        case .sage: "Turquoise"
        case .sky: "Blue"
        case .cobalt: "Indigo"
        case .iris: "Violet"
        case .orchid: "Magenta"
        case .rose: "Pink"
        case .sand: "Caramel"
        case .slate: "Graphite"
        }
    }
}

/// Surface treatment for a teammate's character: studio-lit plush fur or crisp minimal flat vector.
public enum AvatarFinish: String, Codable, CaseIterable, Sendable {
    case plush, flat

    public var title: String {
        switch self {
        case .plush: "Plush"
        case .flat: "Flat"
        }
    }
}

/// Expressive eye personalities for character avatars. Every style is baked into cached pictures
/// and animates with Core Animation when live, keeping idle CPU at zero.
public enum EyeStyle: String, Codable, CaseIterable, Sendable {
    /// Paired pill eyes with a slight lean.
    case classic
    /// Larger, bright curious ovals.
    case wide
    /// Friendly round beads.
    case round
    /// Crisp minimal tiny dots.
    case dots
    /// Cozy half-lidded horizontal pills.
    case sleepy
    /// Subtle inward-angled determined eyes.
    case focused
    /// Playful outward-tilted slant.
    case tilted
    /// One tall pill + one small cheeky dot.
    case curious
    /// One open pill + one happy closed arc.
    case wink
    /// Permanently joyful upturned arcs.
    case cheerful
    /// Calm zen horizontal dashes.
    case calm
    /// Peeking playfully to the side.
    case side

    public var title: String {
        switch self {
        case .classic: "Classic"
        case .wide: "Wide"
        case .round: "Round"
        case .dots: "Dots"
        case .sleepy: "Sleepy"
        case .focused: "Focused"
        case .tilted: "Tilted"
        case .curious: "Curious"
        case .wink: "Wink"
        case .cheerful: "Cheerful"
        case .calm: "Calm"
        case .side: "Side Glance"
        }
    }
}

/// Character silhouettes. Each teammate is a little creature with its own shape.
public enum Look: String, Codable, CaseIterable, Sendable {
    // Original six stay first so default tint→look pairings and existing crews never shift.
    case bloom, pebble, star, drop, cloud, arch
    // Six extra silhouettes: clear at 22 pt in the sidebar and distinct at 64 pt.
    case cat, bear, bunny, ghost, clover, sprout

    /// The look a color gets by default, so a fresh crew is varied without anyone choosing.
    public init(matching tint: Tint) {
        let looks = Look.allCases
        self = looks[Tint.allCases.firstIndex(of: tint)! % looks.count]
    }
}

/// Any endpoint that speaks the OpenAI chat completions format:
/// xAI, OpenAI, Anthropic's compatibility layer, Ollama, OpenRouter, LM Studio...
public struct ProviderConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var baseURL: URL
    public var defaultModel: String
    public var requiresKey: Bool

    public init(id: UUID = UUID(), name: String, baseURL: URL, defaultModel: String, requiresKey: Bool = true) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.requiresKey = requiresKey
    }

    /// Whose mark the brain menu shows beside this provider's models: a local brain by itself,
    /// anything else by the host it talks to. Anthropic's API shows Claude's mark, the models'
    /// own, which people know better than the company's. Nil for a host Muster does not know.
    public var brand: String? {
        switch LocalBrain(providerID: id) {
        case .claudeCode: return "claude"
        case .openCode: return "opencode"
        case .codex: return "openai"
        case .gemini: return "gemini"
        case nil: break
        }
        if id == ChatGPTPlan.providerID { return "openai" }
        let host = baseURL.host()?.lowercased() ?? ""
        let hosts: [(String, String)] = [
            ("anthropic.com", "claude"), ("openai.com", "openai"), ("x.ai", "xai"),
            ("deepseek.com", "deepseek"), ("googleapis.com", "gemini"), ("openrouter.ai", "openrouter"),
            ("mistral.ai", "mistral"), ("groq.com", "groq"), ("perplexity.ai", "perplexity"),
            ("moonshot.ai", "kimi"), ("moonshot.cn", "kimi"), ("aliyuncs.com", "qwen"), ("llama.com", "meta"),
        ]
        if let match = hosts.first(where: { host == $0.0 || host.hasSuffix("." + $0.0) }) { return match.1 }
        // Ollama listens on its own port on this Mac.
        if baseURL.port == 11434 { return "ollama" }
        return nil
    }

    /// Whether its API lets the person set how hard the model reasons. Local CLI brains and
    /// providers without the setting leave it to the model.
    public var takesReasoningEffort: Bool {
        guard LocalBrain(providerID: id) == nil else { return false }
        return ["openai", "claude", "gemini", "groq", "openrouter", "xai"].contains(brand ?? "")
    }

    /// What a good default from this provider's model list looks like, for when its preset's
    /// model is retired: names rotate faster than Muster ships.
    public var modelHint: String {
        switch brand {
        case "gemini": "flash"
        case "kimi": "kimi-k"
        case "mistral": "medium"
        case "openai": "mini"
        case "xai": "grok"
        case "deepseek": "flash"
        default: ""
        }
    }

    public static func presets() -> [ProviderConfig] {
        [
            ProviderConfig(name: "xAI", baseURL: URL(string: "https://api.x.ai/v1")!, defaultModel: "grok-4"),
            ProviderConfig(
                name: "Anthropic",
                baseURL: URL(string: "https://api.anthropic.com/v1")!,
                defaultModel: "claude-sonnet-5-6"
            ),
            ProviderConfig(name: "OpenAI", baseURL: URL(string: "https://api.openai.com/v1")!, defaultModel: "gpt-5-mini"),
            ProviderConfig(
                name: "DeepSeek",
                baseURL: URL(string: "https://api.deepseek.com/v1")!,
                defaultModel: deepSeekModel
            ),
            ProviderConfig(
                name: "Gemini",
                baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!,
                defaultModel: "gemini-3.8-flash"
            ),
            ProviderConfig(name: "OpenRouter", baseURL: URL(string: "https://openrouter.ai/api/v1")!, defaultModel: "openrouter/auto"),
            ProviderConfig(name: "Mistral", baseURL: URL(string: "https://api.mistral.ai/v1")!, defaultModel: "mistral-medium-latest"),
            ProviderConfig(name: "Groq", baseURL: URL(string: "https://api.groq.com/openai/v1")!, defaultModel: "openai/gpt-oss-120b"),
            ProviderConfig(name: "Kimi", baseURL: URL(string: "https://api.moonshot.ai/v1")!, defaultModel: "kimi-k3"),
            ChatGPTPlan.preset(),
        ] + LocalBrain.enabledCases.map { $0.preset() }
    }

    /// Where the person makes a key for it, for the presets Muster knows.
    public var keysURL: URL? {
        switch baseURL.host {
        case "api.x.ai": URL(string: "https://console.x.ai")
        case "api.anthropic.com": URL(string: "https://console.anthropic.com/settings/keys")
        case "api.openai.com": URL(string: "https://platform.openai.com/api-keys")
        case "api.deepseek.com": URL(string: "https://platform.deepseek.com/api_keys")
        default: nil
        }
    }

    /// Whether its models take pictures. DeepSeek's API and Antigravity's text-only headless
    /// prompt read text only.
    public var seesPictures: Bool {
        if LocalBrain(providerID: id) == .gemini { return false }
        return baseURL.host?.contains("deepseek") != true
    }

    /// DeepSeek retired `deepseek-chat`; its API serves this one now.
    public static let deepSeekModel = "deepseek-flash"
    static let retiredDeepSeekModel = "deepseek-chat"
}

/// How a model id reads in the interface: "claude-opus-5-5" → "Opus 5.5".
public enum ModelName {
    public static func display(_ model: String) -> String {
        if model.isEmpty { return "Default" }
        if model == LocalBrain.openCodeAutoFreeModel { return "Latest free · OpenCode" }
        if model == ChatGPTPlan.latestModel { return "Latest on ChatGPT" }
        if let known = OpenAIModels.name(for: model) { return known }
        if let planKnown = ChatGPTPlan.knownModelName(for: model) { return planKnown }
        let id = model.lowercased()
        /// "5-5" → "5.5", "4-5-20251001" → "4.5", "4-fast" → "4 Fast": numbers join with dots,
        /// trailing 8-digit release dates are dropped, and words are capitalized.
        func version(after prefix: String) -> String {
            var parts = id.dropFirst(prefix.count).split(separator: "-").map(String.init)
            if parts.count > 1, let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) {
                parts.removeLast()
            }
            var groups: [String] = []
            for part in parts {
                let isNumber = part.allSatisfy(\.isNumber)
                if isNumber, let last = groups.last, last.last?.isNumber == true {
                    groups[groups.count - 1] += "." + part
                } else {
                    let word = part == "xhigh" ? "XHigh" : part.capitalized
                    groups.append(isNumber ? part : word)
                }
            }
            return groups.joined(separator: " ")
        }
        for family in ["opus", "sonnet", "haiku", "fable"] where id.hasPrefix("claude-\(family)-") {
            return "\(family.capitalized) \(version(after: "claude-\(family)-"))"
        }
        if id.hasPrefix("grok-") { return "Grok " + version(after: "grok-") }
        if id.hasPrefix("gpt-") {
            let parts = id.dropFirst(4).split(separator: "-").map(String.init)
            guard let first = parts.first else { return "GPT" }
            if first.first?.isNumber == true {
                let suffix = parts.dropFirst().map(\.capitalized)
                return suffix.isEmpty ? "GPT-\(first)" : "GPT-\(first) \(suffix.joined(separator: " "))"
            }
            return "GPT " + parts.map(\.capitalized).joined(separator: " ")
        }
        if id.hasPrefix("deepseek") {
            return id == "deepseek-chat" ? "DeepSeek" : "DeepSeek " + version(after: "deepseek-")
        }
        if id.hasPrefix("gemini-") { return "Gemini " + version(after: "gemini-") }
        // Claude Code's short names, and OpenCode's "provider/model".
        if ["opus", "sonnet", "haiku", "fable"].contains(id) { return id.capitalized }
        if let slash = id.lastIndex(of: "/") {
            return id[id.index(after: slash)...].split(separator: "-").map { $0.capitalized }.joined(separator: " ")
        }
        return model
    }
}

public enum Role: String, Codable, Sendable {
    /// `tool` only appears inside a running turn; it is never stored.
    case system, user, assistant, tool
}

/// Something a teammate did, or asks to do, with its tools. Shown as a card in its conversation.
public struct Activity: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case command, web, read, write, edit, search, git, list, remember, forget, schedule, unschedule, connector, skill, macApp, google, cloudComputer
        /// Computer use: which apps are open, and what one of them shows (ADR 0023).
        case openApps, lookAt
        /// A click, typed text or keys in another app; always asks first (ADR 0024).
        case operate
        /// The teammate hands an app to the person for something it must not see or type (ADR 0025).
        case handOver
        /// The vault: asking the person to save a login, and filling one in (ADR 0026).
        case loginRequest, fillLogin, fillCard, fillAddress
        /// Its own brain failed and the backup answered; `subject` says which, `reason` why.
        case backup
        /// A message it posted in a room it sits in; `app` is the room, `subject` the words.
        case roomPost
        /// A picture made with the person's key; `subject` is the description, `app` the model.
        case picture
    }
    public enum Status: String, Codable, Sendable { case waiting, running, done, denied, failed }

    public enum RoutineChange: String, Codable, Sendable {
        case scheduled, edited, paused, resumed
    }
    public var routineChange: RoutineChange?
    public var kind: Kind
    /// The command, URL, file path, remembered fact or connector tool.
    public var subject: String
    /// Why, in the teammate's words. Shown when it asks for approval.
    public var reason: String?
    public var status: Status
    public var output: String?
    /// For a connector or a Mac app that adds something: the app's name and the arguments,
    /// so the card reads on its own. A Mac app that only reads leaves `arguments` nil and shows as a line.
    public var app: String?
    public var arguments: String?
    /// Only a completed foreground process supplies this. Never infer it from printed text.
    public var commandExitCode: Int32?
    /// A command started in the background: its job id (ADR 0038).
    public var jobID: String?
    /// How that job ended, for its badge ("Exit 0", "Stopped"); nil while it runs.
    public var jobEnding: String?
    /// The line that says a job ended while its teammate was not answering.
    public var jobLine: Bool?
    /// A write or edit whose previous version was kept, so the card can offer Restore (ADR 0041).
    public var checkpointed: Bool?
    /// The line for the person's Restore: the card of the step it undid.
    public var restoredFrom: UUID?
    /// The step waited on the person's yes. While its turn goes on it stays a line of its own,
    /// so what they just allowed does not vanish into a fold.
    public var asked: Bool?
    /// Structured consent metadata for Other apps read, capture and remote-upload approvals
    /// so every approval surface renders the exact authorized window, scope, provider and duration.
    public var desktopConsent: DesktopConsentDetail?
    /// Pictures, videos and sounds this step left in the workspace, shown under it.
    public var files: [String]?
    /// Where it runs and what became of it, for a step in a remote workspace.
    public var remote: RemoteStep?
    /// The card of the step this one puts back, for a Restore in a remote workspace.
    public var restores: UUID?

    public init(
        kind: Kind,
        subject: String,
        reason: String? = nil,
        status: Status = .running,
        output: String? = nil,
        app: String? = nil,
        arguments: String? = nil,
        jobID: String? = nil,
        desktopConsent: DesktopConsentDetail? = nil
    ) {
        self.kind = kind
        self.subject = subject
        self.reason = reason
        self.status = status
        self.output = output
        self.app = app
        self.arguments = arguments
        self.jobID = jobID
        self.desktopConsent = desktopConsent
    }

    /// What the teammate is doing while this runs, in a few words for the line under its work.
    public var present: String {
        let file = (subject as NSString).lastPathComponent
        return switch kind {
        case .command: "Running a command"
        case .web: "Reading \(URL(string: subject)?.host() ?? "a page")"
        case .read: "Reading \(file)"
        case .write: "Writing \(file)"
        case .edit: "Editing \(file)"
        case .search: "Searching for \(subject)"
        case .git: "Reading the git \(subject)"
        case .list: "Looking through the files"
        case .remember: "Saving a memory"
        case .forget: "Forgetting something"
        case .schedule, .unschedule: "Setting up a routine"
        case .connector: "Using \(app ?? "a connector")"
        case .skill: "Reading the skill \(subject)"
        case .macApp: "Working in \(app ?? "a Mac app")"
        case .google: "Working in \(app ?? "Google")"
        case .openApps: "Looking at which apps are open"
        case .lookAt:
            if let consent = desktopConsent {
                switch consent.purpose {
                case .readWindow: "Reading \(consent.appName)"
                case .captureCrop: "Capturing a region of \(consent.appName)"
                case .captureFullWindow: "Capturing \(consent.appName)"
                case .sendCaptureToProvider: "Sending \(consent.appName) capture to \(consent.providerName ?? "provider")"
                }
            } else {
                "Looking at \(app ?? "an app")"
            }
        case .operate: "Working in \(app ?? "an app")"
        case .handOver: "Waiting for you in \(app ?? "an app")"
        case .loginRequest, .fillLogin, .fillCard, .fillAddress: "Filling in \(app ?? "a form")"
        case .backup: "Switching to its backup brain"
        case .roomPost: "Posting in \(app ?? "a room")"
        case .picture: "Making a picture"
        case .cloudComputer: "Working on a Daytona computer"
        }
    }

    /// How the activity reads back to a model in later turns.
    public var transcript: String {
        let (ask, did): (String, String) = switch kind {
        case .command: ("run `\(subject)`", "ran `\(subject)`")
        case .web: ("read \(subject)", "read \(subject)")
        case .read: ("read the file \(subject)", "read the file \(subject)")
        case .write: ("write the file \(subject)", "wrote the file \(subject)")
        case .edit: ("edit the file \(subject)", "edited the file \(subject)")
        case .search: ("search the files for \(subject)", "searched the files for \(subject)")
        case .git: ("read the git \(subject)", "read the git \(subject)")
        case .macApp: ("\(subject) in \(app ?? "a Mac app")", "\(subject) in \(app ?? "a Mac app")")
        case .google: ("\(subject) in \(app ?? "Google")", "\(subject) in \(app ?? "Google")")
        case .openApps: ("see which apps are open", "looked at which apps are open")
        case .lookAt:
            if let consent = desktopConsent {
                (consent.attentionSummary, consent.attentionSummary)
            } else {
                ("look at \(app ?? "an app")'s window", "looked at \(app ?? "an app")'s window")
            }
        case .loginRequest: ("ask for a login for \(subject)", "asked for a login for \(subject)")
        case .fillCard: ("fill the card \(subject) in \(app ?? "an app")", "filled the card \(subject) in \(app ?? "an app")")
        case .backup: ("answer with \(subject)", "answered with \(subject), since my own brain failed")
        case .picture: ("make the picture: \(subject)", "made a picture (\((files ?? []).joined(separator: ", "))): \(subject)")
        case .roomPost: ("post in \(app ?? "a room")", "posted in \(app ?? "a room"): \(subject)")
        case .cloudComputer: ("\(subject)", "\(subject)")
        case .fillAddress: ("fill the address \(subject) in \(app ?? "an app")", "filled the address \(subject) in \(app ?? "an app")")
        case .fillLogin: ("fill the saved login for \(subject) in \(app ?? "an app")", "filled the saved login for \(subject) in \(app ?? "an app")")
        case .handOver: ("hand \(app ?? "an app") to the person: \(subject)", "handed \(app ?? "an app") to the person: \(subject)")
        case .operate: ("\(subject) in \(app ?? "an app")", "did this in \(app ?? "an app"): \(subject)")
        case .list: ("list \(subject.isEmpty ? "my workspace" : subject)", "listed \(subject.isEmpty ? "my workspace" : subject)")
        case .remember: ("remember \"\(subject)\"", "remembered \"\(subject)\"")
        case .forget: ("forget \"\(subject)\"", "forgot \"\(subject)\"")
        case .schedule: ("manage the routine \(subject)", "\(routineChange?.rawValue ?? "scheduled") the routine \(subject)")
        case .unschedule: ("cancel the routine \(subject)", "cancelled the routine \(subject)")
        case .skill: ("use the skill \(subject)", "used the skill \(subject)")
        case .connector:
            (
                "use \(app ?? "a connected app")'s \(subject)",
                "used \(app ?? "a connected app")'s \(subject)"
            )
        }
        if restoredFrom != nil {
            return "[The person put \(subject) back as it was before an earlier step of mine]"
        }
        if let jobID, kind == .command, status != .denied, status != .waiting {
            let tail = (output ?? "").suffix(600)
            if let jobEnding {
                return "[Background job \(jobID), `\(subject)`, ended: \(jobEnding). Last output: \(tail)]"
            }
            return status == .running
                ? "[I started `\(subject)` in the background as \(jobID); read it with job_output]"
                : "[Background job \(jobID), `\(subject)`: \(output ?? "")]"
        }
        switch status {
        case .denied: return "[I asked to \(ask) and was told no]"
        case .failed: return "[I tried to \(ask) and it failed: \((output ?? "").prefix(600))]"
        case .waiting, .running: return "[I was about to \(ask) when this was interrupted]"
        case .done:
            let result = (output ?? "").prefix(600)
            return result.isEmpty ? "[I \(did)]" : "[I \(did). Result: \(result)]"
        }
    }
}

/// A piece of work one teammate handed to another, shown as a card in the asker's conversation.
public struct Handoff: Codable, Equatable, Sendable {
    public var teammateID: UUID
    public var request: String
    /// Nil while the teammate is still working on it.
    public var reply: String?
    public var failed: Bool
    /// Where the answer stands when the teammate holds its work for the person (ADR 0028).
    public var hold: Hold?
    /// Where the work stands, as the teammate said in its last line (ADR 0054). Nil when it said
    /// nothing in that shape, and for handoffs from before outcomes.
    public var routineHandoff: RoutineHandoff?
    public var outcome: HandoffOutcome?

    /// Only the person may see a held reply until they pass it on.
    var canShareReply: Bool { hold == nil || hold == .passed }

    public enum Hold: String, Codable, Sendable {
        /// The answer is in and waits for the person.
        case waiting
        case passed
        /// The person kept it back; the asker was told to stop there.
        case kept
    }

    public init(
        teammateID: UUID, request: String, reply: String? = nil, failed: Bool = false, hold: Hold? = nil,
        outcome: HandoffOutcome? = nil
    ) {
        self.teammateID = teammateID
        self.request = request
        self.reply = reply
        self.failed = failed
        self.hold = hold
        self.outcome = outcome
    }
}

/// How a handoff ended, read from one fixed last line the teammate is asked to write, so the
/// asker and the card do not have to guess from prose whether it is done (ADR 0054).
public struct HandoffOutcome: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case done
        /// Partly done; `detail` says what remains.
        case unfinished
        /// Cannot go on; `detail` says what is missing.
        case blocked
        /// Only the person can decide; `detail` is the one question.
        case needsDecision
        /// Nothing to do; `detail` says why.
        case nothingToDo

        /// The words the teammate writes after `Outcome:`.
        public var word: String {
            switch self {
            case .done: "done"
            case .unfinished: "unfinished"
            case .blocked: "blocked"
            case .needsDecision: "needs decision"
            case .nothingToDo: "nothing to do"
            }
        }
    }

    public var kind: Kind
    public var detail: String?

    public init(_ kind: Kind, detail: String? = nil) {
        self.kind = kind
        self.detail = detail
    }

    /// The person is the one who can move it on.
    public var needsPerson: Bool { kind == .blocked || kind == .needsDecision }

    /// The line as the asker and later turns read it: `blocked — the bank login expired`.
    public var line: String { detail.map { "\(kind.word) — \($0)" } ?? kind.word }

    /// The answer without its outcome line, and the outcome it gave. An answer whose last line is
    /// not an outcome comes back whole, with none.
    public static func split(_ answer: String) -> (reply: String, outcome: HandoffOutcome?) {
        var lines = answer.components(separatedBy: .newlines)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last, let outcome = parse(line: last) else { return (answer, nil) }
        lines.removeLast()
        let reply = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (reply, outcome)
    }

    static func parse(line: String) -> HandoffOutcome? {
        // Models dress a label in bold or code; the words are what count.
        let plain = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t*_`>"))
        guard plain.lowercased().hasPrefix("outcome:") else { return nil }
        let value = plain.dropFirst("outcome:".count).trimmingCharacters(in: CharacterSet(charactersIn: " \t*_`"))
        // Longest word first, so "needs decision" is not read as something shorter.
        for kind in Kind.allCases.sorted(by: { $0.word.count > $1.word.count })
        where value.lowercased().hasPrefix(kind.word) {
            let rest = value.dropFirst(kind.word.count)
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t—–-:.*_`"))
            return HandoffOutcome(kind, detail: rest.isEmpty ? nil : rest)
        }
        return nil
    }
}

public struct ChatMessage: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var role: Role
    public var content: String
    public var createdAt: Date
    /// The provider failed; `content` holds the error. Never sent back to the model.
    public var isError: Bool
    /// For a `user` message written by another teammate rather than by the person.
    public var author: UUID?
    /// For an `assistant` message that is a handoff card rather than text.
    public var handoff: Handoff?
    public var handoffOriginID: UUID?
    /// For an `assistant` message that is a tool activity card rather than text.
    public var activity: Activity?
    /// For an `assistant` message that is the teammate's plan for the current job, ticked off as
    /// it goes (ADR 0033). Replaced whole by `update_plan`; one card per turn.
    public var plan: Plan?
    /// For a `user` message the scheduler sent on the person's behalf.
    public var routineID: UUID?
    /// The routine's title when it ran: a teammate's one-off wake-up is gone by the time it shows.
    public var routineTitle: String?
    /// True when this routine run was a rehearsal (read-only dry run, ADR 0056).
    public var routineDryRun: Bool?
    /// In a room: the task this line handed to the teammate's own chat (work_on_it).
    public var tookOn: String?
    /// In a room: a card that lives in the author's own chat (a draft), shown here as well.
    public var shows: UUID?
    /// For an `assistant` message that is a draft card for the person to send.
    public var draft: Draft?
    /// For an `assistant` message that is a question with options for the person.
    public var choice: Choice?
    /// For an `assistant` message that asks to approve shipping/merging a GitHub pull request.
    public var shipPR: ShipPR?
    /// For an `assistant` message the person can hear. The words are `text`; the bubble stays empty.
    public var voiceNote: VoiceNote?
    /// Rows the person can scan, and act on.
    public var table: DataTable?
    /// A small chart drawn from numbers the teammate passed.
    public var chart: DataChart?
    /// A longer write-up saved in the workspace.
    public var document: WorkDocument?
    /// For a `user` message: what its @ and / references added (attached files, loaded
    /// skills). Sent to the model after the text, never shown in the bubble.
    public var context: String?
    /// Emoji left on this message by the person or by teammates.
    public var reactions: [Reaction]?
    /// For a `user` message: the earlier message it answers.
    public var replyTo: Quote?
    /// For a `user` message: the files that went with it, drawn above the bubble (pictures as
    /// pictures). What they say reaches the model through `context`.
    public var attachments: [Reference]?
    /// For an `assistant` message: what the model reasoned before it answered, when the brain
    /// shows it. Kept for the person to read; never sent back to a model.
    public var reasoning: String?
    /// How long it reasoned, in seconds.
    public var thoughtFor: Double?
    /// The harness changed what the model reads: a line in the chat (ADR 0039).
    public var contextNote: ContextNote?
    /// Bookmarked by the person so it stays easy to jump back to from the teammate's panel.
    public var pinned: Bool?

    public var isPinned: Bool { pinned == true }

    public init(
        id: UUID = UUID(),
        role: Role,
        content: String,
        createdAt: Date = .now,
        isError: Bool = false,
        author: UUID? = nil,
        handoff: Handoff? = nil,
        activity: Activity? = nil,
        plan: Plan? = nil,
        routineID: UUID? = nil,
        draft: Draft? = nil,
        context: String? = nil,
        choice: Choice? = nil,
        shipPR: ShipPR? = nil,
        voiceNote: VoiceNote? = nil,
        table: DataTable? = nil,
        chart: DataChart? = nil,
        document: WorkDocument? = nil,
        reactions: [Reaction]? = nil,
        replyTo: Quote? = nil,
        contextNote: ContextNote? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.isError = isError
        self.author = author
        self.handoff = handoff
        self.activity = activity
        self.plan = plan
        self.routineID = routineID
        self.draft = draft
        self.context = context
        self.choice = choice
        self.shipPR = shipPR
        self.voiceNote = voiceNote
        self.table = table
        self.chart = chart
        self.document = document
        self.reactions = reactions
        self.replyTo = replyTo
        self.contextNote = contextNote
    }

    /// The pictures that went with it.
    public var pictures: [Reference] { (attachments ?? []).filter(\.isPicture) }
    public var hasPictures: Bool { !pictures.isEmpty }

    /// The text a model reads for this message: what was typed, then what its references added.
    public var contentWithContext: String {
        let typed = replyTo.map { "[Replying to this earlier message: \"\($0.text)\"]\n" + content } ?? content
        return context.map { typed + "\n\n" + $0 } ?? typed
    }

    /// What the person thought of a reply, as a note the teammate reads after it.
    var reactionNote: String? {
        let theirs = (reactions ?? []).filter { $0.author == nil }.map(\.emoji)
        return theirs.isEmpty ? nil : "[The person reacted \(theirs.joined()) to this]"
    }

    /// A reply that never got any words, card or error: safe to drop.
    public var isBlank: Bool {
        content.isEmpty && handoff == nil && activity == nil && plan == nil && draft == nil && choice == nil
            && shipPR == nil && contextNote == nil
            && voiceNote == nil && table == nil && chart == nil && document == nil && !isError
            && (attachments ?? []).isEmpty
    }
}

public struct Conversation: Codable, Equatable, Sendable {
    public var agentID: UUID
    public var messages: [ChatMessage]
    /// Deferred tools the teammate loaded in this conversation with `tool_search` (ADR 0040).
    public var loadedTools: [String]?
    /// The steps Muster quitting cut off, until the teammate's next answer has been told (ADR 0055).
    public var cutOff: [String]?

    public init(agentID: UUID, messages: [ChatMessage] = []) {
        self.agentID = agentID
        self.messages = messages
    }

    /// How many recent messages a model sees. Older ones live on in memory, not in the prompt.
    public static let window = 40

    /// Stream updates usually target the last message. Keep that path constant time while still
    /// finding an active reply when newer messages were appended during its run.
    static func messageIndex(_ id: UUID, in messages: [ChatMessage]) -> Int? {
        if let last = messages.indices.last, messages[last].id == id { return last }
        return messages.lastIndex { $0.id == id }
    }

    /// What the model sees: the system prompt, then every finished, non-error message. Past
    /// handoffs come back as plain text, so any provider can read them without tool-call history.
    /// The latest messages, at most `window` of them. The start moves in steps of half a window
    /// rather than one message at a time, so the provider's cache of the conversation's opening
    /// keeps matching for many answers in a row.
    static func windowed<C: RandomAccessCollection>(_ messages: C, window: Int) -> C.SubSequence where C.Index == Int {
        messages.dropFirst(alignedDrop(count: messages.count, window: window))
    }

    private static func alignedDrop(count: Int, window: Int) -> Int {
        let overflow = count - window
        guard overflow > 0 else { return 0 }
        let step = max(1, window / 2)
        return min(count, (overflow + step - 1) / step * step)
    }

    /// Keeps the same cache-aligned window without first copying every eligible message.
    /// At most `window` eligible messages can survive the final alignment.
    static func windowed<C: BidirectionalCollection>(
        _ messages: C,
        matching isEligible: (ChatMessage) -> Bool,
        window: Int
    ) -> [ChatMessage] where C.Element == ChatMessage, C.Index == Int {
        let capacity = max(0, window)
        var newestFirst: [ChatMessage] = []
        var eligibleCount = 0

        for message in messages.reversed() where isEligible(message) {
            eligibleCount += 1
            if newestFirst.count < capacity {
                newestFirst.append(message)
            }
        }

        let drop = alignedDrop(count: eligibleCount, window: window)
        return Array(newestFirst.prefix(eligibleCount - drop).reversed())
    }

    private static func shown(_ messages: ArraySlice<ChatMessage>, window: Int) -> [ChatMessage] {
        windowed(messages, matching: { !$0.isError && $0.contextNote == nil }, window: window)
    }

    /// The messages a brain is shown. The rest of the conversation it does not know of.
    var shownIDs: Set<UUID> {
        let cut = messages.lastIndex { $0.contextNote?.kind == .rewritten && $0.contextNote?.summary != nil }
        return Set(Self.shown(messages[(cut.map { $0 + 1 } ?? 0)...], window: Self.window).map(\.id))
    }

    public func turns(
        instructions: String, names: [UUID: String] = [:], window: Int = Conversation.window, omittingCards: Set<UUID> = []
    ) -> [ChatTurn] {
        var turns: [ChatTurn] = []
        if !instructions.isEmpty {
            turns.append(ChatTurn(role: .system, content: instructions))
        }
        // After the person compacts, the model reads the summary instead of what came before.
        var shown = messages[...]
        if let cut = messages.lastIndex(where: { $0.contextNote?.kind == .rewritten }),
           let summary = messages[cut].contextNote?.summary {
            turns.append(ChatTurn(role: .user, content: "[Muster harness] The conversation so far, compacted:\n\(summary)"))
            shown = messages[(cut + 1)...]
        }
        for message in Self.shown(shown, window: window) {
            if let activity = message.activity {
                if !omittingCards.contains(message.id) {
                    turns.append(ChatTurn(role: .assistant, content: activity.transcript))
                }
            } else if let draft = message.draft {
                turns.append(ChatTurn(role: .assistant, content: draft.transcript))
            } else if let choice = message.choice {
                turns.append(ChatTurn(role: .assistant, content: choice.transcript))
            } else if let shipPR = message.shipPR {
                turns.append(ChatTurn(role: .assistant, content: shipPR.transcript))
            } else if let note = message.voiceNote {
                turns.append(ChatTurn(role: .assistant, content: note.text))
            } else if let table = message.table {
                turns.append(ChatTurn(role: .assistant, content: table.transcript))
            } else if let chart = message.chart {
                turns.append(ChatTurn(role: .assistant, content: chart.transcript))
            } else if let document = message.document {
                turns.append(ChatTurn(role: .assistant, content: document.transcript))
            } else if let plan = message.plan {
                turns.append(ChatTurn(role: .assistant, content: plan.transcript))
            } else if let handoff = message.handoff {
                let name = names[handoff.teammateID] ?? "a teammate"
                var text = "[I asked \(name): \(handoff.request)]"
                if handoff.canShareReply, let reply = handoff.reply {
                    text += "\n[\(name) answered: \(reply)]"
                    if let outcome = handoff.outcome {
                        text += "\n[Outcome: \(outcome.line)]"
                    }
                } else if handoff.hold == .kept {
                    text += "\n[\(name) answered, but the person kept it back]"
                } else if handoff.hold == .waiting {
                    text += "\n[\(name) answered, awaiting the person's review]"
                }
                turns.append(ChatTurn(role: .assistant, content: text))
            } else if !message.content.isEmpty, message.role == .assistant, let note = message.reactionNote {
                turns.append(ChatTurn(role: .assistant, content: message.content + "\n\n" + note))
            } else if !message.content.isEmpty || message.hasPictures {
                if message.routineID != nil {
                    turns.append(ChatTurn(role: .user, content: "[Scheduled routine] \(message.contentWithContext)"))
                } else if let author = message.author {
                    let name = names[author] ?? "A teammate"
                    turns.append(ChatTurn(role: .user, content: "\(name), your teammate, writes: \(message.contentWithContext)"))
                } else {
                    var turn = ChatTurn(role: message.role, content: message.contentWithContext)
                    turn.pictures = message.pictures
                    turns.append(turn)
                }
            }
        }
        return turns
    }
}

/// One thing kept across conversations: owned by one teammate (`ownerID`), scoped to one room
/// (`roomID`), or shared with the whole crew (both nil).
public struct Memory: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var ownerID: UUID?
    public var roomID: UUID?
    public var createdAt: Date

    public init(id: UUID = UUID(), text: String, ownerID: UUID?, roomID: UUID? = nil, createdAt: Date = .now) {
        self.id = id
        self.text = text
        self.ownerID = ownerID
        self.roomID = roomID
        self.createdAt = createdAt
    }

    public var isShared: Bool { ownerID == nil && roomID == nil }
    public var isRoomScoped: Bool { roomID != nil }
}

/// A thread shared by several teammates and the person. Teammate messages carry their `author`.
public struct Room: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// In speaking order: the first member answers when nobody is mentioned.
    public var memberIDs: [UUID]
    public var messages: [ChatMessage]
    /// Optional shared project folder (e.g. a git repo for multi-model PR/code reviews).
    /// When set, teammates with Muster tools can inspect files and git directly during their turn.
    public var project: String?

    public init(id: UUID = UUID(), name: String, memberIDs: [UUID], messages: [ChatMessage] = [], project: String? = nil) {
        self.id = id
        self.name = name
        self.memberIDs = memberIDs
        self.messages = messages
        self.project = project
    }

    public var hostID: UUID? { memberIDs.first }

    /// The shared project folder, when set and still on disk.
    public var projectURL: URL? {
        guard let project else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return URL(fileURLWithPath: project, isDirectory: true)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, memberIDs, messages, project
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        memberIDs = try container.decodeIfPresent([UUID].self, forKey: .memberIDs) ?? []
        messages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        project = try container.decodeIfPresent(String.self, forKey: .project)
    }
}

/// A heading in the sidebar the person names, holding teammates and rooms.
/// Something is in one folder at most; what is in none shows under Rooms and Teammates.
public struct Folder: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Teammate and room ids, in the order they were filed.
    public var memberIDs: [UUID]
    /// Folded to its heading. Searching opens it again while there is a needle.
    public var isCollapsed: Bool

    public init(id: UUID = UUID(), name: String, memberIDs: [UUID] = [], isCollapsed: Bool = false) {
        self.id = id
        self.name = name
        self.memberIDs = memberIDs
        self.isCollapsed = isCollapsed
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, memberIDs, isCollapsed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        memberIDs = try container.decodeIfPresent([UUID].self, forKey: .memberIDs) ?? []
        isCollapsed = try container.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
    }
}

/// Everything the app persists, except secrets (those live in the Keychain).
public struct AppState: Codable, Equatable, Sendable {
    public var providers: [ProviderConfig]
    public var agents: [Agent]
    public var conversations: [Conversation]
    public var rooms: [Room]
    public var memories: [Memory]
    public var routines: [Routine]
    /// MCP servers the person has added. Which teammate may use which lives on the teammate.
    public var connectors: [Connector]
    /// What the crew calls the person. Nil until set in Settings; the app then uses the Mac's name.
    public var userName: String?
    /// A few lines the person writes about themselves; every teammate reads them.
    public var userAbout: String?
    /// Mac apps the person switched on for the crew (Calendar, Reminders, Contacts).
    public var macApps: [MacApp]
    /// Which voice speaks a note. The Mac, unless the person picks a provider.
    public var speech: SpeechChoice
    /// The ChatGPT plan on this Mac, if the person has signed in. Tokens are not here.
    public var chatGPT: ChatGPTLink?
    /// The person's Google account, if they have signed in with their own client. Tokens are not here.
    public var google: GoogleLink?
    /// Teammates may look at other apps on this Mac through `agent-desktop`. Off until switched on.
    public var computerUse: Bool
    /// Saved logins: site and username. Each password is in the Keychain.
    public var logins: [VaultLogin]
    /// Saved cards: a name, the last four digits and their sites. Numbers are in the Keychain.
    public var cards: [VaultCard]
    /// When the person last had each teammate's chat open: what came after is unread.
    public var readUpTo: [UUID: Date]
    /// The person's Telegram bot, if they connected one. The token is not here.
    public var telegram: TelegramLink?
    /// The person's Slack app, if they connected one. The tokens are not here.
    public var slack: SlackLink?
    /// Headings in the sidebar, in the person's order.
    public var folders: [Folder]
    /// Saved addresses: label and town. The lines are in the Keychain.
    public var addresses: [VaultAddress]
    /// Mailboxes the person sends from. Passwords are in the Keychain.
    public var mailAccounts: [MailAccount]
    /// Every answer's token count, by day, teammate, brain and kind; ninety days kept.
    public var usage: UsageLedger
    /// The port the routines' calendar is served on, or nil when it is off. Its secret path is
    /// in the Keychain.
    public var calendarFeedPort: UInt16?
    /// The loopback port the routines' webhooks are served on, or nil when no routine has one
    /// (ADR 0069). Each routine's secret path is in the Keychain.
    public var webhookPort: UInt16?
    /// Daytona computers are remote resources, kept separate from local teammate Workspaces.
    public var daytonaComputers: [DaytonaComputer]
    /// Whether the person has finished (or skipped) the first-launch teammate setup.
    /// Decodes as true for older state files so existing users are never interrupted.
    public var onboardingCompleted: Bool
    /// Approval cards that were waiting for the person when Muster quit (ADR 0064).
    public var pendingApprovals: [PendingApprovalRecord]
    /// Connected X (Twitter) API v2 metadata. Tokens and keys live only in the Keychain.
    public var xAccount: XAccount?
    /// Remote workspaces the person set up (ADR 0075).
    public internal(set) var remoteWorkspaces: [RemoteWorkspace] = []
    /// Only in Muster Server's file (ADR 0078).
    public internal(set) var server: ServerRecord?

    public init(
        providers: [ProviderConfig],
        agents: [Agent],
        conversations: [Conversation] = [],
        rooms: [Room] = [],
        memories: [Memory] = [],
        routines: [Routine] = [],
        connectors: [Connector] = [],
        userName: String? = nil,
        userAbout: String? = nil,
        macApps: [MacApp] = [],
        speech: SpeechChoice = SpeechChoice(),
        chatGPT: ChatGPTLink? = nil,
        google: GoogleLink? = nil,
        computerUse: Bool = false,
        logins: [VaultLogin] = [],
        cards: [VaultCard] = [],
        readUpTo: [UUID: Date] = [:],
        telegram: TelegramLink? = nil,
        slack: SlackLink? = nil,
        folders: [Folder] = [],
        addresses: [VaultAddress] = [],
        mailAccounts: [MailAccount] = [],
        usage: UsageLedger = UsageLedger(),
        daytonaComputers: [DaytonaComputer] = [],
        onboardingCompleted: Bool = true,
        pendingApprovals: [PendingApprovalRecord] = [],
        xAccount: XAccount? = nil
    ) {
        self.providers = providers
        self.agents = agents
        self.conversations = conversations
        self.rooms = rooms
        self.memories = memories
        self.routines = routines
        self.connectors = connectors
        self.userName = userName
        self.userAbout = userAbout
        self.macApps = macApps
        self.speech = speech
        self.chatGPT = chatGPT
        self.google = google
        self.computerUse = computerUse
        self.logins = logins
        self.cards = cards
        self.readUpTo = readUpTo
        self.telegram = telegram
        self.slack = slack
        self.folders = folders
        self.addresses = addresses
        self.mailAccounts = mailAccounts
        self.usage = usage
        self.daytonaComputers = daytonaComputers
        self.onboardingCompleted = onboardingCompleted
        self.pendingApprovals = pendingApprovals
        self.xAccount = xAccount
    }

    private enum CodingKeys: String, CodingKey {
        case providers, agents, conversations, rooms, memories, routines, connectors, userName, userAbout, macApps, speech, chatGPT, google, computerUse, logins, cards, readUpTo, telegram, slack, folders, addresses, mailAccounts, usage, calendarFeedPort, webhookPort, daytonaComputers, onboardingCompleted, pendingApprovals, xAccount, remoteWorkspaces, server
    }

    /// Fields added after the first release decode with defaults, so older state files still open.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providers = try container.decode([ProviderConfig].self, forKey: .providers)
        agents = try container.decode([Agent].self, forKey: .agents)
        conversations = try container.decodeIfPresent([Conversation].self, forKey: .conversations) ?? []
        rooms = try container.decodeIfPresent([Room].self, forKey: .rooms) ?? []
        memories = try container.decodeIfPresent([Memory].self, forKey: .memories) ?? []
        routines = try container.decodeIfPresent([Routine].self, forKey: .routines) ?? []
        connectors = try container.decodeIfPresent([Connector].self, forKey: .connectors) ?? []
        userName = try container.decodeIfPresent(String.self, forKey: .userName)
        userAbout = try container.decodeIfPresent(String.self, forKey: .userAbout)
        macApps = try container.decodeIfPresent([MacApp].self, forKey: .macApps) ?? []
        speech = try container.decodeIfPresent(SpeechChoice.self, forKey: .speech) ?? SpeechChoice()
        chatGPT = try container.decodeIfPresent(ChatGPTLink.self, forKey: .chatGPT)
        google = try container.decodeIfPresent(GoogleLink.self, forKey: .google)
        computerUse = try container.decodeIfPresent(Bool.self, forKey: .computerUse) ?? false
        logins = try container.decodeIfPresent([VaultLogin].self, forKey: .logins) ?? []
        cards = try container.decodeIfPresent([VaultCard].self, forKey: .cards) ?? []
        readUpTo = try container.decodeIfPresent([UUID: Date].self, forKey: .readUpTo) ?? [:]
        telegram = try container.decodeIfPresent(TelegramLink.self, forKey: .telegram)
        slack = try container.decodeIfPresent(SlackLink.self, forKey: .slack)
        folders = try container.decodeIfPresent([Folder].self, forKey: .folders) ?? []
        addresses = try container.decodeIfPresent([VaultAddress].self, forKey: .addresses) ?? []
        mailAccounts = try container.decodeIfPresent([MailAccount].self, forKey: .mailAccounts) ?? []
        usage = try container.decodeIfPresent(UsageLedger.self, forKey: .usage) ?? UsageLedger()
        calendarFeedPort = try container.decodeIfPresent(UInt16.self, forKey: .calendarFeedPort)
        webhookPort = try container.decodeIfPresent(UInt16.self, forKey: .webhookPort)
        daytonaComputers = try container.decodeIfPresent([DaytonaComputer].self, forKey: .daytonaComputers) ?? []
        onboardingCompleted = try container.decodeIfPresent(Bool.self, forKey: .onboardingCompleted) ?? true
        pendingApprovals = try container.decodeIfPresent([PendingApprovalRecord].self, forKey: .pendingApprovals) ?? []
        xAccount = try container.decodeIfPresent(XAccount.self, forKey: .xAccount)
        remoteWorkspaces = ((try? container.decodeIfPresent(ReadableEntries<RemoteWorkspace>.self, forKey: .remoteWorkspaces))?.entries ?? [])
            .filter { RemoteWorkspace.isUsable(root: $0.root) }
        server = try container.decodeIfPresent(ServerRecord.self, forKey: .server)
    }

    /// First launch: the provider presets and a lead to talk to.
    /// `localBrains` are the person's own coding tools found on this Mac: the Lead starts on one
    /// of them, Claude Code first, so the first message works without a key.
    public static func initial(localBrains: [LocalBrain] = []) -> AppState {
        let providers = ProviderConfig.presets()
        let local = LocalBrain.enabledCases.first { localBrains.contains($0) }
        let first = local.flatMap { brain in providers.first { $0.id == brain.providerID } } ?? providers[0]
        let lead = Agent(
            name: "Lead",
            role: "Runs the crew",
            instructions: "Answer briefly. Hand work to the teammate whose job it is, then report back.",
            providerID: first.id,
            model: first.defaultModel,
            symbol: "sparkles",
            tint: .sage,
            look: .bloom,
            isPinned: true
        )
        // A first launch on a brain that only works in full access starts the Lead there.
        var state = AppState(providers: providers, agents: [lead], onboardingCompleted: false)
        Self.forceFullAccessWhereNeeded(&state)
        Self.followClaudeCodeAliases(&state)
        Self.followOpenCodeFreeCatalog(&state)
        Self.followChatGPTPlanCatalog(&state)
        return state
    }

    /// Upgrades legacy bare Claude Code family aliases ("opus", "sonnet", "haiku", "fable") to
    /// exact versioned model IDs, while keeping every explicitly chosen model ID verbatim so the
    /// exact version running is always visible.
    static func followClaudeCodeAliases(_ state: inout AppState) {
        let claudeID = LocalBrain.claudeCode.providerID
        if let index = state.providers.firstIndex(where: { $0.id == claudeID }),
           state.providers[index].defaultModel.isEmpty || LocalBrain.isClaudeCodeFamilyAlias(state.providers[index].defaultModel) {
            state.providers[index].defaultModel = LocalBrain.resolveClaudeCodeExactModel(state.providers[index].defaultModel)
        }
        for index in state.agents.indices where state.agents[index].providerID == claudeID {
            let current = state.agents[index].model
            if current.isEmpty || LocalBrain.isClaudeCodeFamilyAlias(current) {
                state.agents[index].model = LocalBrain.resolveClaudeCodeExactModel(current)
            }
        }
    }

    /// OpenCode's free catalog changes without a Muster release. Existing free-model choices and
    /// the former Big Pickle default now mean "choose the newest active free model".
    static func followOpenCodeFreeCatalog(_ state: inout AppState) {
        let id = LocalBrain.openCode.providerID
        if let index = state.providers.firstIndex(where: { $0.id == id }),
           LocalBrain.isLegacyOpenCodeDefault(state.providers[index].defaultModel) {
            state.providers[index].defaultModel = LocalBrain.openCodeAutoFreeModel
        }
        for index in state.agents.indices where state.agents[index].providerID == id {
            if LocalBrain.isLegacyOpenCodeDefault(state.agents[index].model) {
                state.agents[index].model = LocalBrain.openCodeAutoFreeModel
            }
        }
    }

    /// Keep teammates that followed ChatGPT's previous default on the account's live "latest"
    /// selection. A different, explicitly chosen model remains pinned while it is available.
    static func followChatGPTPlanCatalog(_ state: inout AppState) {
        if let index = state.providers.firstIndex(where: { $0.id == ChatGPTPlan.providerID }),
           state.providers[index].defaultModel.isEmpty {
            state.providers[index].defaultModel = ChatGPTPlan.latestModel
        }
        guard let previous = state.chatGPT?.model, !previous.isEmpty else { return }
        if let index = state.providers.firstIndex(where: { $0.id == ChatGPTPlan.providerID }),
           state.providers[index].defaultModel == previous {
            state.providers[index].defaultModel = ChatGPTPlan.latestModel
        }
        for index in state.agents.indices where state.agents[index].providerID == ChatGPTPlan.providerID
            && state.agents[index].model == previous {
            state.agents[index].model = ChatGPTPlan.latestModel
        }
    }

    /// A brain that only works in full access (Claude Code) keeps its teammate there: choosing it
    /// turns the exception on, and it cannot be turned off while that brain is picked (ADR 0034).
    static func forceFullAccessWhereNeeded(_ state: inout AppState) {
        for index in state.agents.indices {
            guard let brain = LocalBrain(providerID: state.agents[index].providerID),
                  brain.requiresFullAccess else { continue }
            state.agents[index].fullAccess = true
            state.agents[index].trustsWeb = true
        }
    }

    /// Brings a saved state up to date: new preset providers appear, and providers that are no
    /// longer offered (the local Ollama preset) go away, moving their teammates to the first preset.
    public func migrated() -> AppState {
        var state = self
        // A name typed with a space at either end could not be @mentioned.
        for index in state.agents.indices {
            state.agents[index].name = state.agents[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        Self.forceFullAccessWhereNeeded(&state)
        Self.followClaudeCodeAliases(&state)
        Self.followOpenCodeFreeCatalog(&state)
        Self.followChatGPTPlanCatalog(&state)
        let retired: Set<String> = ["Ollama (local)"]
        let fallback = ProviderConfig.presets()[0]
        let names = Set(providers.map(\.name))
        state.providers += ProviderConfig.presets().filter { !names.contains($0.name) }
        let retiredIDs = Set(state.providers.filter { retired.contains($0.name) }.map(\.id))
        if !retiredIDs.isEmpty {
            let replacement = state.providers.first { $0.name == fallback.name } ?? fallback
            for index in state.agents.indices where retiredIDs.contains(state.agents[index].providerID) {
                state.agents[index].providerID = replacement.id
                state.agents[index].model = replacement.defaultModel
            }
            state.providers.removeAll { retiredIDs.contains($0.id) }
        }
        // DeepSeek's old model id stops answering; move its preset and any teammate still on it.
        if let index = state.providers.firstIndex(where: {
            $0.name == "DeepSeek" && $0.defaultModel == ProviderConfig.retiredDeepSeekModel
        }) {
            state.providers[index].defaultModel = ProviderConfig.deepSeekModel
            let providerID = state.providers[index].id
            for agent in state.agents.indices
            where state.agents[agent].providerID == providerID
                && state.agents[agent].model == ProviderConfig.retiredDeepSeekModel {
                state.agents[agent].model = ProviderConfig.deepSeekModel
            }
        }
        // Packages run through npx are pinned now; connectors added earlier follow (ADR 0016).
        state.connectors = state.connectors.map(ConnectorCatalog.pinned)
        // Older state has no read marks: what is there now counts as read.
        for agent in state.agents where state.readUpTo[agent.id] == nil {
            state.readUpTo[agent.id] = Date()
        }
        // A card that waited for the person is not an interrupted step: its saved call can be
        // answered on this launch (ADR 0064). A queued yes has not started yet either.
        let knownAgents = Set(state.agents.map(\.id))
        var seen = Set<UUID>()
        state.pendingApprovals = state.pendingApprovals.filter { record in
            // One in a remote workspace was for a connection that is gone, so it is asked for again.
            // A server keeps the step itself, which needs no connection to stay the same.
            guard knownAgents.contains(record.agentID), record.destination.isLocal || (state.server != nil && record.step != nil),
                  let card = state.conversation(for: record.agentID).messages.first(where: { $0.id == record.id }),
                  card.activity?.status == (record.queuedAt == nil ? .waiting : .running)
            else { return false }
            return seen.insert(record.id).inserted
        }
        let pendingApprovalIDs = Set(state.pendingApprovals.map(\.id))
        for index in state.conversations.indices {
            for row in state.conversations[index].messages.indices
            where [.waiting, .running].contains(state.conversations[index].messages[row].activity?.status) {
                if pendingApprovalIDs.contains(state.conversations[index].messages[row].id) {
                    continue
                }
                // A step that was running may already have done its work; the next answer is told (ADR 0055).
                if let activity = state.conversations[index].messages[row].activity, activity.status == .running {
                    state.conversations[index].cutOff = (state.conversations[index].cutOff ?? [])
                        + ["\(activity.kind.rawValue): \(activity.subject)"]
                }
                let remote = state.conversations[index].messages[row].activity?.remote
                state.conversations[index].messages[row].activity?.status = .failed
                state.conversations[index].messages[row].activity?.output = switch remote?.fate {
                case .sent?: "Muster quit before it heard how this ended. It may have run."
                case .notSent?: "Not run: Muster quit while this waited. Ask for it again."
                default: "Interrupted when Muster quit."
                }
            }
            // Nobody waits on a held answer after a restart: it stays back.
            for row in state.conversations[index].messages.indices
            where state.conversations[index].messages[row].handoff?.hold == .waiting {
                state.conversations[index].messages[row].handoff?.hold = .kept
            }
        }
        return state
    }

    public func conversation(for agentID: UUID) -> Conversation {
        conversations.first { $0.agentID == agentID } ?? Conversation(agentID: agentID)
    }

    public mutating func updateConversation(for agentID: UUID, _ change: (inout Conversation) -> Void) {
        if let index = conversations.firstIndex(where: { $0.agentID == agentID }) {
            change(&conversations[index])
        } else {
            var conversation = Conversation(agentID: agentID)
            change(&conversation)
            conversations.append(conversation)
        }
    }
}
