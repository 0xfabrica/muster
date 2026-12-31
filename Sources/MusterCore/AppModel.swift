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
    /// Everyone writing in a room now: several when a message is for more than one.
    public internal(set) var roomWriters: [UUID: [UUID]] = [:]
    /// Teammates a post named while the room was already talking, and who named them: next to speak.
    @ObservationIgnored var roomInvites: [UUID: [(guest: UUID, caller: UUID)]] = [:]
    public internal(set) var roomActivity: [UUID: String] = [:]
    public internal(set) var roomLineActivity: [UUID: String] = [:]
    public internal(set) var roomActiveLines: [UUID: Set<UUID>] = [:]
    public internal(set) var busyRoomIDs: Set<UUID> = []
    /// Half-typed composer drafts kept per teammate or room while switching around the crew.
    public internal(set) var drafts: [UUID: String] = [:]
    /// Pending references live only as long as this app session, just like draft text.
    var composerSelections: [ComposerPlace: ComposerSelection] = [:]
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
    /// Whether a person sits in front (ADR 0078).
    @ObservationIgnored let host: EngineHost
    @ObservationIgnored var journalStamps = JournalStamps(nil)
    /// On a server, teammates whose last step nobody can tell about yet: they do nothing more until it is known.
    @ObservationIgnored var haltedAgents: Set<UUID> = []
    /// Those whose work was left open that way, and not by a restart.
    @ObservationIgnored var cutOffHere: Set<UUID> = []
    /// Ended server jobs whose result was just read via `job_output`/`job_kill` in the active round.
    @ObservationIgnored var jobOutputRead: [UUID: Set<UUID>] = [:]
    /// Server runs whose end could not yet be written to disk, retried once storage recovers.
    @ObservationIgnored var pendingRunCloses: Set<UUID> = []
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
    @ObservationIgnored let xFetch: HTTPFetch
    /// In-flight X draft publish message IDs: prevents concurrent double-posts.
    public internal(set) var publishingXDraftIDs: Set<UUID> = []
    /// Monotonic counter so stale X verification responses are discarded if credentials change or disconnect.
    @ObservationIgnored var xSources: [UUID: [XTimelinePost]] = [:]
    @ObservationIgnored var xVerificationGeneration = 0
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
    @ObservationIgnored let imageFetch: @Sendable (URLRequest) async throws -> Data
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
    /// Native Accessibility observer (Phase 1, ADR 0058).
    @ObservationIgnored public let nativeDesktopObserver: any DesktopObserver
    /// Native Accessibility Background executor (Phase 4, ADR 0058).
    @ObservationIgnored public let nativeDesktopExecutor: any DesktopExecutor
    /// Guarded on-demand window capturer (Phase 5, ADR 0058).
    @ObservationIgnored public let desktopCapturer: any DesktopCapturer
    /// Thread-safe cache of live protected AX control bounds per target window, feeding default capture guards.
    @ObservationIgnored let desktopSensitiveRegions = DesktopSensitiveRegionCache()
    /// Deadline waiter for desktop timeouts and routine consent expiry (injectable in offline tests).
    @ObservationIgnored let desktopWaitUntil: DesktopDeadlineWait
    /// How long a routine waits for a present person to approve a desktop request before expiring.
    @ObservationIgnored public var routineDesktopWaitTimeout: TimeInterval = 30
    /// Shared coordinator owning all desktop sessions, window/app locks, handover suspension and budgets.
    @ObservationIgnored var _desktopCoordinator: DesktopCoordinator?
    /// Shared MCP bridge and routine policy router backed by `_desktopCoordinator`.
    @ObservationIgnored var _desktopRouter: DesktopBridgeAndRoutineRouter?
    /// Backend selected for the current desktop answer/session per teammate; never switched mid-session.
    @ObservationIgnored var sessionDesktopBackend: [UUID: DesktopBackendKind] = [:]
    /// Active coordinator session ID per teammate.
    @ObservationIgnored var activeDesktopSessions: [UUID: UUID] = [:]
    /// Active MCP bridge session ID per teammate (scoped to Guide/Preview in `desktopRouter`).
    @ObservationIgnored var activeBridgeGrantIDs: [UUID: UUID] = [:]
    /// Active routine ID currently running on a teammate (cleared on routine completion).
    @ObservationIgnored var activeRoutineRun: [UUID: UUID] = [:]
    /// Latest typed observation per teammate and app (for bounds/overlay/verified actions).
    @ObservationIgnored var typedLooks: [UUID: [String: DesktopObservation]] = [:]
    /// Exact window targets (`DesktopTarget`) the person allowed a teammate to look at during this answer.
    @ObservationIgnored var lookAllowedTargets: [UUID: Set<DesktopTarget>] = [:]
    /// Apps the person allowed a teammate to look at on the legacy CLI path (when `mode == nil`).
    @ObservationIgnored var lookAllowed: [UUID: Set<String>] = [:]
    /// The latest look at each app, per teammate, until a step spends it. Its refs act on it.
    @ObservationIgnored var looks: [UUID: [String: DesktopWindow]] = [:]
    /// Active Other apps mode per teammate, or nil for ordinary chat outside desktop modes (ADR 0058).
    @ObservationIgnored var desktopModes: [UUID: DesktopMode] = [:]
    /// Monotonic per-teammate generation incremented on every mode change, switch-off or stop (ADR 0058).
    @ObservationIgnored var desktopGenerations: [UUID: UInt64] = [:]
    /// Pending Other apps approval card IDs per teammate so mode/off/stop invalidates them at once.
    @ObservationIgnored var pendingDesktopApprovals: [UUID: Set<UUID>] = [:]
    /// Teammate currently awaiting push-to-talk model completion for latency tracking.
    @ObservationIgnored var pttAwaitingCompletionAgentID: UUID?
    /// Active Other apps overlay target shown over the target window in Guide or Preview (Phase 2).
    public internal(set) var activeDesktopOverlay: DesktopOverlayTarget?
    /// Active target app name per teammate in a desktop session, shown in NotchIsland (Phase 2/3).
    public internal(set) var activeDesktopApps: [UUID: String] = [:]
    /// Last honest stop/uncertainty notice from an emergency stop (Phase 2).
    public internal(set) var lastDesktopStopNotice: String?
    /// Live push-to-talk state for Other apps voice guidance (Phase 3).
    public internal(set) var pushToTalkState: PushToTalkState = .idle
    /// Timing measurement separating release-to-first-visible-feedback from model latency (Phase 3).
    public internal(set) var lastPushToTalkTiming: PushToTalkTiming?
    @ObservationIgnored var pttToken: UUID?
    @ObservationIgnored var pttReleased = false
    @ObservationIgnored var pttListener: CallListening?
    @ObservationIgnored var pttListenTask: Task<Void, Never>?
    @ObservationIgnored var pttTranscript: String?
    @ObservationIgnored var pttError: String?
    @ObservationIgnored var pttIntendedApp: DesktopAppInstance?
    @ObservationIgnored var pttTargetAgentID: UUID?
    @ObservationIgnored var pttTargetMode: DesktopMode? = .guide
    @ObservationIgnored var pttMutedExistingCall = false
    /// Teammates currently in an active desktop session (controls when global Esc×2 monitor registers).
    public var hasActiveDesktopSessions: Bool {
        activeDesktopOverlay != nil
            || activeDriveCursor != nil
            || !activeDesktopApps.isEmpty
            || !pendingDesktopApprovals.isEmpty
            || !desktopModes.isEmpty
            || !activeDesktopSessions.isEmpty
            || !activeBridgeGrantIDs.isEmpty
            || pushToTalkState.isListening
            || liveSession != nil
    }
    /// True while Full Live / Drive physical input or armed triggers need the global human kill-switch monitor.
    public var isFullLiveDriveKillSwitchActive: Bool {
        guard let session = liveSession else { return false }
        return (session.permissions.allowFullLiveDrive && !session.drivePausedByKillSwitch)
            || session.armedAction != nil
            || activeDriveCursor != nil
    }
    /// True while the non-intrusive screen edge glow should frame the active display during
    /// active Full Live / Drive (hides immediately on mute, handover, kill-switch, privacy pause, or close).
    public var isFullLiveScreenGlowActive: Bool {
        guard DrivePreferences.showScreenGlow,
              let session = liveSession,
              session.isFullLiveDriveActive,
              session.micState == .listening else { return false }
        return liveDriveStepsInFlight > 0 || activeDriveCursor != nil || session.workState.isBusy
    }
    /// What Drive is doing right now. The kill-switch reads it on every human input, so it covers
    /// typing, shortcuts, queued steps and the gaps between steps, not only a moving cursor.
    public var driveEngagement: DriveEngagement {
        guard let session = liveSession,
              session.permissions.allowFullLiveDrive,
              !session.drivePausedByKillSwitch else { return .idle }
        if liveDriveStepsInFlight > 0 { return .acting }
        if let armed = session.armedAction { return armed.isConfirmed ? .armed : .idle }
        // The person needs the pointer to answer an approval card.
        if !isWaitingForApproval(session.agentID) {
            if let run = liveDrivenRunID, run == liveOwnedRunID, activeRunIDs[session.agentID] == run { return .betweenSteps }
            if let until = liveRealtimeDriveUntil, clock() < until { return .betweenSteps }
        }
        return .idle
    }
    /// Drive steps running or waiting for the desktop.
    @ObservationIgnored var liveDriveStepsInFlight = 0
    /// The Live-owned run that last used Drive.
    @ObservationIgnored var liveDrivenRunID: UUID?
    /// A Realtime brain has no run to follow; its next step is expected until this moment.
    @ObservationIgnored var liveRealtimeDriveUntil: Date?
    /// True when a click at this Quartz point would land on one of Muster's own windows.
    @ObservationIgnored public var isOwnWindow: @MainActor (_ x: Double, _ y: Double) -> Bool = DriveSelfProtection.isOwnWindow
    /// True when the keyboard goes to one of Muster's windows, including a panel over another app.
    @ObservationIgnored public var hasOwnKeyWindow: @MainActor () -> Bool = DriveSelfProtection.hasKeyWindow
    /// Moves the non-activating floating Live capsule out of the way when a Full Live Drive click
    /// targets an underlying app control directly behind it (never when an approval is waiting).
    @ObservationIgnored public var dodgeLiveCapsuleIfOccluding: @MainActor (_ x: Double, _ y: Double) -> Bool = { _, _ in false }
    /// Brief UI settle pause before auto-observing an app after a Full Live Drive action
    /// (zeroed in `AppModel.offline` so tests run without sleeping).
    @ObservationIgnored public var fullLivePostActionSettleNanoseconds: UInt64 = 110_000_000
    /// Live synthetic Drive cursor overlay indicator (ADR 0061, memory-only).
    public internal(set) var activeDriveCursor: DriveCursorIndicator?
    /// Ephemeral Muster Live session (Spec 0005, ADR 0060). Never persisted to `state.json`.
    public internal(set) var liveSession: LiveSession?
    /// Live audio level in 0...1, kept separate from `liveSession` so only level bars redraw.
    public internal(set) var liveLevel: Double = 0
    /// Single active owner of the microphone across Call, Push-to-Talk, and Live.
    public internal(set) var microphoneOwner: MicrophoneOwner = .none
    /// Whether the Live control indicator (floating capsule or island) is currently visible.
    /// If hidden/closed while Live is running, Muster stops listening immediately.
    public internal(set) var liveControlVisible: Bool = false
    /// Zero-content monotonic latency metrics tracker for Live local & remote operations.
    @ObservationIgnored public let liveLatencyTracker = LiveLatencyTracker()
    /// Tag recorded on latency samples (`simulated`, `testAudio`, `disposableAppWorkspace`, `liveMic`).
    @ObservationIgnored public var liveLatencySource: LiveLatencySource = .liveMic
    /// Injectable monotonic nanosecond clock for deterministic latency tests.
    @ObservationIgnored public var liveMonotonicNanos: @Sendable () -> UInt64 = { LiveLatencyTracker.monotonicNanos() }
    /// Persistent continuous speech listener factory for Live; tests inject a synthetic fake.
    @ObservationIgnored public var makeLiveListener: () -> any LiveListening = { ContinuousSpeechListener() }
    /// Verified local macOS app launcher (`NSWorkspace`); tests inject a deterministic fake.
    @ObservationIgnored public var liveAppLauncher: any LiveAppLaunching = WorkspaceAppLauncher()
    /// Optional Realtime WebSocket transport factory; connected ONLY on compatible API + explicit opt-in.
    @ObservationIgnored public var makeLiveRealtimeTransport: (LiveRealtimeKind) -> any LiveRealtimeTransport = { kind in
        switch kind {
        case .openAIRealtime: OpenAIRealtimeTransport()
        case .geminiLive: GeminiLiveTransport()
        }
    }
    /// Optional injectable frame producer for opt-in Live Vision streaming (Gemini Live, 1–3 fps, never persisted).
    @ObservationIgnored public var captureLiveVisionFrame: (@MainActor () async -> (jpegData: Data, frameHash: String)?)?
    /// ScreenCaptureKit display frame capturer for opted-in Full Live vision (ADR 0061).
    @ObservationIgnored public var liveScreenCapturer: any LiveScreenFrameCapturing = SystemLiveScreenCapturer()
    /// Ephemeral camera capturer factory for opted-in Full Live camera & hand-pose triggers (ADR 0061).
    @ObservationIgnored public var makeLiveCameraCapturer: () -> any LiveCameraCapturing = { AVCaptureSessionCameraCapturer() }
    /// Local on-device sound trigger detector factory (`SoundAnalysis` finger snap, ADR 0061).
    @ObservationIgnored public var makeLiveSoundTriggerDetector: () -> any LiveSoundTriggerDetecting = { SoundAnalysisSnapDetector() }
    /// Physical CoreGraphics `CGEvent` Drive sink (injectable fake in offline tests, ADR 0061).
    @ObservationIgnored public var liveDriveSink: any DriveInputSink = CGEventDriveInputSink()
    /// Native 24 kHz PCM16 audio output player for Gemini Live voice replies with instant barge-in.
    @ObservationIgnored public var liveAudioOutputPlayer: any LiveAudioOutputPlaying = LivePCM24AudioPlayer()
    /// Configurable Full Live screen frame rate (clamped 1.0...3.0 fps, default 1.5 fps).
    @ObservationIgnored public var liveFullDriveVisionFPS: Double = 1.5
    @ObservationIgnored var liveVisionStreamer = LiveVisionStreamer(minIntervalSeconds: 1.0)
    /// Change-gated ephemeral screen ring (0 ms latest frame lookup + Retina display geometry).
    @ObservationIgnored let liveScreenRing = LiveScreenRing()
    /// The last frame the teammate was actually given. Its coordinates refer to this one, not to a
    /// newer frame, perhaps of another display, that only Muster has seen.
    @ObservationIgnored var liveSeenFrame: LiveCapturedFrame?
    /// Remembers last instant local scroll for 15 s ("otra vez" / "un poco más").
    @ObservationIgnored var liveLastInstantScroll: LiveInstantDriveCommand.LastScrollMemory?
    @ObservationIgnored var liveDriveGuard: DriveSessionGuard?
    @ObservationIgnored var liveCameraCapturer: (any LiveCameraCapturing)?
    @ObservationIgnored var liveCameraTask: Task<Void, Never>?
    @ObservationIgnored var liveLatestCameraFrame: LiveCapturedFrame?
    @ObservationIgnored var liveSensitiveAppPollTask: Task<Void, Never>?
    @ObservationIgnored var liveArmedExpiryTask: Task<Void, Never>?
    @ObservationIgnored var liveLastDrivePoint: (x: Double, y: Double)?
    @ObservationIgnored var liveListener: (any LiveListening)?
    @ObservationIgnored var liveListenTask: Task<Void, Never>?
    @ObservationIgnored var liveRealtimeTransport: (any LiveRealtimeTransport)?
    @ObservationIgnored var liveRealtimeTask: Task<Void, Never>?
    @ObservationIgnored let liveEventGate = LiveEventGate()
    @ObservationIgnored var liveAudioSendQueue: [(stamp: LiveEventGate.Stamp, pcmData: Data, sampleRate: Int)] = []
    @ObservationIgnored var liveAudioDrainTask: Task<Void, Never>?
    @ObservationIgnored var liveAudioDrainID: UUID?
    @ObservationIgnored var liveWorkTask: Task<Void, Never>?
    @ObservationIgnored var liveLocalActionTask: Task<Void, Never>?
    @ObservationIgnored var liveLocalActionID: UUID?
    @ObservationIgnored var liveSpeechTask: Task<Void, Never>?
    @ObservationIgnored var liveOwnedRunID: UUID?
    @ObservationIgnored var liveActiveDesktopGeneration: UInt64?
    @ObservationIgnored var liveSessionTakeoverEpoch: UInt64 = 0
    @ObservationIgnored var liveSeenRealtimeToolCallIDs: Set<String> = []
    @ObservationIgnored var activeRunIDs: [UUID: UUID] = [:]
    @ObservationIgnored var liveSpokenOutputText: String?
    /// Longest a spoken reply may keep the microphone closed, in case the voice never says it ended.
    /// When the person last took control, and when the words being heard began, to tell a new
    /// request from the end of an old one.
    @ObservationIgnored var liveDrivePausedAtNanos: UInt64 = 0
    @ObservationIgnored var liveUtteranceStart: (segmentID: UInt64, nanos: UInt64)?
    @ObservationIgnored var liveSpokenReplyLimit: (String) -> Duration = { .seconds(8 + $0.count / 8) }
    @ObservationIgnored var liveSegmenter = LiveSpeechSegmenter()
    @ObservationIgnored var liveGeneration: UInt64 = 0
    @ObservationIgnored var liveWasMutedBeforeHandOver = false
    @ObservationIgnored var pttPausedLive = false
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
    /// The tool call a teammate is running right now, so an approval card can record what it would
    /// approve if Muster quits while it waits (ADR 0064).
    @ObservationIgnored var activeToolCall: [UUID: ToolCall] = [:]
    @ObservationIgnored var activeToolDepth: [UUID: Int] = [:]
    /// After a relaunch, the one call the person has already approved; its card is reused, not
    /// re-asked. A note in `restartNotes` tells the model to issue that call again.
    @ObservationIgnored var restartedApproval: [UUID: PendingApprovalRecord] = [:]
    @ObservationIgnored var restartNotes: [UUID: String] = [:]
    /// Cards answered after a relaunch while their teammate was busy, for when it is free.
    @ObservationIgnored var restartAnswers: [UUID: [(record: PendingApprovalRecord, approved: Bool)]] = [:]
    /// How many background handoffs each teammate has started for the request it is on.
    @ObservationIgnored var backgroundStarts: [UUID: (request: UUID?, count: Int)] = [:]
    /// Handoffs whose teammate is working while its asker carries on (ADR 0065).
    @ObservationIgnored var routineProposals: [UUID: RoutineProposal] = [:]
    @ObservationIgnored var backgroundHandoffs: [UUID: BackgroundHandoff] = [:]
    /// The screen model answering for a teammate inside a computer-mode answer (ADR 0068).
    @ObservationIgnored var computerModes: [UUID: ComputerMode] = [:]
    @ObservationIgnored var roomRuns: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored let readWeb: WebReading
    /// What carries out file, git and command tools on this Mac. Tests hand in one that counts.
    @ObservationIgnored var makeLocalExecutor: (Workspace, _ fullAccess: Bool) -> any WorkspaceExecutor = {
        LocalWorkspaceExecutor(space: $0, fullAccess: $1)
    }
    /// Stands in for the connections to remote workspaces. Tests hand in one that counts.
    @ObservationIgnored var remoteExecutor: ((RemoteDestination) -> (any WorkspaceExecutor)?)?
    /// The remote workspaces the person connected in this run of Muster, by id (ADR 0077).
    @ObservationIgnored var remoteSessions: [UUID: RemoteSession] = [:]
    /// The attempt to connect that counts, by workspace. One that ends after another took its place, or
    /// after the person closed it, changes nothing.
    @ObservationIgnored var remoteAttempts: [UUID: UUID] = [:]
    public internal(set) var remoteStatuses: [UUID: RemoteStatus] = [:]
    /// How long a yes counts for a step in a remote workspace.
    @ObservationIgnored var remoteApprovalLifetime: TimeInterval = 600
    @ObservationIgnored var remoteRestores: [UUID: Task<Void, Never>] = [:]
    /// A yes to a remote step was asked for outside its chat: the app brings that chat to the front.
    @ObservationIgnored public var onReview: ((_ agentID: UUID) -> Void)?
    /// Why a remote workspace's key could not be deleted, by workspace, until it is.
    public internal(set) var remoteKeyProblems: [UUID: String] = [:]
    /// How a request reaches a remote workspace, and how its server's key is read. Tests hand in theirs.
    /// On a server, what is worth a line in its log: which thing, and how it stands.
    @ObservationIgnored var onServerEvent: ((_ event: String, _ fields: [String: String]) -> Void)?
    /// On a server, how each workspace is reached: they are beside it, not over SSH.
    @ObservationIgnored var reachWorkspace: ((RemoteWorkspace) -> (any RemoteTransport)?)?
    @ObservationIgnored var makeRemoteTransport: (OpenSSHTransport) -> any RemoteTransport = { $0 }
    @ObservationIgnored var scanRemoteHostKey: @Sendable (RemoteEndpoint) async throws -> RemoteHostKey = OpenSSHTransport.scan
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
        host: EngineHost = .mac,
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
        imageFetch: @escaping @Sendable (URLRequest) async throws -> Data = ImageMaker.fetch,
        makeSocket: @escaping @Sendable () -> any ChatSocket = { SystemSocket() },
        audio: any AudioPlaying = MacAudioPlayer(),
        google: (any GoogleAPI)? = nil,
        googleFor: (@Sendable (GoogleAccount) -> any GoogleAPI)? = nil,
        desktop: any DesktopReader = AgentDesktop(),
        nativeDesktopObserver: any DesktopObserver = NativeAXObserver(),
        nativeDesktopExecutor: (any DesktopExecutor)? = nil,
        desktopCapturer: (any DesktopCapturer)? = nil,
        desktopWaitUntil: DesktopDeadlineWait? = nil,
        /// On a first launch, the tools on this Mac the Lead may start on. The app passes what it
        /// finds; tests leave it empty so they behave the same on every Mac.
        firstLaunchBrains: [LocalBrain] = [],
        sendMail: @escaping MailSending = { try await SMTPSender.send(account: $0, password: $1, recipients: $2, message: $3) },
        fetchGitHubPR: @escaping GitHubPR.Fetching = GitHubPR.fetch,
        fetchGitHubPRStatus: @escaping GitHubPR.StatusFetching = GitHubPR.fetchStatus,
        xFetch: @escaping HTTPFetch = XAPI.fetch
    ) {
        self.host = host
        self.sendMail = sendMail
        self.xFetch = xFetch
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
        self.imageFetch = imageFetch
        self.makeSocket = makeSocket
        self.audio = audio
        self.googleAPI = googleFor ?? google.map { api in { @Sendable _ in api } }
        self.desktop = desktop
        self.nativeDesktopObserver = nativeDesktopObserver
        if let nativeDesktopExecutor {
            self.nativeDesktopExecutor = nativeDesktopExecutor
        } else if let combined = nativeDesktopObserver as? any DesktopExecutor {
            self.nativeDesktopExecutor = combined
        } else if nativeDesktopObserver is UnavailableDesktopObserver {
            self.nativeDesktopExecutor = ReadOnlyDesktopExecutor()
        } else {
            self.nativeDesktopExecutor = NativeAXBackgroundExecutor()
        }
        if let desktopCapturer {
            self.desktopCapturer = desktopCapturer
        } else if let combined = nativeDesktopObserver as? any DesktopCapturer {
            self.desktopCapturer = combined
        } else if nativeDesktopObserver is UnavailableDesktopObserver {
            self.desktopCapturer = UnavailableDesktopCapturer()
        } else {
            let regionCache = desktopSensitiveRegions
            self.desktopCapturer = GuardedDesktopCapturer(
                bridge: SystemScreenCaptureBridge(),
                clock: clock,
                sensitiveRegions: { target in regionCache.regions(for: target) }
            )
        }
        self.desktopWaitUntil = desktopWaitUntil ?? { deadline in
            let remaining = deadline.timeIntervalSince(clock())
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        }
        do {
            let saved = try store.load()
            if host == .server { journalStamps = JournalStamps(saved) }
            stored = saved?.migrated() ?? .initial(localBrains: firstLaunchBrains)
        } catch {
            // A file that does not read is set aside, never overwritten, and the newest daily
            // copy that reads opens instead, so the crew comes back and keeps saving.
            if let recovered = try? store.recover(now: clock()) {
                var backup = recovered.state
                // A backup may predate consumption of an approval. Never replay it.
                backup.pendingApprovals.removeAll { $0.queuedAt != nil }
                stored = backup.migrated()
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
        // Queuing appends the record, preserving approval order even for identical timestamps.
        for record in rest.pendingApprovals where record.queuedAt != nil {
            restartAnswers[record.agentID, default: []].append((record, true))
        }
        for id in Array(restartAnswers.keys) { continueAfterRestart(id) }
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

    /// The Import Teammates sheet is open: what Muster can read, then who is in the file.
    public var importingCrew = false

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
    /// The loopback listener for routine webhooks while any routine has one (ADR 0069).
    @ObservationIgnored var webhookServer: WebhookServer?
    /// Why a webhook is set up but not served, in a few words.
    public internal(set) var webhookProblem: String?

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

    /// Picks the best ready provider for a new teammate: the active teammate's ready brain first
    /// (including a local CLI or Ollama if the person already put their active teammate on it),
    /// then any provider with a saved API key or signed-in ChatGPT Plan.
    private func preferredStartingProvider() -> (id: UUID, model: String) {
        if let active = agent(selectedAgentID),
           let config = provider(active.providerID) {
            let activeReady: Bool
            if config.id == ChatGPTPlan.providerID {
                activeReady = rest.chatGPT?.isSignedIn == true
            } else if config.requiresKey {
                activeReady = !apiKey(for: config.id).isEmpty
            } else {
                activeReady = true
            }
            if activeReady {
                return (config.id, active.model.isEmpty ? preferredModel(for: config.id) : active.model)
            }
        }
        if let ready = rest.providers.first(where: { config in
            if config.id == ChatGPTPlan.providerID { return rest.chatGPT?.isSignedIn == true }
            return config.requiresKey && !apiKey(for: config.id).isEmpty
        }) {
            return (ready.id, preferredModel(for: ready.id))
        }
        let fallback = rest.providers[0]
        return (fallback.id, fallback.defaultModel)
    }

    public func draftAgent() -> Agent {
        let brain = preferredStartingProvider()
        return Agent(
            name: "",
            providerID: brain.id,
            model: brain.model,
            tint: Agent.nextTint(after: rest.agents),
            isPinned: rest.agents.isEmpty
        )
    }

    /// Adds a drafted teammate to the crew, pins it if it's the first (main lead), selects its chat, and saves.
    @discardableResult
    public func addAgent(_ agent: Agent) -> Agent {
        var added = agent
        if state.agents.isEmpty { added.isPinned = true }
        state.agents.append(added)
        selectedRoomID = nil
        selectedAgentID = added.id
        save()
        return added
    }

    @discardableResult
    public func addAgent() -> Agent {
        let brain = preferredStartingProvider()
        let agent = Agent(
            name: "New teammate",
            providerID: brain.id,
            model: brain.model,
            tint: Agent.nextTint(after: rest.agents),
            isPinned: state.agents.isEmpty
        )
        state.agents.append(agent)
        selectedRoomID = nil
        selectedAgentID = agent.id
        save()
        return agent
    }

    /// Starts a warm, role-aware first message from a newly created teammate when its chat is empty
    /// and its brain is ready. Infers specialty from the teammate's name and role and asks one
    /// focused kickoff question without leaving a fake user bubble in the chat.
    @discardableResult
    public func greetNewTeammate(_ agentID: UUID) -> Bool {
        guard let agent = agent(agentID),
              messages(for: agentID).isEmpty,
              !isStreaming(agentID),
              let config = provider(agent.providerID),
              !needsKey(agent),
              !(config.id == ChatGPTPlan.providerID && rest.chatGPT?.isSignedIn != true)
        else { return false }
        let cleanName = agent.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName.caseInsensitiveCompare("New teammate") != .orderedSame else {
            return false
        }
        startAnswerIfIdle(for: agentID, kickoff: Self.kickoffPrompt(for: agent, userName: userName))
        return true
    }

    static func kickoffPrompt(for agent: Agent, userName: String) -> String {
        let role = agent.role.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleLine = role.isEmpty
            ? "Infer your specialty straight from your name (\(agent.name))."
            : "Your role is: \(role)."
        return """
        \(userName) just created you as “\(agent.name)” and opened your chat. \(roleLine)
        Welcome \(userName) proactively right now:
        1. Write 1–2 short, natural sentences introducing yourself in character and jumping straight into how you can help.
        2. Immediately call `ask_choices` (if available) with 1 crisp starting question and 3–4 concrete first actions for your specialty so \(userName) can kick off in one click; otherwise end with that single direct question.
        Match \(userName)'s language (from their profile or your name/role). Stay concise; never list tools.
        """
    }

    /// A teammate from a template, on the first ready brain, with the template's
    /// connectors switched on where the crew already has them.
    @discardableResult
    public func addAgent(from template: TeammateTemplate) -> Agent {
        let brain = preferredStartingProvider()
        let connectors = template.connectors.compactMap { id in
            rest.connectors.first { $0.templateID == id }.map { AgentConnector(connectorID: $0.id) }
        }
        let skills = ensureStarterSkills(template.skills)
        let agent = Agent(
            name: template.name, role: template.role, instructions: template.instructions,
            providerID: brain.id, model: brain.model,
            tint: template.tint, look: template.look, connectors: connectors, skills: skills,
            isPinned: state.agents.isEmpty
        )
        state.agents.append(agent)
        state.routines += template.routines.map {
            Routine(
                agentID: agent.id, title: $0.title, instructions: $0.instructions, schedule: $0.schedule,
                enabled: false, nextRun: $0.schedule.next(after: clock()),
                dryRun: Routine.looksLikeItActs($0.instructions)
            )
        }
        selectedRoomID = nil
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
        public var skills = 0
        public var routines = 0
        public var isEmpty: Bool { !instructions && connectors == 0 && skills == 0 && routines == 0 }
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
        for skillID in ensureStarterSkills(template.skills) where !agent.skills.contains(skillID) {
            agent.skills.append(skillID)
            taught.skills += 1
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

    /// Both chat selectors commit the provider and model together, preserving concurrent edits.
    public func selectBrain(for id: UUID, providerID: UUID, model name: String) {
        guard var latest = agent(id), provider(providerID) != nil,
              latest.providerID != providerID || latest.model != name else { return }
        latest.providerID = providerID
        latest.model = name
        updateAgent(latest)
    }

    public func updateAgent(_ agent: Agent) {
        guard let index = rest.agents.firstIndex(where: { $0.id == agent.id }) else { return }
        let before = rest.agents[index]
        let wasLocked = LocalBrain(providerID: before.providerID)?.requiresFullAccess == true
        let wasBeating = before.heartbeat != nil
        state.agents[index] = agent
        // Where it works changes through `setDestination` alone; the copy may be from before.
        state.agents[index].destination = before.destination
        // Nor can a copy from before the last move or change of access give back what was taken: it
        // may only take more away.
        if agent.accessRevision != before.accessRevision {
            state.agents[index].fullAccess = agent.fullAccess && before.fullAccess
            state.agents[index].trustsWeb = agent.trustsWeb && before.trustsWeb
            // Restoring a brain that requires full access would grant it again below (ADR 0034).
            if !wasLocked, LocalBrain(providerID: agent.providerID)?.requiresFullAccess == true {
                state.agents[index].providerID = before.providerID
                state.agents[index].model = before.model
                state.agents[index].reasoningEffort = before.reasoningEffort
            }
        }
        state.agents[index].accessRevision = before.accessRevision
        if before.providerID != state.agents[index].providerID || before.model != state.agents[index].model {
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
        if state.agents[index].fullAccess != before.fullAccess || state.agents[index].trustsWeb != before.trustsWeb {
            state.agents[index].accessRevision += 1
        }
        save()
    }

    /// A copy with the same job, brain, skills and connectors, a fresh color, no conversation,
    /// no memories, no scratchpad and no routines. It sits right after the original, in the same folder.
    @discardableResult
    public func duplicateAgent(_ id: UUID) -> Agent? {
        guard let index = rest.agents.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = rest.agents[index]
        copy.id = UUID()
        copy.name += " copy"
        // A remote workspace has one teammate. The copy is nowhere, which is not this Mac either.
        if copy.destination.remote != nil { copy.destination = .undecided }
        copy.scratchpad = []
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
        drafts[id] = nil
        composerSelections[.chat(id)] = nil
        waitingCounts[id] = nil
        state.agents.removeAll { $0.id == id }
        state.conversations.removeAll { $0.agentID == id }
        state.pendingApprovals.removeAll { $0.agentID == id }
        for routine in state.routines where routine.agentID == id { forgetWebhook(of: routine) }
        for index in roomsOnly.indices {
            state.rooms[index].memberIDs.removeAll { $0 == id }
        }
        state.memories.removeAll { $0.ownerID == id }
        state.routines.removeAll { $0.agentID == id }
        stopRoutineWebhooksIfUnused()
        unfile(id)
        checkpoints.forget(id)
        if call?.agentID == id { endCall() }
        restorable[id] = nil
        if selectedAgentID == id { selectedAgentID = rest.agents.first?.id }
        save()
    }

    public func clearConversation(_ agentID: UUID) {
        stop(agentID)
        self[composer: .chat(agentID)].replyID = nil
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
        let keys = rest.providers.map { $0.id.uuidString } + [ElevenLabs.secretKey, DaytonaClient.apiKeyName] + XAPI.SecretKey.all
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
            secrets.retireOldItems()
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
    func send(
        _ text: String,
        to agentID: UUID,
        references: [Reference],
        replyingTo: UUID?,
        spoken: Bool,
        settleCards: Bool = true,
        extraContext: String? = nil
    ) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var references = references
        var files = references.filter { if case .file = $0 { true } else { false } }
        // Files here stay here: the message goes without them, and the chat says so.
        if !files.isEmpty, !worksOnThisMac(agentID) {
            let names = files.compactMap { if case let .file(_, path) = $0 { (path as NSString).lastPathComponent } else { nil } }
            append(ChatMessage(
                role: .assistant, content: "\(DestinationError.localFiles.localizedDescription) Not sent: \(names.joined(separator: ", ")).",
                createdAt: clock(), isError: true
            ), to: agentID)
            references.removeAll { files.contains($0) }
            files = []
            save()
        }
        // A picture on its own is a message too.
        guard !text.isEmpty || !files.isEmpty, agent(agentID) != nil else { return }

        if settleCards && !text.isEmpty {
            settleOpenChoicesForTypedReply(text, in: agentID)
            settleOpenShipPRsForTypedReply(text, in: agentID)
        }

        var contextParts = [context(for: references, from: agentID), extraContext].compactMap { $0 }.filter { !$0.isEmpty }
        if spoken { contextParts.append(Call.note) }
        let context: String? = contextParts.isEmpty ? nil : contextParts.joined(separator: "\n\n")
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
        let runID = UUID()
        activeRunIDs[agentID] = runID
        let initialScope = answerScope(for: agentID)
        runs[agentID] = Task { [weak self] in
            // Answer again if something arrived after the last step could take it in.
            _ = await self?.respond(in: initialScope, depth: 0)
            while !Task.isCancelled && !(self?.steering[agentID]?.isEmpty ?? true) {
                _ = await self?.respond(agentID, depth: 0)
            }
            self?.finish(agentID, runID: runID)
        }
    }

    /// Starts a greeting or continuation without adding a visible user message. A greeting
    /// belongs only to the initial response, never to a follow-up queued while it runs.
    func startAnswerIfIdle(for agentID: UUID, kickoff: String? = nil) {
        guard agent(agentID) != nil, !isStreaming(agentID) else { return }
        streamingAgentIDs.insert(agentID)
        let runID = UUID()
        activeRunIDs[agentID] = runID
        let scope = answerScope(for: agentID)
        runs[agentID] = Task { [weak self] in
            _ = await self?.respond(in: scope, depth: 0, kickoff: kickoff)
            while !Task.isCancelled && !(self?.steering[agentID]?.isEmpty ?? true) {
                _ = await self?.respond(agentID, depth: 0)
            }
            self?.finish(agentID, runID: runID)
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
        // A substring can be an echo, a different package manager or a masked failure.
        let invocation = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        if invocation == check { return true }
        guard check.hasPrefix("./") else { return false }
        return ["sh", "bash"].contains { invocation == "\($0) \(check)" || invocation == "\($0) \(check.dropFirst(2))" }
    }

    public func stop(_ agentID: UUID) {
        if pttToken != nil, pttTargetAgentID == agentID { cancelPushToTalk() }
        steering[agentID] = nil
        runs[agentID]?.cancel()
        remoteRestores[agentID]?.cancel()
        for handoff in backgroundHandoffs.values
        where handoff.askerID == agentID || handoff.targetID == agentID {
            handoff.task.cancel()
        }
        for answer in restartAnswers.removeValue(forKey: agentID) ?? [] where answer.approved {
            settleUnused(answer.record)
        }
        dropRestartedApproval(of: agentID)
        endDesktopSession(for: agentID, clearMode: true, dismissOverlay: true)
        denyPendingApprovals(for: agentID)
        stopSpeaking()
        // Stopping a teammate stops its work, background jobs included.
        jobs.stopAll(for: agentID, by: "Stopped by you")
    }

    func denyPendingApprovals(for agentID: UUID) {
        let pending = approvals.compactMap { $0.value.agentID == agentID ? $0.key : nil }
        for cardID in pending { resolveApproval(cardID, approve: false) }
        // A card that waited across a relaunch has no in-memory continuation to deny. Deny it here
        // as well, so stopping the teammate cannot leave a waiting card behind (ADR 0064).
        let records = state.pendingApprovals.filter { $0.agentID == agentID }
        guard !records.isEmpty else { return }
        let ids = Set(records.map(\.id))
        for index in conversations.conversations.indices {
            for row in conversations.conversations[index].messages.indices
            where ids.contains(conversations.conversations[index].messages[row].id) {
                state.conversations[index].messages[row].activity?.status = .denied
            }
        }
        state.pendingApprovals.removeAll { ids.contains($0.id) }
        save()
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

    /// The teammate's project folder when it has one, otherwise its own folder. Nil when it does
    /// not work on this Mac: there is no local folder that stands for a remote one.
    public func localWorkspace(for agentID: UUID) -> Workspace? {
        guard worksOnThisMac(agentID) else { return nil }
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
        guard DestinationPolicy.allows(brain: id, on: agent.destination) else { return nil }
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
            if text.isEmpty, let files = message.attachments {
                text = files.compactMap { file in
                    guard case let .file(_, path) = file else { return nil }
                    return (path as NSString).lastPathComponent
                }.joined(separator: ", ")
            }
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
        let card = ChatMessage(role: .assistant, content: "", createdAt: clock(), activity: activity)
        append(card, to: agentID)
        return card
    }

    /// Shows a step's card in the teammate's chat. A step that asks waits on its card for the
    /// person's OK, saved first so the card outlives a quit (ADR 0064); nil means they said no,
    /// and the card says so.
    func showCard(_ activity: Activity, to agentID: UUID, asking: Bool, step: PreparedStep? = nil) async -> ChatMessage? {
        // After a relaunch the person has already answered this exact call's card. Reuse it
        // instead of asking twice; a different call still shows its own card.
        if asking, let approved = restartedApproval[agentID] {
            if let call = activeToolCall[agentID], approved.approves(call), whyItDoesNotStand(approved) == nil,
               let card = message(approved.id, in: agentID) {
                restartedApproval[agentID] = nil
                updateMessage(approved.id, in: agentID) { $0.activity?.status = .running }
                save()
                return card
            }
            dropRestartedApproval(of: agentID)
        }
        var activity = activity
        activity.status = asking ? .waiting : .running
        if asking { activity.asked = true }
        let card: ChatMessage
        if isServer, asking {
            do {
                card = try commit {
                    let added = addCard(activity, to: agentID)
                    if let step, let call = activeToolCall[agentID], activeToolDepth[agentID] == 0 {
                        var record = PendingApprovalRecord(
                            id: added.id, agentID: agentID, call: call, createdAt: clock(),
                            destination: agent(agentID)?.destination ?? .local, folder: folderHere(of: agentID)
                        )
                        record.step = step
                        state.pendingApprovals.append(record)
                    }
                    return added
                }
            } catch {
                // What cannot be written down did not happen (ADR 0078): never expose an unsaved waiting card.
                haltedAgents.insert(agentID)
                return nil
            }
            if let remote = activity.remote { expire(card.id, after: remote.expiresAt.timeIntervalSince(clock())) }
        } else {
            card = addCard(activity, to: agentID)
            guard asking else { return card }
            if let remote = activity.remote { expire(card.id, after: remote.expiresAt.timeIntervalSince(clock())) }
            // On a Mac one in a remote workspace is for a connection, which does not outlive a quit either (ADR
            // 0077). A server keeps the step itself, and does exactly that when the yes comes (ADR 0078).
            if activity.remote == nil, let call = activeToolCall[agentID], activeToolDepth[agentID] == 0 {
                let record = PendingApprovalRecord(
                    id: card.id, agentID: agentID, call: call, createdAt: clock(),
                    destination: agent(agentID)?.destination ?? .local, folder: folderHere(of: agentID)
                )
                state.pendingApprovals.append(record)
            }
            saveBeforeItIsSeen()
        }
        guard await requestApproval(for: card.id, agentID: agentID) else {
            updateMessage(card.id, in: agentID) { $0.activity?.status = .denied }
            state.pendingApprovals.removeAll { $0.id == card.id }
            save()
            return nil
        }
        state.pendingApprovals.removeAll { $0.id == card.id }
        save()
        return card
    }

    /// The person answers an approval card. Unknown or already answered cards are ignored.
    public func resolveApproval(_ messageID: UUID, approve: Bool) {
        if let waiter = approvals.removeValue(forKey: messageID) {
            for index in conversations.conversations.indices {
                if let row = conversations.conversations[index].messages.firstIndex(where: { $0.id == messageID }) {
                    state.conversations[index].messages[row].activity?.status = approve ? .running : .denied
                }
            }
            waiter.continuation.resume(returning: approve)
            return
        }
        // The card may have waited since before a quit: there is no continuation to resume. Mark
        // the card answered and let the model issue the same call again under this one-time yes.
        guard let index = state.pendingApprovals.firstIndex(where: { $0.id == messageID && $0.queuedAt == nil })
        else { return }
        var pending = state.pendingApprovals.remove(at: index)
        if approve, let reason = whyItDoesNotStand(pending) {
            settle(pending.id, of: pending.agentID, .failed, output: reason)
            save()
            return
        }
        if approve && isStreaming(pending.agentID) {
            pending.queuedAt = clock()
            state.pendingApprovals.append(pending)
        }
        for index in conversations.conversations.indices {
            if let row = conversations.conversations[index].messages.firstIndex(where: { $0.id == messageID }) {
                state.conversations[index].messages[row].activity?.status = approve ? .running : .denied
            }
        }
        restartAnswers[pending.agentID, default: []].append((pending, approve))
        save()
        continueAfterRestart(pending.agentID)
    }

    /// Gives a free teammate the next card the person answered after a restart. One at a time: a
    /// yes belongs to one call, and an answer already under way was asked something else.
    func continueAfterRestart(_ agentID: UUID) {
        guard agent(agentID) != nil, !isStreaming(agentID),
              var waiting = restartAnswers[agentID], !waiting.isEmpty else { return }
        let (pending, approve) = waiting.removeFirst()
        restartAnswers[agentID] = waiting.isEmpty ? nil : waiting
        if pending.queuedAt != nil {
            // Commit the dequeue before a provider can issue the call. A crash must not replay it.
            state.pendingApprovals.removeAll { $0.id == pending.id }
            flushSave()
            do {
                try store.save(state)
            } catch {
                saveError = "Could not save: \(error.localizedDescription)"
                settleUnused(pending)
                return
            }
        }
        if approve, let reason = whyItDoesNotStand(pending) {
            settle(pending.id, of: pending.agentID, .failed, output: reason)
            save()
            return
        }
        if approve {
            restartedApproval[pending.agentID] = pending
            restartNotes[pending.agentID] = """
            You were waiting for \(userName)'s OK to call `\(pending.call.name)` with these arguments:
            \(pending.call.arguments)
            They said yes after Muster restarted. Call `\(pending.call.name)` again with exactly those \
            arguments now; the card that waited is their yes, so no second approval is needed. If \
            something has changed since, say so instead of calling.
            """
        } else {
            restartNotes[pending.agentID] = """
            You were waiting for \(userName)'s OK to call `\(pending.call.name)`. They said no after \
            Muster restarted. Do not try that call again unchanged; say where things stand or \
            continue another way.
            """
        }
        startAnswerIfIdle(for: agentID)
    }

    /// Forgets a yes given after a restart. If its call never came, the card says it did not run.
    func dropRestartedApproval(of agentID: UUID) {
        restartNotes[agentID] = nil
        if let record = restartedApproval.removeValue(forKey: agentID) { settleUnused(record) }
    }

    private func settleUnused(_ record: PendingApprovalRecord) {
        if record.queuedAt != nil { state.pendingApprovals.removeAll { $0.id == record.id } }
        settle(record.id, of: record.agentID, .failed, output: "Not run: the teammate did not go ahead with it after Muster restarted.")
        save()
    }

    public func isWaitingForApproval(_ agentID: UUID) -> Bool {
        (waitingCounts[agentID] ?? 0) > 0 || state.pendingApprovals.contains { $0.agentID == agentID && $0.queuedAt == nil }
    }

    /// The step a teammate is waiting on the person for, newest first: what it is and why, so it
    /// can be answered from outside its chat.
    public func pendingApproval(of agentID: UUID) -> (id: UUID, activity: Activity)? {
        let pending = Set(state.pendingApprovals.map(\.id))
        guard let message = messages(for: agentID).last(where: {
            $0.activity?.status == .waiting && (approvals[$0.id] != nil || pending.contains($0.id))
        }),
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

    func finish(_ agentID: UUID, runID: UUID? = nil) {
        if let runID, let current = activeRunIDs[agentID], current != runID {
            return
        }
        let finishedID = activeRunIDs.removeValue(forKey: agentID)
        if let finishedID, liveOwnedRunID == finishedID {
            liveOwnedRunID = nil
            liveActiveDesktopGeneration = nil
        }
        runs[agentID] = nil
        workingFor[agentID] = nil
        dropRestartedApproval(of: agentID)
        activeToolCall[agentID] = nil
        activeToolDepth[agentID] = nil
        activeRoutineRun[agentID] = nil
        // Work that stopped over a step in doubt has not ended. It goes on, or is blocked, once that is looked into.
        let halted = haltedAgents.remove(agentID) != nil
        if isServer {
            let before = (state, journalStamps)
            let wasOpen = openRun(of: agentID) != nil
            if halted {
                cutOffHere.insert(agentID)
            } else if wasOpen {
                closeRun(of: agentID, announce: false)
            }
            if pttAwaitingCompletionAgentID == agentID {
                pttAwaitingCompletionAgentID = nil
                lastPushToTalkTiming?.modelCompletedAt = clock()
            }
            endDesktopSession(for: agentID, clearMode: true, dismissOverlay: false)
            state.updateConversation(for: agentID) { conversation in
                conversation.messages.removeAll { $0.role == .assistant && $0.isBlank }
            }
            jobOutputRead.removeValue(forKey: agentID)
            do {
                try saveNow()
                pendingRunCloses.remove(agentID)
                if !halted, wasOpen, let run = rest.server?.runs.last(where: { $0.agentID == agentID }) {
                    onServerEvent?("run", ["run": run.id.uuidString, "teammate": agentID.uuidString, "status": run.status.rawValue])
                }
            } catch {
                // The end of the work could not be written down, so it is not told as done yet (ADR 0078).
                (state, journalStamps) = before
                saveFailed(error)
                if !halted, wasOpen { pendingRunCloses.insert(agentID) } else { save() }
            }
            streamingAgentIDs.remove(agentID)
            continueAfterRestart(agentID)
            return
        }
        if halted { cutOffHere.insert(agentID) } else { closeRun(of: agentID) }
        if pttAwaitingCompletionAgentID == agentID {
            pttAwaitingCompletionAgentID = nil
            lastPushToTalkTiming?.modelCompletedAt = clock()
        }
        // Release the request's desktop mode, session grants, pending cards, monitors and bridge
        // grants so a subsequent ordinary chat starts clean with normal tools (ADR 0058).
        endDesktopSession(for: agentID, clearMode: true, dismissOverlay: false)
        streamingAgentIDs.remove(agentID)
        // A stopped reply with nothing in it is just noise; a stopped handoff keeps its card.
        state.updateConversation(for: agentID) { conversation in
            conversation.messages.removeAll { $0.role == .assistant && $0.isBlank }
        }
        saveBeforeItIsSeen()
        continueAfterRestart(agentID)
    }

    /// Keeps the state: written off the main thread a moment later, with whatever else changed.
    func save() {
        guard loadError == nil else { return }
        if isServer { journalStamps.note(&state, at: clock()) }
        writer.write(state, at: clock())
    }

    /// What went wrong before is over.
    func saveWorked() { if saveError != nil { saveError = nil } }

    func saveFailed(_ error: Error) {
        saveError = "Could not save: \(error.localizedDescription)"
        diagnostics.record(.storage, saveError ?? "", at: clock())
    }

    /// Writes any save still waiting, before returning: when Muster quits, and in tests that read
    /// the file.
    public func flushSave() {
        writer.flush()
    }
}
