import Foundation
import Observation

/// Everything the windows show and do. Lives in the core so tests can drive it without a UI.
@MainActor
@Observable
public final class AppModel {
    public typealias ProviderFactory = @Sendable (ProviderConfig, _ apiKey: String?) -> any ChatProvider
    /// Builds the client for one connector. Tests hand in a scripted one.
    public typealias ConnectorClientFactory = @Sendable (Connector, _ values: [String: String]) -> any MCPClientProtocol
    /// Sends one email from the person's mailbox. Tests hand in an outbox.
    public typealias MailSending = @Sendable (MailAccount, _ password: String, _ recipients: [String], _ message: String) async throws -> Void

    /// Read and written as one value, but watched in three parts: a reply streaming in changes
    /// a conversation or a room many times a second, and a view that only shows teammates or
    /// settings should not be redrawn for it. Reading `state` whole watches all three; the
    /// accessors below watch their part, and the edits a stream makes announce only theirs.
    public internal(set) var state: AppState {
        get {
            access(keyPath: \.conversationsPart)
            access(keyPath: \.roomsPart)
            access(keyPath: \.roomLinesPart)
            access(keyPath: \.restPart)
            return stored
        }
        set {
            changingAll { stored = newValue }
        }
        _modify {
            _$observationRegistrar.willSet(self, keyPath: \.conversationsPart)
            _$observationRegistrar.willSet(self, keyPath: \.roomsPart)
            _$observationRegistrar.willSet(self, keyPath: \.roomLinesPart)
            _$observationRegistrar.willSet(self, keyPath: \.restPart)
            defer {
                _$observationRegistrar.didSet(self, keyPath: \.restPart)
                _$observationRegistrar.didSet(self, keyPath: \.roomLinesPart)
                _$observationRegistrar.didSet(self, keyPath: \.roomsPart)
                _$observationRegistrar.didSet(self, keyPath: \.conversationsPart)
            }
            yield &stored
        }
    }
    @ObservationIgnored var stored: AppState
    /// Stand-ins the parts of `state` are watched by; their values mean nothing. Not `Void`: key
    /// paths to empty properties at one offset are equal, and the three parts would be one.
    @ObservationIgnored private var conversationsPart = 0
    @ObservationIgnored private var roomsPart = 0
    /// The words of lines already in a room, which a reply streaming in changes; `roomsPart` is
    /// everything else about the rooms, lines coming and going included.
    @ObservationIgnored var roomLinesPart = 0
    @ObservationIgnored private var restPart = 0

    private func changingAll(_ change: () -> Void) {
        withMutation(keyPath: \.conversationsPart) {
            withMutation(keyPath: \.roomsPart) {
                withMutation(keyPath: \.roomLinesPart) {
                    withMutation(keyPath: \.restPart, change)
                }
            }
        }
    }

    /// The conversations alone, for reading and for the edits a streaming reply makes.
    var conversations: AppState {
        get { access(keyPath: \.conversationsPart); return stored }
    }
    func changeConversations(_ change: (inout AppState) -> Void) {
        withMutation(keyPath: \.conversationsPart) { change(&stored) }
    }
    var roomsOnly: [Room] {
        access(keyPath: \.roomsPart)
        access(keyPath: \.roomLinesPart)
        return stored.rooms
    }
    func changeRooms(_ change: (inout [Room]) -> Void) {
        withMutation(keyPath: \.roomsPart) {
            withMutation(keyPath: \.roomLinesPart) { change(&stored.rooms) }
        }
    }

    /// The rooms for a list of them: names, members and lines, but not watched for a line's words
    /// changing as a reply streams in. A row that shows a line reads `room(_:)` itself.
    public var roomList: [Room] {
        access(keyPath: \.roomsPart)
        return stored.rooms
    }
    var rest: AppState {
        access(keyPath: \.restPart)
        return stored
    }
    /// What the window shows. Selecting a teammate clears the room and the other way round.
    public var selectedAgentID: UUID? {
        didSet { if selectedAgentID != nil { selectedRoomID = nil } }
    }
    public var selectedRoomID: UUID? {
        didSet { if selectedRoomID != nil { selectedAgentID = nil } }
    }
    public internal(set) var streamingAgentIDs: Set<UUID> = []
    /// Rooms with a conversation in progress, who has the floor in each, and any read-only repo
    /// inspection step currently running in a code room (keyed by room and by active line id).
    public internal(set) var roomSpeakers: [UUID: UUID] = [:]
    public internal(set) var roomActivity: [UUID: String] = [:]
    public internal(set) var roomLineActivity: [UUID: String] = [:]
    public internal(set) var roomActiveLines: [UUID: Set<UUID>] = [:]
    public internal(set) var busyRoomIDs: Set<UUID> = []
    /// Half-typed composer drafts kept per teammate or room while switching around the crew.
    public internal(set) var drafts: [UUID: String] = [:]
    /// Routine IDs paused together by "Pause All Routines", so resuming restores only those.
    public internal(set) var globallyPausedRoutineIDs: Set<UUID> = []
    /// Teammates paused until the person approves or denies something.
    /// How many cards each teammate is waiting on: several handoffs can hold at once.
    public internal(set) var waitingCounts: [UUID: Int] = [:]
    /// Set when the state file exists but cannot be read; the app then refuses to save over it.
    public private(set) var loadError: String?
    /// Set when an individual background write fails; unlike `loadError`, future saves still retry.
    public private(set) var saveError: String?
    /// Set when launch opened a backup because the file did not read; shown once.
    public var recoveryNote: String?
    /// What went wrong lately, for Help ▸ Copy Diagnostics.
    @ObservationIgnored public internal(set) var diagnostics = DiagnosticLog()
    /// Where each connector stands: idle, starting, ready, or the problem it hit.
    public internal(set) var connectorStatus: [UUID: ConnectorStatus] = [:]
    /// The tools each running connector last offered.
    public internal(set) var connectorTools: [UUID: [MCPTool]] = [:]

    @ObservationIgnored let store: StateStore
    /// Saves off the main thread, a burst of changes at a time.
    @ObservationIgnored private(set) lazy var writer = StateWriter(store: store) { [weak self] error in
        Task { @MainActor in
            self?.saveError = "Could not save: \(error.localizedDescription)"
            self?.diagnostics.record(.storage, self?.saveError ?? "", at: self?.clock() ?? .now)
        }
    }
    @ObservationIgnored let secrets: any SecretStore
    @ObservationIgnored let makeProvider: ProviderFactory
    @ObservationIgnored let sendMail: MailSending
    /// The full specs of a teammate's connector tools when they are offered compactly, for
    /// connector_tool_details and use_connector_tool during its turn.
    @ObservationIgnored var connectorDetails: [UUID: [String: ToolSpec]] = [:]
    /// Offer every tool whole, as before deferred tools; for tests about the tools themselves.
    @ObservationIgnored var offersEveryTool = false
    /// Each teammate's deferred tools for its current turn, for tool_search (ADR 0040).
    @ObservationIgnored var deferredCatalog: [UUID: [DeferredTool]] = [:]
    @ObservationIgnored let makeConnectorClient: ConnectorClientFactory
    @ObservationIgnored let oauthFetch: HTTPFetch
    /// Waits between retries; tests pass one that returns at once.
    @ObservationIgnored let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored let macAppsBridge: any MacAppsBridge
    @ObservationIgnored let voice: any VoiceSpeaker
    @ObservationIgnored let speechFetch: @Sendable (URLRequest) async throws -> Data
    @ObservationIgnored let telegramFetch: @Sendable (URLRequest) async throws -> Data
    @ObservationIgnored let slackFetch: @Sendable (URLRequest) async throws -> Data
    @ObservationIgnored let makeSocket: @Sendable () -> any ChatSocket
    @ObservationIgnored var slackRun: Task<Void, Never>?
    /// Slack messages are answered one after another, off the socket, which keeps acknowledging.
    @ObservationIgnored var slackWork: Task<Void, Never>?
    /// What the person sends the Slack app in a direct message to pair. Shown until used.
    public internal(set) var slackPairingCode: String?
    @ObservationIgnored var telegramPoll: Task<Void, Never>?
    @ObservationIgnored var telegramOffset = 0
    /// What the person sends the bot to pair their chat. Shown in Settings until it is used.
    public internal(set) var telegramPairingCode: String?
    @ObservationIgnored let audio: any AudioPlaying
    /// A stand-in for Google's APIs. Nil uses the real ones with the signed-in token.
    /// Tests hand in Google per account; the real one is built from the account's tokens.
    @ObservationIgnored let googleAPI: (@Sendable (GoogleAccount) -> any GoogleAPI)?
    @ObservationIgnored public let desktop: any DesktopReader
    /// Apps the person allowed a teammate to look at, for the rest of its current answer.
    @ObservationIgnored var lookAllowed: [UUID: Set<String>] = [:]
    /// The latest look at each app, per teammate, until a step spends it. Its refs act on it.
    @ObservationIgnored var looks: [UUID: [String: DesktopWindow]] = [:]
    @ObservationIgnored var speechTask: Task<Void, Never>?
    /// The call in progress, if any (ADR 0042).
    public internal(set) var call: Call?
    /// How loud the person is in the call, 0 to 1: apart from `call`, so only the level bars
    /// redraw a dozen times a second.
    public internal(set) var callLevel: Double = 0
    /// The words of replies still streaming, by message (`LiveText`). Not observed: each object is.
    @ObservationIgnored var liveTexts: [UUID: LiveText] = [:]

    /// A reply's words while they stream in, or nil once the conversation holds them.
    public func liveText(for messageID: UUID) -> LiveText? { liveTexts[messageID] }

    /// The latest answers laid out in time (ADR 0046).
    public internal(set) var timelines = TimelineLog()
    /// The timeline each teammate writes into while it answers; one handed work writes into its
    /// asker's.
    @ObservationIgnored var currentTimeline: [UUID: (id: UUID, depth: Int)] = [:]
    /// The answer whose timeline is open in a sheet.
    public var shownTimelineID: UUID?
    /// How a call hears the person; tests and snapshots pass their own.
    @ObservationIgnored public var makeListener: () -> CallListening = { SpeechListener() }
    @ObservationIgnored var callListener: CallListening?
    @ObservationIgnored var callTask: Task<Void, Never>?
    /// The note being spoken, so its card can show Stop.
    public internal(set) var speakingMessageID: UUID?
    /// What macOS allows for each Mac app, read again after asking.
    public internal(set) var macAppAccess: [MacApp: MacAppAccess] = [:]
    /// Messages the person wrote while a teammate was answering, for its next step.
    @ObservationIgnored var steering: [UUID: [ChatMessage]] = [:]
    @ObservationIgnored var runs: [UUID: Task<Void, Never>] = [:]
    /// Background jobs of this session (ADR 0038).
    @ObservationIgnored public private(set) lazy var jobs: JobRegistry = {
        let registry = JobRegistry(folder: { [store] agentID in
            Self.spillFolder(for: agentID, beside: store.fileURL)
        }, clock: clock)
        registry.onFinish = { [weak self] job, tail in self?.jobEnded(job, tail: tail) }
        return registry
    }()
    /// The cards whose step can be restored, by teammate (ADR 0041).
    public internal(set) var restorable: [UUID: Set<UUID>] = [:]
    /// How full each teammate's context was at its last request (ADR 0039).
    public internal(set) var contextUse: [UUID: ContextUse] = [:]
    /// The provider's own count for each teammate's last request, with Muster's estimate of it.
    @ObservationIgnored var contextAnchor: [UUID: (input: Int, estimate: Int)] = [:]
    /// A model's context window; tests and snapshots pass a small one.
    @ObservationIgnored public var contextWindow: (String) -> Int = ContextWindows.window(for:)
    /// The threshold the person last closed the warning at, per teammate.
    var contextDismissed: [UUID: Double] = [:]
    /// Jobs whose end the teammate has already read, so the harness does not tell it twice.
    @ObservationIgnored var jobEndsSeen: Set<String> = []
    /// Ends of jobs that came while their teammate was answering, for its next step.
    @ObservationIgnored var jobNotices: [UUID: [String]] = [:]
    @ObservationIgnored var roomRuns: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored let readWeb: WebReading
    @ObservationIgnored let fetchGitHubPR: GitHubPR.Fetching
    @ObservationIgnored let fetchGitHubPRStatus: GitHubPR.StatusFetching
    /// Session-only scroll place per teammate or room (message id at top, or pinned to end).
    @ObservationIgnored public var scrollPlaces: [UUID: ChatScrollPlace] = [:]
    @ObservationIgnored let clock: @Sendable () -> Date
    @ObservationIgnored var scheduler: Timer?
    /// Called when a routine's run ends, with what the teammate wrote. The app posts a notification.
    @ObservationIgnored public var onRoutineFinished: ((Routine, String) -> Void)?
    /// Called when a teammate's words @mention the person: who, where (the room, or nil for its own
    /// chat) and what it said. The app turns it into a notification when the window is not in front.
    @ObservationIgnored public var onMentioned: ((_ by: Agent, _ roomID: UUID?, _ text: String) -> Void)?
    /// Approval cards waiting for an answer, by message id (carrying owning agent so stop/delete
    /// can always deny and resume every pending continuation without leaking).
    @ObservationIgnored var approvals: [UUID: (agentID: UUID, continuation: CheckedContinuation<Bool, Never>)] = [:]
    /// One live MCP client per connector, shared by every teammate that may use it.
    @ObservationIgnored var connectorClients: [UUID: any MCPClientProtocol] = [:]
    /// Connectors currently being started, so two teammates do not spawn the same server twice.
    @ObservationIgnored var connectorStarts: Set<UUID> = []
    @ObservationIgnored var connectorProblems: [UUID: String] = [:]
    /// Bumped when a connector is stopped, so a start that finishes late cannot install itself.
    @ObservationIgnored var connectorGenerations: [UUID: Int] = [:]
    /// In-flight OAuth token refreshes, coalesced so concurrent turns share one refresh request.
    @ObservationIgnored var chatGPTRefreshTask: Task<String, Error>?
    @ObservationIgnored var connectorRefreshTasks: [UUID: Task<String?, Never>] = [:]
    @ObservationIgnored var googleRefreshTasks: [UUID: Task<String, Error>] = [:]
    /// Keychain values read once per launch: every read of a Keychain item is a security prompt
    /// on an ad-hoc build, and the chat asks for the same key on every refresh.
    /// An empty string means "we looked and it was not there".
    @ObservationIgnored var secretCache: [String: String] = [:]
    /// The launch-time Keychain read has finished. Until it does, "no key" is not a conclusion, and
    /// views wait instead of showing a notice that would have to be taken back.
    public private(set) var keysReady = false
    /// Connectors lent with / for a teammate's next answer, keyed by teammate.
    @ObservationIgnored var lentConnectors: [UUID: Set<UUID>] = [:]
    /// Routine currently executing in read-only dry-run mode for a teammate (ADR 0056).
    @ObservationIgnored var activeDryRunRoutine: [UUID: UUID] = [:]
    /// Local loopback MCP bridge exposing Muster crew tools to Claude Code / Codex / OpenCode (ADR 0057).
    @ObservationIgnored var mcpBridge: MusterMCPBridge?
    /// Bumped when a skill is installed or removed, so views listing skills read them again.
    var skillsVersion = 0
    /// Bumped when the profile photo changes, so every avatar of the person redraws.
    var photoVersion = 0

    public init(
        store: StateStore = .standard(),
        secrets: any SecretStore = KeychainSecretStore(),
        makeProvider: @escaping ProviderFactory = { config, key in
            if let brain = LocalBrain(providerID: config.id) {
                return LocalBrainProvider(
                    brain: brain,
                    directory: FileManager.default.temporaryDirectory.appendingPathComponent("Muster brains/\(brain.command)")
                )
            }
            if config.baseURL.host()?.lowercased().hasSuffix("anthropic.com") == true {
                return AnthropicProvider(baseURL: config.baseURL, apiKey: key)
            }
            return OpenAICompatibleProvider(baseURL: config.baseURL, apiKey: key)
        },
        readWeb: @escaping WebReading = WebReader.read,
        clock: @escaping @Sendable () -> Date = { .now },
        makeConnectorClient: @escaping ConnectorClientFactory = AppModel.makeConnectorClient,
        oauthFetch: @escaping HTTPFetch = OAuthSignIn.urlSession,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        macApps: any MacAppsBridge = SystemMacApps(),
        voice: any VoiceSpeaker = MacVoice(),
        speechFetch: @escaping @Sendable (URLRequest) async throws -> Data = SpeechRequest.fetch,
        telegramFetch: @escaping @Sendable (URLRequest) async throws -> Data = TelegramAPI.fetch,
        slackFetch: @escaping @Sendable (URLRequest) async throws -> Data = SlackAPI.fetch,
        makeSocket: @escaping @Sendable () -> any ChatSocket = { SystemSocket() },
        audio: any AudioPlaying = MacAudioPlayer(),
        google: (any GoogleAPI)? = nil,
        googleFor: (@Sendable (GoogleAccount) -> any GoogleAPI)? = nil,
        desktop: any DesktopReader = AgentDesktop(),
        /// On a first launch, the tools on this Mac the Lead may start on. The app passes what it
        /// finds; tests leave it empty so they behave the same on every Mac.
        firstLaunchBrains: [LocalBrain] = [],
        sendMail: @escaping MailSending = { try await SMTPSender.send(account: $0, password: $1, recipients: $2, message: $3) },
        fetchGitHubPR: @escaping GitHubPR.Fetching = GitHubPR.fetch,
        fetchGitHubPRStatus: @escaping GitHubPR.StatusFetching = GitHubPR.fetchStatus
    ) {
        self.sendMail = sendMail
        self.fetchGitHubPR = fetchGitHubPR
        self.fetchGitHubPRStatus = fetchGitHubPRStatus
        self.store = store
        self.secrets = secrets
        self.makeProvider = makeProvider
        self.readWeb = readWeb
        self.clock = clock
        self.makeConnectorClient = makeConnectorClient
        self.oauthFetch = oauthFetch
        self.pause = pause
        self.macAppsBridge = macApps
        self.voice = voice
        self.speechFetch = speechFetch
        self.telegramFetch = telegramFetch
        self.slackFetch = slackFetch
        self.makeSocket = makeSocket
        self.audio = audio
        self.googleAPI = googleFor ?? google.map { api in { @Sendable _ in api } }
        self.desktop = desktop
        do {
            stored = try store.load()?.migrated() ?? .initial(localBrains: firstLaunchBrains)
        } catch {
            // A file that does not read is set aside, never overwritten, and the newest daily
            // copy that reads opens instead, so the crew comes back and keeps saving.
            if let recovered = try? store.recover(now: clock()) {
                stored = recovered.state.migrated()
                recoveryNote = "Muster could not read its file and opened the copy from "
                    + recovered.from.formatted(date: .abbreviated, time: .omitted)
                    + ". The unreadable file is kept as \(recovered.setAside.lastPathComponent)."
            } else {
                stored = .initial()
                loadError = "Could not read \(store.fileURL.path): \(error.localizedDescription)"
            }
        }
        selectedAgentID = rest.agents.first?.id
        for app in MacApp.allCases { macAppAccess[app] = macApps.access(app) }
        // A switch only counts while macOS still allows it. A rebuilt identity, or a no in
        // System Settings, leaves the saved list behind the real answer.
        let saved = rest.macApps
        state.macApps.removeAll { macAppAccess[$0] != .allowed }
        if rest.macApps != saved { save() }
        // Long tool output is worth keeping for a week, not forever.
        ToolSpill.cleanOldFiles(in: store.fileURL.deletingLastPathComponent().appendingPathComponent("Spill"))
        // So are earlier versions of files, within their limits.
        checkpoints.prune()
        restorable = checkpoints.messageIDs()
        // The Keychain can ask macOS for a password. Read the provider keys off the main thread,
        // once, so a dialog never freezes the window while it is being built.
        preloadSecrets()
    }

    /// True only on a brand-new install with no conversation history yet.
    public var needsOnboarding: Bool {
        !rest.onboardingCompleted
            && conversations.conversations.allSatisfy(\.messages.isEmpty)
            && roomsOnly.allSatisfy(\.messages.isEmpty)
    }

    public func completeOnboarding() {
        guard !rest.onboardingCompleted else { return }
        state.onboardingCompleted = true
        save()
    }

    /// The real transport for a connector: a subprocess, or Streamable HTTP.
    public nonisolated static func makeConnectorClient(
        _ connector: Connector, values: [String: String]
    ) -> any MCPClientProtocol {
        switch connector.transport {
        case let .stdio(command, arguments):
            var environment: [String: String] = [:]
            for field in connector.fields where field.kind == .environment {
                guard let name = environmentName(field.id), let value = values[field.id] else { continue }
                environment[name] = value
            }
            return MCPClient(transport: StdioTransport(configuration: .init(
                command: command, arguments: arguments, environment: environment
            )))
        case let .http(url):
            var headers: [String: String] = [:]
            if let token = values[Connector.accessTokenValue] {
                headers["Authorization"] = "Bearer " + token
                    .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            }
            for field in connector.fields where field.kind == .header {
                guard let name = headerName(field.id), var raw = values[field.id] else { continue }
                // A value with a line break would end the header and let a token inject another.
                raw = raw.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
                let alreadyHasScheme = raw.lowercased().hasPrefix("bearer ")
                headers[name] = field.bearer && !alreadyHasScheme ? "Bearer \(raw)" : raw
            }
            return MCPClient(transport: HTTPTransport(url: url, headers: headers))
        }
    }

    /// An HTTP field name made of the characters the spec allows.
    nonisolated static func headerName(_ name: String) -> String? {
        ConnectorTools.isValidHeaderName(name) ? name : nil
    }

    /// A POSIX environment variable name.
    nonisolated static func environmentName(_ name: String) -> String? {
        ConnectorTools.isValidEnvironmentName(name) ? name : nil
    }

    /// The preview waiting for the person's yes, shown as a sheet.
    public var pendingCrew: CrewPreview?

    /// The room each teammate is working for, while work it took on there runs in its chat.
    @ObservationIgnored var workingFor: [UUID: UUID] = [:]

    /// The ChatGPT-plan client reads a Keychain token and refreshes it when it is about to expire.
    /// What each provider said it offers; dynamic catalogs refresh as the model picker opens.
    public internal(set) var offeredModels: [UUID: [String]] = [:]
    @ObservationIgnored var offeredModelsFetchedAt: [UUID: Date] = [:]
    /// OpenCode can retain a stale free-model catalog after retiring an ID; remember its explicit
    /// deprecation notices so Auto Free skips it on later turns and app launches.
    @ObservationIgnored var retiredOpenCodeFreeModels = Set(UserDefaults.standard.stringArray(forKey: "retiredOpenCodeFreeModels") ?? [])

    /// The note a teammate reads on a beat, while one runs.
    @ObservationIgnored var beating: [UUID: String] = [:]

    @ObservationIgnored var skillCache: (version: Int, skills: [Skill])?

    /// The card a turn's plan lives in, so updates replace the list in place instead of stacking
    /// cards. Cleared when the next answer starts: a new job gets a new plan.
    @ObservationIgnored var activePlanCards: [UUID: UUID] = [:]
    /// Prevents two panel/chat entry points from provisioning the same teammate at once.
    @ObservationIgnored var daytonaSetupsInFlight = Set<UUID>()
    /// Daytona returns short-lived sandbox tokens at create time; keep them only in memory.
    @ObservationIgnored var daytonaAccessTokens: [String: DaytonaAccessToken] = [:]

    @ObservationIgnored var calendarFeed: CalendarFeedServer?
    /// The address Calendar subscribes to, while the feed is served.
    public internal(set) var calendarFeedURL: URL?
    /// Why the feed is on but not served, in a few words.
    public internal(set) var calendarFeedProblem: String?

    // MARK: Lookup

    /// The latest plan usage a brain on the person's own sign-in reported, by provider.
    /// Each plan's windows as its last answer reported them. Kept across launches in the defaults:
    /// a figure for the person's eyes, not part of the crew's state.
    public internal(set) var planUsage: [UUID: PlanUsage] = AppModel.savedPlanUsage() {
        didSet {
            if let data = try? JSONEncoder().encode(planUsage) { UserDefaults.standard.set(data, forKey: Self.planUsageKey) }
        }
    }
    nonisolated static let planUsageKey = "planUsage"

    nonisolated static func savedPlanUsage() -> [UUID: PlanUsage] {
        guard let data = UserDefaults.standard.data(forKey: planUsageKey) else { return [:] }
        return (try? JSONDecoder().decode([UUID: PlanUsage].self, from: data)) ?? [:]
    }
    /// What is left on each provider account that publishes it (ADR 0043).
    public private(set) var balances: [UUID: ProviderBalance] = [:]

    /// Replies whose model is reasoning before its first word, and since when. Cleared at the
    /// first word; the chat shows "Thinking" instead of silence meanwhile.
    public internal(set) var thinking: [UUID: Date] = [:]

    public var agents: [Agent] { rest.agents }
    public var providers: [ProviderConfig] { rest.providers }

    public func agent(_ id: UUID?) -> Agent? {
        rest.agents.first { $0.id == id }
    }

    public func provider(_ id: UUID) -> ProviderConfig? {
        rest.providers.first { $0.id == id }
    }

    /// A routine by id, read without watching the conversations: for a chat row that marks a run.
    public func routine(_ id: UUID?) -> Routine? {
        rest.routines.first { $0.id == id }
    }

    // Settings read these rather than `state`, which would redraw them with every reply anywhere.

    /// The voice the crew speaks with.
    public var speechChoice: SpeechChoice { rest.speech }
    /// The ChatGPT account signed in, if any.
    public var chatGPTLink: ChatGPTLink? { rest.chatGPT }
    /// The Google app the person set up, if any.
    public var googleLink: GoogleLink? { rest.google }
    /// The name the person typed, if they did; `userName` falls back to the Mac's.
    public var storedUserName: String? { rest.userName }
    /// Messages in every chat and room: changes as messages come, not as their words stream.
    public var messageCount: Int {
        conversations.conversations.reduce(0) { $0 + $1.messages.count } + roomsOnly.reduce(0) { $0 + $1.messages.count }
    }

    public func messages(for agentID: UUID) -> [ChatMessage] {
        conversations.conversation(for: agentID).messages
    }

    public func isStreaming(_ agentID: UUID) -> Bool {
        streamingAgentIDs.contains(agentID)
    }

    /// Resolves when the agent's current reply has finished (or at once if there is none).
    public func waitForReply(_ agentID: UUID) async {
        await runs[agentID]?.value
    }

    // MARK: Agents

    @discardableResult
    public func addAgent() -> Agent {
        let provider = rest.providers[0]
        let agent = Agent(
            name: "New teammate",
            providerID: provider.id,
            model: provider.defaultModel,
            tint: Agent.nextTint(after: rest.agents)
        )
        state.agents.append(agent)
        selectedAgentID = agent.id
        save()
        return agent
    }

    /// A teammate from a template, on the first brain that has a key, with the template's
    /// connectors switched on where the crew already has them.
    @discardableResult
    public func addAgent(from template: TeammateTemplate) -> Agent {
        let provider = rest.providers.first { !apiKey(for: $0.id).isEmpty } ?? rest.providers[0]
        let connectors = template.connectors.compactMap { id in
            rest.connectors.first { $0.templateID == id }.map { AgentConnector(connectorID: $0.id) }
        }
        let agent = Agent(
            name: template.name, role: template.role, instructions: template.instructions,
            providerID: provider.id, model: provider.defaultModel,
            tint: template.tint, look: template.look, connectors: connectors
        )
        state.agents.append(agent)
        state.routines += template.routines.map {
            Routine(
                agentID: agent.id, title: $0.title, instructions: $0.instructions, schedule: $0.schedule,
                enabled: false, nextRun: $0.schedule.next(after: clock()),
                dryRun: Routine.looksLikeItActs($0.instructions)
            )
        }
        selectedAgentID = agent.id
        save()
        return agent
    }

    /// What a template brings, given to a teammate the person already has: its instructions as a
    /// titled block after the teammate's own, its connectors switched on where the crew has them,
    /// and its routines, paused. Name, look, brain and memory stay. Teaching the same one twice
    /// adds nothing the second time.
    public struct Taught: Equatable, Sendable {
        public var instructions = false
        public var connectors = 0
        public var routines = 0
        public var isEmpty: Bool { !instructions && connectors == 0 && routines == 0 }
    }

    @discardableResult
    public func teach(_ template: TeammateTemplate, to agentID: UUID) -> Taught {
        guard let index = rest.agents.firstIndex(where: { $0.id == agentID }) else { return Taught() }
        var taught = Taught()
        var agent = rest.agents[index]
        if !agent.instructions.contains(template.instructions) {
            let block = "As \(template.name) (\(template.role.lowercased())):\n\(template.instructions)"
            agent.instructions = agent.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? block : agent.instructions + "\n\n" + block
            taught.instructions = true
        }
        for id in template.connectors {
            guard let connector = rest.connectors.first(where: { $0.templateID == id }),
                  !agent.connectors.contains(where: { $0.connectorID == connector.id }) else { continue }
            agent.connectors.append(AgentConnector(connectorID: connector.id))
            taught.connectors += 1
        }
        state.agents[index] = agent
        let titles = Set(rest.routines.filter { $0.agentID == agentID }.map(\.title))
        for routine in template.routines where !titles.contains(routine.title) {
            state.routines.append(Routine(
                agentID: agentID, title: routine.title, instructions: routine.instructions, schedule: routine.schedule,
                enabled: false, nextRun: routine.schedule.next(after: clock()),
                dryRun: Routine.looksLikeItActs(routine.instructions)
            ))
            taught.routines += 1
        }
        save()
        return taught
    }

    public func updateAgent(_ agent: Agent) {
        guard let index = rest.agents.firstIndex(where: { $0.id == agent.id }) else { return }
        let before = rest.agents[index]
        let wasLocked = LocalBrain(providerID: before.providerID)?.requiresFullAccess == true
        let wasBeating = before.heartbeat != nil
        state.agents[index] = agent
        if before.providerID != agent.providerID || before.model != agent.model {
            contextAnchor[agent.id] = nil
        }
        // Switched on now: the first beat comes a rhythm from now.
        if !wasBeating, agent.heartbeat != nil { state.agents[index].heartbeat?.lastBeat = clock() }
        // The name is what @mentions match: no stray space at either end.
        state.agents[index].name = agent.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let brain = LocalBrain(providerID: state.agents[index].providerID), brain.requiresFullAccess {
            // A brain that only works in full access cannot be saved without it (ADR 0034).
            state.agents[index].fullAccess = true
            state.agents[index].trustsWeb = true
        } else if wasLocked {
            // Leaving Claude Code drops the full access it required; the person can turn it on again.
            state.agents[index].fullAccess = false
            state.agents[index].trustsWeb = false
        }
        save()
    }

    /// A copy with the same job, brain, skills and connectors, a fresh color, no conversation,
    /// no memories and no routines. It sits right after the original, in the same folder.
    @discardableResult
    public func duplicateAgent(_ id: UUID) -> Agent? {
        guard let index = rest.agents.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = rest.agents[index]
        copy.id = UUID()
        copy.name += " copy"
        copy.tint = Agent.nextTint(after: rest.agents)
        copy.look = Look(matching: copy.tint)
        state.agents.insert(copy, at: index + 1)
        if let folder = rest.folders.firstIndex(where: { $0.memberIDs.contains(id) }),
           let at = rest.folders[folder].memberIDs.firstIndex(of: id) {
            state.folders[folder].memberIDs.insert(copy.id, at: at + 1)
        }
        selectedAgentID = copy.id
        save()
        return copy
    }

    public func deleteAgent(_ id: UUID) {
        stop(id)
        waitingCounts[id] = nil
        state.agents.removeAll { $0.id == id }
        state.conversations.removeAll { $0.agentID == id }
        for index in roomsOnly.indices {
            state.rooms[index].memberIDs.removeAll { $0 == id }
        }
        state.memories.removeAll { $0.ownerID == id }
        state.routines.removeAll { $0.agentID == id }
        unfile(id)
        checkpoints.forget(id)
        if call?.agentID == id { endCall() }
        restorable[id] = nil
        if selectedAgentID == id { selectedAgentID = rest.agents.first?.id }
        save()
    }

    public func clearConversation(_ agentID: UUID) {
        stop(agentID)
        state.updateConversation(for: agentID) {
            $0.messages.removeAll()
            $0.loadedTools = nil
        }
        resetContext(agentID)
        save()
    }

    // MARK: Providers

    public func updateProvider(_ provider: ProviderConfig) {
        guard let index = rest.providers.firstIndex(where: { $0.id == provider.id }) else { return }
        state.providers[index] = provider
        save()
    }

    public func apiKey(for providerID: UUID) -> String {
        // Reading `keysReady` here lets a view that shows a key's state refresh when the preload
        // lands, instead of staying on "no key" until something else changes.
        _ = keysReady
        guard let cached = secretCache[providerID.uuidString] else { return "" }
        return cached
    }

    /// The Keychain, read at most once per key per launch. Used for connector and sign-in values,
    /// where a read belongs to an action the person started. Provider keys are preloaded instead,
    /// so a view never blocks on a password dialog while it is being built.
    func cachedSecret(_ key: String) -> String? {
        if let cached = secretCache[key] { return cached.isEmpty ? nil : cached }
        let value = secrets.secret(for: key)
        secretCache[key] = value ?? ""
        return value
    }

    /// Every provider key is read off the main thread, once. If macOS asks for the person's
    /// password, the prompt waits without freezing the window; until it is answered, `needsKey`
    /// says nothing either way rather than claiming a key is missing.
    private func preloadSecrets() {
        let keys = rest.providers.map { $0.id.uuidString } + [ElevenLabs.secretKey, DaytonaClient.apiKeyName]
        guard !keys.isEmpty else {
            keysReady = true
            return
        }
        if secrets.answersAtOnce {
            for key in keys { secretCache[key] = secrets.secret(for: key) ?? "" }
            keysReady = true
            return
        }
        let secrets = self.secrets
        Task.detached { [weak self] in
            var values: [String: String] = [:]
            for key in keys { values[key] = secrets.secret(for: key) ?? "" }
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (key, value) in values where self.secretCache[key] == nil {
                    self.secretCache[key] = value
                }
                self.keysReady = true
            }
        }
    }

    /// Waits for the launch-time Keychain read before a turn starts. If a dialog is waiting for the
    /// person, the turn waits with it (the window stays live) instead of reading the Keychain on the
    /// main thread and freezing the app until the dialog is answered.
    func waitForKeys() async {
        while !keysReady {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    func rememberSecret(_ value: String?, for key: String) throws {
        try secrets.setSecret(value, for: key)
        secretCache[key] = value ?? ""
    }

    /// True when the teammate's provider wants a key and none is saved.
    public func needsKey(_ agent: Agent) -> Bool {
        guard keysReady, let config = provider(agent.providerID), config.requiresKey else { return false }
        return apiKey(for: config.id).isEmpty
    }

    /// True when this provider wants a key and none is saved.
    func needsKey(on config: ProviderConfig) -> Bool {
        keysReady && config.requiresKey && apiKey(for: config.id).isEmpty
    }

    /// Sends a one-word request with the provider's default model. Returns nil when it answered,
    /// or what went wrong. When that model is gone from the provider's list (names rotate), the
    /// provider moves to the closest one it still offers, with its teammates, and tries again.
    public func checkConnection(_ providerID: UUID) async -> String? {
        guard let config = provider(providerID) else { return "Unknown provider." }
        await waitForKeys()
        let client = client(for: config)
        if config.id == LocalBrain.openCode.providerID, config.defaultModel == LocalBrain.openCodeAutoFreeModel {
            let currentFree = (try? await client.models())?.filter { !retiredOpenCodeFreeModels.contains($0) } ?? []
            guard let latest = currentFree.first else {
                return "OpenCode did not list an active free model. Sign in to OpenCode and try again."
            }
            return await ping(client, model: latest)
        }
        let problem = await ping(client, model: config.defaultModel)
        guard problem != nil,
              let offered = try? await client.models(), !offered.isEmpty,
              !offered.contains(config.defaultModel), !offered.contains("models/\(config.defaultModel)"),
              let replacement = ModelChoice.pick(from: offered, hint: config.modelHint)
        else { return problem }
        var moved = config
        moved.defaultModel = replacement
        updateProvider(moved)
        for agent in rest.agents where agent.providerID == config.id && agent.model == config.defaultModel {
            var changed = agent
            changed.model = replacement
            updateAgent(changed)
        }
        return await ping(client, model: replacement)
    }

    private func ping(_ client: any ChatProvider, model: String) async -> String? {
        do {
            var answered = false
            for try await event in client.stream(
                model: model,
                turns: [ChatTurn(role: .user, content: "Reply with the single word OK.")]
            ) {
                if case .text = event { answered = true }
            }
            return answered ? nil : "Connected, but the model sent nothing back."
        } catch {
            return error.localizedDescription
        }
    }

    public func setAPIKey(_ key: String, for providerID: UUID) throws {
        let cleaned = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try rememberSecret(cleaned.isEmpty ? nil : cleaned, for: providerID.uuidString)
        // Clear any cached model list so the picker detects models for the updated key immediately.
        offeredModels[providerID] = nil
        offeredModelsFetchedAt[providerID] = nil
    }

    // MARK: Chat

    /// How many teammates deep a handoff may go: you → Lead → Fleet → Markets, and no further.
    public static let maxHandoffDepth = 2
    /// Normal model-call budget per answer. One same-sized continuation follows automatically if
    /// the teammate is still using tools; `maximumRounds(for:)` is the hard cap.
    public static let chatRounds = 8
    public static let projectRounds = 24
    /// One additional budget continues a tool-using turn before asking the person again.
    static let automaticContinuationCount = 1
    static func maximumRounds(for budget: Int) -> Int { budget * (1 + automaticContinuationCount) }
    /// How many steps are left when the harness starts asking the model to wrap up.
    static let wrapUpRounds = 2

    public func send(_ text: String, to agentID: UUID, references: [Reference] = [], replyingTo: UUID? = nil) {
        send(text, to: agentID, references: references, replyingTo: replyingTo, spoken: false, settleCards: true)
    }

    /// `spoken`: said in a call, so the teammate is told to answer for the ear (ADR 0042).
    func send(_ text: String, to agentID: UUID, references: [Reference], replyingTo: UUID?, spoken: Bool, settleCards: Bool = true) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = references.filter { if case .file = $0 { true } else { false } }
        // A picture on its own is a message too.
        guard !text.isEmpty || !files.isEmpty, agent(agentID) != nil else { return }

        if settleCards && !text.isEmpty {
            settleOpenChoicesForTypedReply(text, in: agentID)
            settleOpenShipPRsForTypedReply(text, in: agentID)
        }

        var context = context(for: references, from: agentID)
        if spoken { context = [context, Call.note].compactMap { $0 }.joined(separator: "\n\n") }
        var message = ChatMessage(role: .user, content: text, createdAt: clock(), context: context)
        message.attachments = files.isEmpty ? nil : files
        message.replyTo = replyingTo.flatMap { id in self.message(id, in: agentID) }.map { quote($0, speaker: agentID) }
        state.updateConversation(for: agentID) { $0.messages.append(message) }
        let lent = references.compactMap { if case let .connector(id) = $0 { id } else { nil } }
        // Mid-answer, the message joins the teammate's next step instead of waiting for the end.
        if isStreaming(agentID) {
            steering[agentID, default: []].append(message)
            if !lent.isEmpty { lentConnectors[agentID, default: []].formUnion(lent) }
            save()
            return
        }
        lentConnectors[agentID] = lent.isEmpty ? nil : Set(lent)
        streamingAgentIDs.insert(agentID)
        runs[agentID] = Task { [weak self] in
            // Answer again if something arrived after the last step could take it in.
            repeat {
                _ = await self?.respond(agentID, depth: 0)
            } while !Task.isCancelled && !(self?.steering[agentID]?.isEmpty ?? true)
            self?.finish(agentID)
        }
    }

    /// Waits before trying a passing failure again: a second, then three.
    static let retryDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// A conversation cut down to fit after the provider said it was too long: the instructions, a
    /// digest of what was dropped, and the newer half with long tool output shortened.
    static func compacted(_ turns: [ChatTurn]) -> [ChatTurn] {
        Compaction.compact(turns)
    }

    /// Whether a `run_command` call ran the project's own check, so the verification nudge can rest.
    static func runsCheck(_ call: ToolCall, check: String) -> Bool {
        struct Arguments: Decodable { let command: String? }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)),
              let command = arguments.command else { return false }
        // `./scripts/test.sh` also counts when it is run as `sh scripts/test.sh` or with a path.
        let name = check.hasPrefix("./") ? String(check.dropFirst(2)) : check
        return command.contains(name)
    }

    public func stop(_ agentID: UUID) {
        steering[agentID] = nil
        runs[agentID]?.cancel()
        denyPendingApprovals(for: agentID)
        stopSpeaking()
        // Stopping a teammate stops its work, background jobs included.
        jobs.stopAll(for: agentID, by: "Stopped by you")
    }

    func denyPendingApprovals(for agentID: UUID) {
        let pending = approvals.compactMap { $0.value.agentID == agentID ? $0.key : nil }
        for cardID in pending { resolveApproval(cardID, approve: false) }
    }

    // MARK: Balances

    /// Asks each provider that publishes a balance, with the person's key, what is left. A provider
    /// that does not answer, or answers in another shape, keeps its last figure.
    public func refreshBalances() async {
        await waitForKeys()
        for provider in rest.providers {
            guard let request = BalanceCheck.request(for: provider, key: apiKey(for: provider.id)) else { continue }
            guard let (data, response) = try? await oauthFetch(request), (200..<300).contains(response.statusCode),
                  let balance = BalanceCheck.parse(
                      data, brand: provider.brand,
                      currency: provider.baseURL.host()?.hasSuffix(".cn") == true ? "CNY" : "USD", at: clock()
                  ) else { continue }
            balances[provider.id] = balance
        }
    }

    // MARK: Usage

    public var usage: UsageLedger { rest.usage }

    /// Adds one answer's count to the ledger. Saved with the next save, which every answer makes.
    func recordUsage(_ count: TokenUsage, makeup: PromptMakeup, agentID: UUID, providerID: UUID, model: String, kind: UsageKind) {
        state.usage.add(count, makeup: makeup, agentID: agentID, providerID: providerID, model: model, kind: kind, at: clock())
        state.usage.prune(keepingDays: 90, now: clock())
    }

    // MARK: Diagnostics

    /// What a bug report needs: versions, what is set up by name and state, and the latest
    /// problems. No keys, tokens, addresses or conversations.
    public func diagnosticsReport(appVersion: String) -> String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "Muster \(appVersion) · macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
            "",
            "Teammates:",
        ]
        for agent in rest.agents {
            let provider = provider(agent.providerID)?.name ?? "missing provider"
            let key = needsKey(agent) ? ", no key" : ""
            lines.append("- \(agent.name): \(provider) · \(agent.model)\(key)")
        }
        lines += ["", "Connectors:"]
        for connector in rest.connectors {
            let status = connectorProblems[connector.id].map { "problem: \($0)" } ?? (connector.enabled ? "on" : "off")
            lines.append("- \(connector.name): \(status)")
        }
        if rest.connectors.isEmpty { lines.append("- none") }
        lines += ["", "Rooms: \(roomsOnly.count) · Mail accounts: \(rest.mailAccounts.count) · Google: \(rest.google?.isSignedIn == true ? "signed in" : "off")"]
        lines += ["", "Recent problems:"]
        let format = ISO8601DateFormatter()
        for entry in diagnostics.entries.suffix(50) {
            lines.append("\(format.string(from: entry.date)) [\(entry.area.rawValue)] \(redactedSecrets(entry.message))")
        }
        if diagnostics.entries.isEmpty { lines.append("- none") }
        return lines.joined(separator: "\n")
    }

    /// Strips any cached Keychain secrets (provider keys, Daytona key, tokens, passwords) and
    /// common bearer/API key shapes from diagnostic text before it leaves the app.
    func redactedSecrets(_ text: String) -> String {
        var cleaned = text
        var secretValues: [String] = []
        for raw in secretCache.values where raw.count >= 6 {
            secretValues.append(raw)
            // JSON-stored token bundles (ChatGPT, Google, OAuth) hold nested secrets.
            if raw.first == "{", let data = raw.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in ["accessToken", "refreshToken", "idToken", "clientSecret", "access_token", "refresh_token"] {
                    if let nested = json[key] as? String, nested.count >= 6 { secretValues.append(nested) }
                }
            }
        }
        for secret in Set(secretValues).sorted(by: { $0.count > $1.count }) {
            cleaned = cleaned.replacingOccurrences(of: secret, with: "[redacted]")
        }
        for pattern in [
            #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
            #"\b(sk|sk-ant|sk-proj|sk-or|xai|gsk|ghp|gho|dtn)_[A-Za-z0-9_-]{8,}\b"#,
            #"\bsk-[A-Za-z0-9_-]{12,}\b"#,
        ] {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
        return cleaned
    }

    // MARK: Workspace tools and approvals

    /// The teammate's project folder when it has one, otherwise its own folder.
    public func workspace(for agentID: UUID) -> Workspace {
        if let project = agent(agentID)?.projectURL { return Workspace(root: project) }
        return Workspace(root: Workspace.folder(for: agentID, under: store.fileURL.deletingLastPathComponent()))
    }

    /// The branch and changed files of each teammate's project, when it is a git repository.
    public internal(set) var gitStatuses: [UUID: Git.Status] = [:]

    // MARK: Pictures

    /// How many of the latest turns with pictures show them; older ones are named only, so a
    /// long chat full of screenshots does not resend every one each time.
    public static let shownPictureTurns = 3

    /// Pictures become images for a brain that sees them, or a line saying they are there for
    /// one that does not (or that is past the latest few).
    func showPictures(in turns: inout [ChatTurn], to config: ProviderConfig) {
        var shown = 0
        for index in turns.indices.reversed() where !turns[index].pictures.isEmpty {
            let show = config.seesPictures && shown < Self.shownPictureTurns
            if show { shown += 1 }
            var notes: [String] = []
            for picture in turns[index].pictures {
                let name = { if case let .file(_, path) = picture { (path as NSString).lastPathComponent } else { "picture" } }()
                if show, let url = fileURL(for: picture), let image = PictureData.prepare(url) {
                    turns[index].images.append(image)
                    notes.append("[Picture attached: \(name)]")
                } else if config.seesPictures {
                    notes.append("[An earlier picture, \(name), is no longer shown. Ask \(userName) to send it again if you need it.]")
                } else {
                    notes.append("[\(userName) attached a picture, \(name). This brain cannot see pictures; if what it shows matters, ask \(userName) to describe it.]")
                }
            }
            let text = turns[index].content ?? ""
            turns[index].content = ([text] + notes).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    // MARK: Backup brain

    /// The backup a teammate may answer with now: set, different from its own, and usable.
    func backupBrain(for agent: Agent) -> (config: ProviderConfig, model: String)? {
        guard let id = agent.backupProviderID, let config = provider(id) else { return nil }
        let model = (agent.backupModel ?? "").isEmpty ? config.defaultModel : agent.backupModel!
        guard id != agent.providerID || model != agent.model else { return nil }
        if config.requiresKey, apiKey(for: id).isEmpty { return nil }
        if id == ChatGPTPlan.providerID, rest.chatGPT?.isSignedIn != true { return nil }
        return (config, model)
    }

    // MARK: Pinned and hidden

    /// Pinning shows a teammate again if it was hidden; hiding unpins it.
    public func setPinned(_ pinned: Bool, _ agentID: UUID) {
        guard let index = rest.agents.firstIndex(where: { $0.id == agentID }) else { return }
        state.agents[index].isPinned = pinned
        if pinned { state.agents[index].isHidden = false }
        save()
    }

    public func setHidden(_ hidden: Bool, _ agentID: UUID) {
        guard let index = rest.agents.firstIndex(where: { $0.id == agentID }) else { return }
        state.agents[index].isHidden = hidden
        if hidden { state.agents[index].isPinned = false }
        save()
    }

    // MARK: Unread

    /// Replies that arrived since the person last had this chat open. Steps and the person's own
    /// messages do not count; a chat never opened counts from when Muster first saw it.
    public func unreadCount(_ agentID: UUID) -> Int {
        guard selectedAgentID != agentID else { return 0 }
        let mark = rest.readUpTo[agentID] ?? .distantFuture
        return messages(for: agentID).filter {
            $0.createdAt > mark && $0.role == .assistant && !$0.isError
                && $0.activity == nil && $0.handoff == nil && !$0.isBlank
        }.count
    }

    /// The first reply that arrived since the person last had this chat open, where the chat's
    /// "New" line goes; nil when there is none, or the chat was never opened.
    public func firstUnread(in agentID: UUID) -> UUID? {
        guard let mark = rest.readUpTo[agentID] else { return nil }
        return messages(for: agentID).first {
            $0.createdAt > mark && $0.role == .assistant && !$0.isError && !$0.isBlank
        }?.id
    }

    /// The person has this chat open: everything in it is read.
    public func markRead(_ agentID: UUID) {
        let last = messages(for: agentID).last?.createdAt ?? clock()
        guard (rest.readUpTo[agentID] ?? .distantPast) < last else { return }
        state.readUpTo[agentID] = max(last, clock())
        save()
    }

    // MARK: Reactions and replies

    /// The person's emoji on a message in a chat or a room: added, or taken back if it was there.
    public func react(_ emoji: String, to messageID: UUID) {
        guard Reaction.isEmoji(emoji) else { return }
        for index in conversations.conversations.indices {
            if let row = conversations.conversations[index].messages.firstIndex(where: { $0.id == messageID }) {
                state.conversations[index].messages[row].toggleReaction(emoji)
                save()
                return
            }
        }
        for index in roomsOnly.indices {
            if let row = roomsOnly[index].messages.firstIndex(where: { $0.id == messageID }) {
                state.rooms[index].messages[row].toggleReaction(emoji)
                save()
                return
            }
        }
    }

    /// A message as a reply shows it. `speaker` is the teammate of a one-to-one chat, whose
    /// replies carry no author of their own.
    public func quote(_ message: ChatMessage, speaker: UUID?) -> Quote {
        let author: String = if message.role == .user, message.author == nil {
            "you"
        } else {
            agent(message.author ?? speaker)?.name ?? "a teammate"
        }
        var text = message.content
        if text.isEmpty {
            text = message.voiceNote?.text
                ?? message.document?.title
                ?? message.table?.title
                ?? message.choice?.question
                ?? message.plan.map { "plan: \($0.summary)" }
                ?? ""
        }
        return Quote(messageID: message.id, author: author, text: text)
    }

    static let reactTool = ToolSpec(
        name: "react",
        description: "Leave one emoji on the person's latest message, the way a colleague would when it earns one: thanks, good news, a decision, a joke, something done. It can go with your answer, or stand alone when no answer is needed; it never replaces one that is. Not on every message.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "emoji": .object(["type": .string("string"), "description": .string("A single emoji, like 👍.")]),
            ]),
            "required": .array([.string("emoji")]),
        ])
    )

    // MARK: Cards and approvals

    func requestApproval(for cardID: UUID, agentID: UUID) async -> Bool {
        waitingCounts[agentID, default: 0] += 1
        let timeline = currentTimeline[agentID]
        let waiting = timeline.map {
            timelines.open(.waiting, in: $0.id, agentID: agentID, depth: $0.depth, title: "Your OK", at: clock())
        }
        defer {
            if let timeline, let waiting { timelines.close(waiting, in: timeline.id, at: clock()) }
            let remaining = (waitingCounts[agentID] ?? 0) - 1
            waitingCounts[agentID] = remaining > 0 ? remaining : nil
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    approvals[cardID] = (agentID, continuation)
                }
            }
        } onCancel: {
            // Stopping the teammate answers no.
            Task { @MainActor [weak self] in self?.resolveApproval(cardID, approve: false) }
        }
    }

    /// What a teammate hears when the person says no to a step.
    var saidNo: String {
        "\(userName) said no. Do not try the same thing again; continue another way or ask them."
    }

    /// A step's end on its card: how it went and what it gave back.
    func settle(_ cardID: UUID, of agentID: UUID, _ status: Activity.Status, output: String?) {
        updateMessage(cardID, in: agentID) {
            $0.activity?.status = status
            $0.activity?.output = output
        }
    }

    /// A step's card that runs without asking.
    @discardableResult
    func addCard(_ activity: Activity, to agentID: UUID) -> ChatMessage {
        let card = ChatMessage(role: .assistant, content: "", activity: activity)
        append(card, to: agentID)
        return card
    }

    /// Shows a step's card in the teammate's chat. A step that asks waits on its card for the
    /// person's OK, saved first so the card outlives a quit; nil means they said no, and the card
    /// says so.
    func showCard(_ activity: Activity, to agentID: UUID, asking: Bool) async -> ChatMessage? {
        var activity = activity
        activity.status = asking ? .waiting : .running
        if asking { activity.asked = true }
        let card = addCard(activity, to: agentID)
        guard asking else { return card }
        save()
        guard await requestApproval(for: card.id, agentID: agentID) else {
            updateMessage(card.id, in: agentID) { $0.activity?.status = .denied }
            return nil
        }
        return card
    }

    /// The person answers an approval card. Unknown or already answered cards are ignored.
    public func resolveApproval(_ messageID: UUID, approve: Bool) {
        guard let waiter = approvals.removeValue(forKey: messageID) else { return }
        for index in conversations.conversations.indices {
            if let row = conversations.conversations[index].messages.firstIndex(where: { $0.id == messageID }) {
                state.conversations[index].messages[row].activity?.status = approve ? .running : .denied
            }
        }
        waiter.continuation.resume(returning: approve)
    }

    public func isWaitingForApproval(_ agentID: UUID) -> Bool {
        (waitingCounts[agentID] ?? 0) > 0
    }

    /// The step a teammate is waiting on the person for, newest first: what it is and why, so it
    /// can be answered from outside its chat.
    public func pendingApproval(of agentID: UUID) -> (id: UUID, activity: Activity)? {
        guard let message = messages(for: agentID).last(where: { $0.activity?.status == .waiting && approvals[$0.id] != nil }),
              let activity = message.activity else { return nil }
        return (message.id, activity)
    }

    /// What the teammate writing this reply is doing right now, for the live line under it: the
    /// step that runs, or, once one has come back, that it is putting the answer together.
    public func nowDoing(forReply messageID: UUID) -> String? {
        guard let messages = conversations.conversations.first(where: { $0.messages.contains { $0.id == messageID } })?.messages else { return nil }
        let start = (messages.lastIndex { $0.role == .user }).map { $0 + 1 } ?? 0
        let answer = messages[start...]
        // A background job runs beside the answer, not as its step.
        if let step = answer.last(where: {
            ($0.activity?.status == .running && $0.activity?.jobID == nil) || $0.activity?.status == .waiting
        })?.activity {
            return step.status == .waiting ? "Waiting for your OK" : step.present
        }
        return answer.contains { $0.activity?.status == .done } ? "Putting it together" : nil
    }

    func usePlan(_ call: ToolCall, as agent: Agent) -> String {
        do {
            let plan = try Plan.decode(from: call.arguments)
            if let cardID = activePlanCards[agent.id] {
                updateMessage(cardID, in: agent.id) { $0.plan = plan }
            } else {
                let card = ChatMessage(role: .assistant, content: "", plan: plan)
                append(card, to: agent.id)
                activePlanCards[agent.id] = card.id
            }
            save()
            return "Updated plan: \(plan.summary)."
        } catch {
            return "Error: \(error.localizedDescription)."
        }
    }

    // MARK: Conversation edits

    /// Tells the app when a teammate @mentions the person, so it can say so outside the window.
    func noticeMention(_ text: String, by agent: Agent, roomID: UUID?) {
        guard !text.isEmpty, PersonMention.found(in: text, name: userName) else { return }
        onMentioned?(agent, roomID, text)
    }

    /// The time and what happened elsewhere change with every message, so they go just before
    /// the newest message rather than in the system prompt: everything earlier stays word for
    /// word what the provider cached last time, and the newest message is still the last word.
    static func insertContext(_ context: String, into turns: inout [ChatTurn]) {
        let note = ChatTurn(role: .user, content: "[Muster harness] \(context)")
        guard let last = turns.lastIndex(where: { $0.role == .user }) else {
            turns.append(note)
            return
        }
        turns.insert(note, at: last)
    }


    func append(_ message: ChatMessage, to agentID: UUID) {
        if message.role == .assistant, let timeline = currentTimeline[agentID] {
            timelines.wrote(message.id, in: timeline.id)
        }
        changeConversations { $0.updateConversation(for: agentID) { $0.messages.append(message) } }
    }

    func message(_ id: UUID, in agentID: UUID) -> ChatMessage? {
        let messages = conversations.conversation(for: agentID).messages
        guard let index = Conversation.messageIndex(id, in: messages) else { return nil }
        return messages[index]
    }

    func updateMessage(_ id: UUID, in agentID: UUID, _ change: (inout ChatMessage) -> Void) {
        changeConversations {
            $0.updateConversation(for: agentID) { conversation in
                guard let index = Conversation.messageIndex(id, in: conversation.messages) else { return }
                change(&conversation.messages[index])
            }
        }
    }

    func finish(_ agentID: UUID) {
        runs[agentID] = nil
        workingFor[agentID] = nil
        lookAllowed[agentID] = nil
        looks[agentID] = nil
        streamingAgentIDs.remove(agentID)
        // A stopped reply with nothing in it is just noise; a stopped handoff keeps its card.
        state.updateConversation(for: agentID) { conversation in
            conversation.messages.removeAll { $0.role == .assistant && $0.isBlank }
        }
        save()
    }

    /// Keeps the state: written off the main thread a moment later, with whatever else changed.
    func save() {
        guard loadError == nil else { return }
        writer.write(state, at: clock())
    }

    /// Writes any save still waiting, before returning: when Muster quits, and in tests that read
    /// the file.
    public func flushSave() {
        writer.flush()
    }
}
