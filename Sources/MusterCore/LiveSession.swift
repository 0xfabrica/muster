import Foundation

/// Ephemeral Muster Live session state, budgets, permissions and monotonic latency metrics
/// (Spec 0005, ADR 0060). Kept strictly in memory — never persisted to `state.json` or logs.

// MARK: Permissions & budgets

/// Explicit per-session permissions chosen when starting Live (ADR 0060).
/// Every grant is strictly bounded to the active Live session, never persists to `state.json`,
/// never applies to unattended routines, and is revoked immediately on close, sleep, lock, or handover.
public struct LivePermissions: Equatable, Hashable, Sendable {
    /// Allows Live's deterministic local command lane to open/focus verified installed Mac apps.
    public var allowLocalAppLaunch: Bool
    /// Explicit opt-in allowing Live's local command lane to open public `https://` websites in a verified browser.
    public var allowLocalURLOpen: Bool
    /// Explicit opt-in pre-approving `look_at_app` reads and strictly bounded `.localUIEdit` actions
    /// during this Live session without repeating a confirmation card on every safe step.
    /// Protected controls (passwords/payments) and external/destructive actions ALWAYS require confirmation/handover.
    public var allowSessionSafeDesktop: Bool
    /// Optional short spoken replies (off by default; visual feedback is always primary).
    public var allowSpokenOutput: Bool
    /// Explicit informed opt-in for streaming live PCM16 audio to a compatible Realtime WebSocket provider.
    public var allowRemoteRealtimeAudio: Bool
    /// Explicit separate opt-in for streaming throttled (1–3 fps, never saved) screen frames to a
    /// vision-capable Live provider (e.g. Gemini Live) or on-turn vision brain during Full Live.
    public var allowLiveVisionFrames: Bool
    /// Explicit per-session opt-in for Full Live / Drive (ADR 0061): enables guarded physical
    /// pointer/keyboard Drive (`CGEvent`), model-accessible `open_app`/`open_url`, and continuous
    /// multimodal streaming when paired with screen/camera opt-ins. Always off by default and never
    /// persisted across sessions.
    public var allowFullLiveDrive: Bool
    /// Explicit per-session opt-in for ephemeral in-memory camera capture (`AVCaptureSession`,
    /// 1–2 fps, never saved to disk) during Full Live (ADR 0061).
    public var allowLiveCameraFrames: Bool
    /// Explicit per-session opt-in for local on-device sound (`SoundAnalysis` finger snap) and
    /// hand-pose (`Vision`) triggers during Full Live (ADR 0061).
    public var allowLiveTriggers: Bool
    /// Explicit per-session opt-in allowing a user-armed external action (such as sending a prepared
    /// draft) to execute once when its local trigger fires (ADR 0061).
    public var allowArmedExternalActions: Bool
    /// Finalized user instructions and teammate replies stay in chat; audio, partials and frames never persist.
    public var keepTranscriptsInChat: Bool

    public init(
        allowLocalAppLaunch: Bool = true,
        allowLocalURLOpen: Bool = false,
        allowSessionSafeDesktop: Bool = false,
        allowSpokenOutput: Bool = false,
        allowRemoteRealtimeAudio: Bool = false,
        allowLiveVisionFrames: Bool = false,
        allowFullLiveDrive: Bool = false,
        allowLiveCameraFrames: Bool = false,
        allowLiveTriggers: Bool = false,
        allowArmedExternalActions: Bool = false,
        keepTranscriptsInChat: Bool = true
    ) {
        self.allowLocalAppLaunch = allowLocalAppLaunch
        self.allowLocalURLOpen = allowLocalURLOpen
        self.allowSessionSafeDesktop = allowSessionSafeDesktop
        self.allowSpokenOutput = allowSpokenOutput
        self.allowRemoteRealtimeAudio = allowRemoteRealtimeAudio
        self.allowLiveVisionFrames = allowLiveVisionFrames
        self.allowFullLiveDrive = allowFullLiveDrive
        self.allowLiveCameraFrames = allowLiveCameraFrames
        self.allowLiveTriggers = allowLiveTriggers
        self.allowArmedExternalActions = allowArmedExternalActions
        self.keepTranscriptsInChat = keepTranscriptsInChat
    }
}

/// Numeric cost, queue and latency bounds for a single Live session.
public struct LiveBudgets: Equatable, Hashable, Sendable {
    /// Fast end-of-utterance pause threshold (seconds) before finalizing a spoken phrase.
    public var endpointingPause: TimeInterval
    /// Maximum utterances dispatched to a remote model per Live session (local app opens do not consume this).
    public var maxModelTurnsPerSession: Int
    /// Maximum recent context turns carried across utterances (text-only; zero old images).
    public var maxContextTurns: Int
    /// Maximum characters per retained context turn summary.
    public var maxContextTurnCharacters: Int
    /// Maximum pending remote directives queued at once (newer corrections supersede older ones).
    public var maxQueuedInstructions: Int
    /// Maximum recognizer continuous duration (seconds) before seamless renewal.
    public var recognizerRenewalInterval: TimeInterval

    public init(
        endpointingPause: TimeInterval = 0.32,
        maxModelTurnsPerSession: Int = 40,
        maxContextTurns: Int = 6,
        maxContextTurnCharacters: Int = 240,
        maxQueuedInstructions: Int = 5,
        recognizerRenewalInterval: TimeInterval = 50
    ) {
        self.endpointingPause = max(0.15, min(endpointingPause, 2.0))
        self.maxModelTurnsPerSession = max(1, maxModelTurnsPerSession)
        self.maxContextTurns = max(1, maxContextTurns)
        self.maxContextTurnCharacters = max(60, maxContextTurnCharacters)
        self.maxQueuedInstructions = max(1, maxQueuedInstructions)
        self.recognizerRenewalInterval = max(10, recognizerRenewalInterval)
    }

    public static let `default` = LiveBudgets()
}

// MARK: Separated microphone & work states

/// Live microphone / capture state, strictly independent from what the teammate is currently executing.
public enum LiveMicState: Equatable, Hashable, Sendable {
    case off
    case starting
    case listening
    case muted
    case pausedForHandOver
    case pausedForSpeechOutput
    case permissionDenied(String)
    case error(String)

    public var isCapturingAudio: Bool {
        self == .listening
    }

    public var label: String {
        switch self {
        case .off: "Off"
        case .starting: "Starting…"
        case .listening: "Listening"
        case .muted: "Muted"
        case .pausedForHandOver: "Paused (Handover)"
        case .pausedForSpeechOutput: "Speaking"
        case .permissionDenied: "Mic denied"
        case .error: "Audio issue"
        }
    }
}

/// Live task / execution state, independent from whether the microphone is currently listening.
public enum LiveWorkState: Equatable, Hashable, Sendable {
    case idle
    case launchingApp(String)
    case working(summary: String)
    case waitingApproval(summary: String)
    case interrupted(summary: String)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .launchingApp, .working, .waitingApproval: true
        case .idle, .interrupted, .failed: false
        }
    }

    public var summary: String {
        switch self {
        case .idle: "Ready"
        case let .launchingApp(app): "Opening \(app)…"
        case let .working(summary): summary
        case let .waitingApproval(summary): summary
        case let .interrupted(summary): summary
        case let .failed(reason): reason
        }
    }
}

/// Honest status of the optional Realtime low-latency voice transport vs local-first speech + brain.
public enum LiveRealtimeStatus: Equatable, Hashable, Sendable {
    case localOnly(reason: String)
    case ready(providerName: String, endpointHost: String, model: String)
    case connected(providerName: String, endpointHost: String)
    case disconnected(reason: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var badgeText: String {
        switch self {
        case .localOnly: "Local voice"
        case let .ready(provider, _, _): "Realtime ready (\(provider))"
        case let .connected(provider, _): "Realtime (\(provider))"
        case .disconnected: "Local fallback"
        }
    }
}

/// One concise text-only context turn retained across Live utterances (zero old images).
public struct LiveContextTurn: Equatable, Hashable, Sendable {
    public var utterance: String
    public var outcome: String
    public var appName: String?
    public var wasSuperseded: Bool

    public init(utterance: String, outcome: String, appName: String? = nil, wasSuperseded: Bool = false) {
        self.utterance = utterance
        self.outcome = outcome
        self.appName = appName
        self.wasSuperseded = wasSuperseded
    }
}

/// Ephemeral, teammate-scoped Muster Live session (ADR 0060).
public struct LiveSession: Equatable, Sendable {
    public let id: UUID
    public let agentID: UUID
    public var generation: UInt64
    public var localeIdentifier: String
    /// Teammate's Other apps mode (`Guide`, `Preview`, `Background`, or `nil` for ordinary Chat).
    /// Distinct from `permissions.allowLocalAppLaunch`.
    public var desktopMode: DesktopMode?
    public var permissions: LivePermissions
    public var budgets: LiveBudgets
    public var micState: LiveMicState
    public var workState: LiveWorkState
    public var realtimeStatus: LiveRealtimeStatus
    /// Live frontmost app observed dynamically (never pinned to Quick Ask's initial app).
    public var activeAppName: String?
    /// Transient partial speech preview (memory-only; never persisted).
    public var partialTranscript: String
    /// Concise visual feedback line shown in the floating capsule / island.
    public var statusLine: String
    /// Current model task identifier so interruptions and late callbacks can be fenced cleanly.
    public var activeTaskID: UUID?
    public var activeTaskUtterance: String?
    /// Ambiguous app candidates awaiting a disambiguating choice from the person.
    public var ambiguousAppCandidates: [String]
    public var modelTurnCount: Int
    public var localActionCount: Int
    public var contextWindow: [LiveContextTurn]
    public let startedAt: Date
    /// Live Full Drive sensor and safety indicators (ADR 0061, memory-only).
    public var screenStreamActive: Bool
    public var cameraStreamActive: Bool
    public var triggersActive: Bool
    /// Set when the human moved the mouse, clicked, or pressed keys to take control during Drive.
    public var drivePausedByKillSwitch: Bool
    /// An explicit Pause stays in effect until the person clicks Resume.
    public internal(set) var requiresDriveResume = false
    /// Non-nil while a password manager, Keychain, or security prompt is frontmost.
    public var pausedSensitiveAppName: String?
    /// Explicit single-shot action armed to fire on a local trigger (finger snap / hand gesture).
    public var armedAction: LiveArmedAction?
    /// Requests made while the teammate was busy, in order. They run when it finishes.
    public var queuedInstructions: [String] = []
    /// Last trigger detection note for transient UI feedback.
    public var lastTriggerNotice: String?
    /// Last explicit stop or interruption reason shown in the Live capsule and island.
    public var lastStopReason: String?

    /// True ONLY when Full Live / Drive is explicitly enabled, not paused by kill-switch, and not
    /// blocked by a sensitive app or handover.
    public var isFullLiveDriveActive: Bool {
        permissions.allowFullLiveDrive
            && !drivePausedByKillSwitch
            && pausedSensitiveAppName == nil
            && micState != .pausedForHandOver
            && micState != .off
    }

    public init(
        id: UUID = UUID(),
        agentID: UUID,
        generation: UInt64 = 1,
        localeIdentifier: String = Locale.current.identifier,
        desktopMode: DesktopMode? = .guide,
        permissions: LivePermissions = LivePermissions(),
        budgets: LiveBudgets = .default,
        realtimeStatus: LiveRealtimeStatus = .localOnly(reason: "Using on-device speech recognition and teammate brain."),
        activeAppName: String? = nil,
        startedAt: Date = .now
    ) {
        self.id = id
        self.agentID = agentID
        self.generation = generation
        self.localeIdentifier = localeIdentifier
        self.desktopMode = desktopMode
        self.permissions = permissions
        self.budgets = budgets
        self.micState = .starting
        self.workState = .idle
        self.realtimeStatus = realtimeStatus
        self.activeAppName = activeAppName
        self.partialTranscript = ""
        self.statusLine = "Listening"
        self.activeTaskID = nil
        self.activeTaskUtterance = nil
        self.ambiguousAppCandidates = []
        self.modelTurnCount = 0
        self.localActionCount = 0
        self.contextWindow = []
        self.startedAt = startedAt
        self.screenStreamActive = false
        self.cameraStreamActive = false
        self.triggersActive = false
        self.drivePausedByKillSwitch = false
        self.pausedSensitiveAppName = nil
        self.armedAction = nil
        self.lastTriggerNotice = nil
    }

    /// Appends a bounded text-only turn summary to the rolling Live context window.
    public mutating func recordContext(_ turn: LiveContextTurn) {
        let cap = budgets.maxContextTurnCharacters
        let clipped = LiveContextTurn(
            utterance: String(turn.utterance.prefix(cap)),
            outcome: String(turn.outcome.prefix(cap)),
            appName: turn.appName,
            wasSuperseded: turn.wasSuperseded
        )
        contextWindow.append(clipped)
        if contextWindow.count > budgets.maxContextTurns {
            contextWindow.removeFirst(contextWindow.count - budgets.maxContextTurns)
        }
    }
}

// MARK: Monotonic zero-content latency metrics

/// Source of a latency measurement so simulated, synthetic test-audio and real live-mic runs
/// are always reported separately (Spec 0005).
public enum LiveLatencySource: String, Codable, Equatable, Hashable, Sendable {
    case simulated
    case testAudio
    case disposableAppWorkspace
    case liveMic
}

public enum LiveLatencyKind: String, Codable, Equatable, Hashable, Sendable {
    case localOpenApp
    case localSwitchApp
    case localOpenURL
    case localInterrupt
    case localClose
    case remoteFirstEffect
}

/// Content-free monotonic timing sample (zero transcripts, zero app contents, zero secrets).
public struct LiveLatencySample: Codable, Equatable, Sendable {
    public var kind: LiveLatencyKind
    public var source: LiveLatencySource
    public var coldStart: Bool
    public var endpointingMs: Double
    public var transcriptionMs: Double
    public var decisionMs: Double
    public var dispatchMs: Double
    public var confirmationMs: Double
    public var totalMs: Double
    public var succeeded: Bool
    public var errorKind: String?

    public init(
        kind: LiveLatencyKind,
        source: LiveLatencySource,
        coldStart: Bool,
        endpointingMs: Double = 0,
        transcriptionMs: Double = 0,
        decisionMs: Double = 0,
        dispatchMs: Double = 0,
        confirmationMs: Double = 0,
        totalMs: Double,
        succeeded: Bool,
        errorKind: String? = nil
    ) {
        self.kind = kind
        self.source = source
        self.coldStart = coldStart
        self.endpointingMs = max(0, endpointingMs)
        self.transcriptionMs = max(0, transcriptionMs)
        self.decisionMs = max(0, decisionMs)
        self.dispatchMs = max(0, dispatchMs)
        self.confirmationMs = max(0, confirmationMs)
        self.totalMs = max(0, totalMs)
        self.succeeded = succeeded
        self.errorKind = errorKind
    }
}

/// Aggregated percentile report over zero-content latency samples.
public struct LiveLatencySummary: Equatable, Sendable {
    public var count: Int
    public var successCount: Int
    public var errorCount: Int
    public var minMs: Double
    public var p50Ms: Double
    public var p95Ms: Double
    public var maxMs: Double
    public var meanDecisionMs: Double
    public var meanDispatchMs: Double
    public var meanConfirmationMs: Double

    public static func compute(from samples: [LiveLatencySample]) -> LiveLatencySummary {
        guard !samples.isEmpty else {
            return LiveLatencySummary(
                count: 0, successCount: 0, errorCount: 0,
                minMs: 0, p50Ms: 0, p95Ms: 0, maxMs: 0,
                meanDecisionMs: 0, meanDispatchMs: 0, meanConfirmationMs: 0
            )
        }
        let totals = samples.map(\.totalMs).sorted()
        let ok = samples.filter(\.succeeded).count
        let err = samples.count - ok
        func percentile(_ p: Double) -> Double {
            guard !totals.isEmpty else { return 0 }
            let idx = min(totals.count - 1, max(0, Int(ceil(p * Double(totals.count))) - 1))
            return totals[idx]
        }
        let n = Double(samples.count)
        return LiveLatencySummary(
            count: samples.count,
            successCount: ok,
            errorCount: err,
            minMs: totals.first ?? 0,
            p50Ms: percentile(0.50),
            p95Ms: percentile(0.95),
            maxMs: totals.last ?? 0,
            meanDecisionMs: samples.map(\.decisionMs).reduce(0, +) / n,
            meanDispatchMs: samples.map(\.dispatchMs).reduce(0, +) / n,
            meanConfirmationMs: samples.map(\.confirmationMs).reduce(0, +) / n
        )
    }
}

/// Content-free ring buffer of Live latency samples using monotonic nanosecond timestamps.
public final class LiveLatencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [LiveLatencySample] = []
    private let limit: Int

    public init(limit: Int = 500) {
        self.limit = max(30, limit)
    }

    public static func monotonicNanos() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    public static func millis(from startNanos: UInt64, to endNanos: UInt64) -> Double {
        guard endNanos >= startNanos else { return 0 }
        return Double(endNanos - startNanos) / 1_000_000.0
    }

    public func record(_ sample: LiveLatencySample) {
        lock.withLock {
            samples.append(sample)
            if samples.count > limit {
                samples.removeFirst(samples.count - limit)
            }
        }
    }

    public func allSamples() -> [LiveLatencySample] {
        lock.withLock { samples }
    }

    public func summary(
        kind: LiveLatencyKind? = nil,
        source: LiveLatencySource? = nil,
        coldStart: Bool? = nil
    ) -> LiveLatencySummary {
        let filtered = lock.withLock {
            samples.filter { sample in
                if let kind, sample.kind != kind { return false }
                if let source, sample.source != source { return false }
                if let coldStart, sample.coldStart != coldStart { return false }
                return true
            }
        }
        return LiveLatencySummary.compute(from: filtered)
    }

    public func clear() {
        lock.withLock { samples.removeAll() }
    }
}

extension LivePermissions {
    /// Resolve the visible session choices. Hidden controls cannot grant additional access.
    public func forLiveSetup(mode: DesktopMode?, computerUse: Bool, spoken: Bool, realtime: Bool) -> Self {
        let drive = computerUse && mode == .drive && allowFullLiveDrive
        return LivePermissions(
            allowLocalAppLaunch: computerUse && (allowLocalAppLaunch || drive),
            allowLocalURLOpen: computerUse && (allowLocalURLOpen || drive),
            allowSessionSafeDesktop: computerUse && mode != nil && (allowSessionSafeDesktop || drive),
            allowSpokenOutput: spoken,
            allowRemoteRealtimeAudio: realtime && allowRemoteRealtimeAudio,
            allowLiveVisionFrames: drive && allowLiveVisionFrames,
            allowFullLiveDrive: drive,
            allowLiveCameraFrames: drive && allowLiveCameraFrames,
            allowLiveTriggers: drive && allowLiveTriggers,
            allowArmedExternalActions: drive && allowLiveTriggers && allowArmedExternalActions
        )
    }
}

extension LiveReadinessReport {
    public func missingForLive(drive: Bool, camera: Bool) -> [String] {
        var missing = drive ? missingForFullLiveDrive : missingForStandardLive
        if drive && camera && !cameraAuthorized { missing.append("Camera") }
        return missing
    }
}
