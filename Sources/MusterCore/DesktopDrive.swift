import Foundation

/// Experimental Drive mode guard, interruption handling and held-input cleanup (Phase 6, ADR 0059).
/// Disabled by default and never an automatic fallback from Background. Requires explicit per-session
/// opt-in, exclusive desktop ownership, visible status and armed stop controls before posting any event.

public enum DriveInterruptReason: String, Equatable, Sendable {
    case humanPointerInput
    case humanKeyboardInput
    case unexpectedFocusChange
    case sensitiveAppActive
    case systemSleep
    case screenLocked
    case permissionLost
    case emergencyStop
    case sessionClosed
}

/// Magic 64-bit value stamped into `CGEventField.eventSourceUserData` on every `CGEvent`
/// synthesized by Muster Drive so the global kill-switch monitor distinguishes Muster's own
/// events from real human pointer/keyboard input (ADR 0061).
public enum DriveSyntheticEventTag {
    /// ASCII "MUSTERDR" (`0x4D55_5354_4552_4452`).
    public static let musterMagic: Int64 = 0x4D55_5354_4552_4452

    public static func isSynthetic(userData: Int64) -> Bool {
        userData == musterMagic
    }
}

/// Non-sensitive ergonomic cursor speed preset for Full Live / Drive pointer motion.
public enum DriveCursorSpeed: String, CaseIterable, Identifiable, Codable, Sendable {
    case gentle
    case normal
    case fast

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gentle: "Gentle"
        case .normal: "Normal"
        case .fast: "Fast"
        }
    }

    public var moveSteps: Int {
        switch self {
        case .gentle: 8
        case .normal: 4
        case .fast: 1
        }
    }

    public var clickApproachSteps: Int {
        switch self {
        case .gentle: 6
        case .normal: 3
        case .fast: 1
        }
    }

    public var smooth: Bool { self != .fast }
}

/// Non-sensitive ergonomic quiet period before movement accumulation resets after a pause.
public enum DriveQuietPeriod: String, CaseIterable, Identifiable, Codable, Sendable {
    case short
    case normal
    case long

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .short: "Short (0.8s)"
        case .normal: "Normal (1.5s)"
        case .long: "Long (3.0s)"
        }
    }

    public var seconds: TimeInterval {
        switch self {
        case .short: 0.8
        case .normal: 1.5
        case .long: 3.0
        }
    }
}

/// Non-sensitive ergonomic Drive UI preferences stored in `UserDefaults`.
/// Sensitive permissions (`allowFullLiveDrive`, `allowLiveVisionFrames`, etc.) NEVER live here.
public enum DrivePreferences {
    public static let cursorSpeedKey = "MusterDrive.cursorSpeed"
    public static let quietPeriodKey = "MusterDrive.quietPeriod"
    public static let showScreenGlowKey = "MusterDrive.showScreenGlow"

    public static var cursorSpeed: DriveCursorSpeed {
        get {
            guard let raw = UserDefaults.standard.string(forKey: cursorSpeedKey),
                  let parsed = DriveCursorSpeed(rawValue: raw)
            else { return .normal }
            return parsed
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: cursorSpeedKey) }
    }

    public static var quietPeriod: DriveQuietPeriod {
        get {
            guard let raw = UserDefaults.standard.string(forKey: quietPeriodKey),
                  let parsed = DriveQuietPeriod(rawValue: raw)
            else { return .normal }
            return parsed
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: quietPeriodKey) }
    }

    public static var showScreenGlow: Bool {
        get {
            if UserDefaults.standard.object(forKey: showScreenGlowKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: showScreenGlowKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: showScreenGlowKey) }
    }
}

public enum DriveInputEvent: Equatable, Sendable {
    case modifierDown(keyCode: UInt16)
    case modifierUp(keyCode: UInt16)
    case mouseMove(x: Double, y: Double)
    case mouseDown(x: Double, y: Double)
    case mouseDrag(x: Double, y: Double)
    case mouseUp(x: Double, y: Double)
    case rightMouseDown(x: Double, y: Double)
    case rightMouseUp(x: Double, y: Double)
    case scroll(x: Double, y: Double, deltaX: Int32, deltaY: Int32)
    case keyPress(keyCode: UInt16)
    case typeText(String)
}

/// Live on-screen synthetic cursor state rendered by `DriveCursorOverlayPanel` (ADR 0061).
public struct DriveCursorIndicator: Equatable, Sendable {
    public var agentID: UUID
    public var x: Double
    public var y: Double
    public var label: String
    public var isClicking: Bool
    public var updatedAt: Date

    public init(
        agentID: UUID,
        x: Double,
        y: Double,
        label: String,
        isClicking: Bool = false,
        updatedAt: Date = .now
    ) {
        self.agentID = agentID
        self.x = x
        self.y = y
        self.label = label
        self.isClicking = isClicking
        self.updatedAt = updatedAt
    }
}

/// What Drive is doing right now, which decides whose input counts as taking control.
public enum DriveEngagement: Equatable, Sendable {
    /// Drive is not using the Mac: the person moves the pointer freely.
    case idle
    /// An armed action waits for its trigger.
    case armed
    /// The teammate has used Drive in this turn and may act again at any moment.
    case betweenSteps
    /// A step is running or waiting its turn.
    case acting
}

/// Tells the person's pointer and keyboard input from Muster's own while Drive is engaged.
/// It adds up the distance each human event reports, so a slow movement still counts and the
/// distance Muster itself moved the pointer never does.
public struct DriveTakeoverDetector: Equatable, Sendable {
    public enum Input: Equatable, Sendable {
        case pointerMoved(deltaX: Double, deltaY: Double)
        case pointerPressed
        case keyPressed

        public var isMovement: Bool {
            if case .pointerMoved = self { return true }
            return false
        }
    }

    /// Distance (points) before movement counts as taking control.
    public static let movementThreshold: Double = 6
    /// A pause this long ends a movement, so table bumps do not add up over minutes.
    public static let movementPause: TimeInterval = 1

    private var travelX: Double = 0
    private var travelY: Double = 0
    private var lastMoveAt: Date?

    public init() {}

    public mutating func reset() { self = Self() }

    /// Returns why Drive must stop, or `nil` when this input is Muster's own or not a takeover.
    public mutating func record(_ input: Input, userData: Int64, at now: Date) -> DriveInterruptReason? {
        guard !DriveSyntheticEventTag.isSynthetic(userData: userData) else { return nil }
        switch input {
        case .pointerPressed:
            return .humanPointerInput
        case .keyPressed:
            return .humanKeyboardInput
        case let .pointerMoved(deltaX, deltaY):
            if let lastMoveAt, now.timeIntervalSince(lastMoveAt) > Self.movementPause { reset() }
            lastMoveAt = now
            travelX += deltaX
            travelY += deltaY
            return hypot(travelX, travelY) >= Self.movementThreshold ? .humanPointerInput : nil
        }
    }
}

/// Low-level physical input sink abstraction so mid-drag interruption and modifier cleanup are
/// tested deterministically offline without posting real `CGEvent`s in CI.
public protocol DriveInputSink: Sendable {
    func isAccessibilityTrusted() -> Bool
    func currentForegroundTarget() -> DesktopTarget?
    func post(_ event: DriveInputEvent) async throws
}

/// Default unavailable sink: keeps physical input unavailable until live interruption verification passes (ADR 0059).
public struct UnavailableDriveInputSink: DriveInputSink {
    public init() {}
    public func isAccessibilityTrusted() -> Bool { false }
    public func currentForegroundTarget() -> DesktopTarget? { nil }
    public func post(_ event: DriveInputEvent) async throws {
        throw DesktopError.unsupportedCapability("experimental Drive physical input is disabled by default")
    }
}

public struct DrivePreconditions: Equatable, Sendable {
    public var experimentalEnabled: Bool
    public var perSessionOptIn: Bool
    public var exclusiveDesktopOwnership: Bool
    public var visibleStatusShown: Bool
    public var stopControlsArmed: Bool

    public init(
        experimentalEnabled: Bool = false,
        perSessionOptIn: Bool = false,
        exclusiveDesktopOwnership: Bool = false,
        visibleStatusShown: Bool = false,
        stopControlsArmed: Bool = false
    ) {
        self.experimentalEnabled = experimentalEnabled
        self.perSessionOptIn = perSessionOptIn
        self.exclusiveDesktopOwnership = exclusiveDesktopOwnership
        self.visibleStatusShown = visibleStatusShown
        self.stopControlsArmed = stopControlsArmed
    }

    public var firstMissingRequirement: String? {
        if !experimentalEnabled { return "Experimental Drive is disabled by default." }
        if !perSessionOptIn { return "Drive requires explicit per-session opt-in." }
        if !exclusiveDesktopOwnership { return "Drive requires exclusive desktop ownership." }
        if !visibleStatusShown { return "Drive requires visible on-screen status before posting input." }
        if !stopControlsArmed { return "Drive requires armed stop controls before posting input." }
        return nil
    }
}

public struct DriveRunReport: Equatable, Sendable {
    public var outcome: DesktopOutcome
    public var postedEvents: [DriveInputEvent]
    public var cleanupEvents: [DriveInputEvent]
    public var discardedQueuedCount: Int
    public var interruptReason: DriveInterruptReason?
    public var stopLatencySeconds: TimeInterval?

    public init(
        outcome: DesktopOutcome,
        postedEvents: [DriveInputEvent],
        cleanupEvents: [DriveInputEvent],
        discardedQueuedCount: Int,
        interruptReason: DriveInterruptReason? = nil,
        stopLatencySeconds: TimeInterval? = nil
    ) {
        self.outcome = outcome
        self.postedEvents = postedEvents
        self.cleanupEvents = cleanupEvents
        self.discardedQueuedCount = discardedQueuedCount
        self.interruptReason = interruptReason
        self.stopLatencySeconds = stopLatencySeconds
    }
}

/// Guards a single foreground Drive sequence: validates foreground target, permissions and
/// interruption before every event, discards queued events on stop, and guarantees release of
/// every held mouse button and modifier key on every exit path (Phase 6, ADR 0059).
@MainActor
public final class DriveSessionGuard {
    public let sink: any DriveInputSink
    private let clock: @Sendable () -> Date

    public private(set) var activeInterrupt: DriveInterruptReason?
    public private(set) var interruptRequestedAt: Date?
    /// Counts every interruption and is never reset, so a sequence authorized before one can tell
    /// that it happened even if Drive was resumed or another sequence ran in between.
    public private(set) var interruptEpoch: UInt64 = 0
    public private(set) var heldModifiers: [UInt16] = []
    public private(set) var heldMousePoint: (x: Double, y: Double)?
    public private(set) var heldRightMousePoint: (x: Double, y: Double)?
    public private(set) var isExecuting: Bool = false
    /// True when a button or key could not be let go, as when Accessibility was revoked mid-step.
    public var hasUnreleasedInput: Bool {
        heldMousePoint != nil || heldRightMousePoint != nil || !heldModifiers.isEmpty
    }

    public init(
        sink: any DriveInputSink = UnavailableDriveInputSink(),
        clock: @escaping @Sendable () -> Date = { .now }
    ) {
        self.sink = sink
        self.clock = clock
    }

    /// Signals an immediate interruption (human input, sleep, lock, focus loss or emergency stop).
    public func interrupt(reason: DriveInterruptReason) {
        interruptEpoch &+= 1
        if activeInterrupt == nil {
            activeInterrupt = reason
            interruptRequestedAt = clock()
        }
    }

    /// Clears a prior interrupt marker when starting a freshly authorized Drive turn.
    public func clearInterrupt() {
        activeInterrupt = nil
        interruptRequestedAt = nil
    }

    /// Executes an approved sequence of physical input events under Drive preconditions.
    /// Guarantees held mouse buttons and modifiers are released on every exit path.
    public func runSequence(
        _ events: [DriveInputEvent],
        boundTarget: DesktopTarget,
        preconditions: DrivePreconditions
    ) async -> DriveRunReport {
        await runInternal(
            events,
            boundTarget: boundTarget,
            sensitiveAppCheck: nil,
            refusal: nil,
            authorizedEpoch: nil,
            preconditions: preconditions,
            onCursorEvent: nil
        )
    }

    /// Executes a guarded Full Live Drive sequence across the live desktop (ADR 0061).
    /// Unlike `runSequence`, Full Live may operate across apps opened during the session,
    /// while STILL enforcing all five preconditions, Accessibility trust, sensitive-app blocking
    /// (password managers, Keychain, SecurityAgent), instant human kill-switch interruption, and
    /// guaranteed held-button / modifier cleanup before EVERY individual event.
    /// `authorizedEpoch` is the `interruptEpoch` read when the step was authorized: any
    /// interruption since then, even while it waited its turn, discards the whole sequence.
    /// `refusal` names why an event may not be posted where it would land (Muster's own windows).
    public func runFullLiveSequence(
        _ events: [DriveInputEvent],
        preconditions: DrivePreconditions,
        authorizedEpoch: UInt64? = nil,
        sensitiveAppCheck: @escaping @MainActor () -> String?,
        refusal: (@MainActor (DriveInputEvent) -> String?)? = nil,
        onCursorEvent: (@MainActor (_ x: Double, _ y: Double, _ isClicking: Bool) -> Void)? = nil
    ) async -> DriveRunReport {
        await runInternal(
            events,
            boundTarget: nil,
            sensitiveAppCheck: sensitiveAppCheck,
            refusal: refusal,
            authorizedEpoch: authorizedEpoch,
            preconditions: preconditions,
            onCursorEvent: onCursorEvent
        )
    }

    private func runInternal(
        _ events: [DriveInputEvent],
        boundTarget: DesktopTarget?,
        sensitiveAppCheck: (@MainActor () -> String?)?,
        refusal: (@MainActor (DriveInputEvent) -> String?)?,
        authorizedEpoch: UInt64?,
        preconditions: DrivePreconditions,
        onCursorEvent: (@MainActor (_ x: Double, _ y: Double, _ isClicking: Bool) -> Void)?
    ) async -> DriveRunReport {
        if let missing = preconditions.firstMissingRequirement {
            return DriveRunReport(
                outcome: .unsupported(capability: "experimental Drive", reason: missing),
                postedEvents: [],
                cleanupEvents: [],
                discardedQueuedCount: events.count
            )
        }
        guard sink.isAccessibilityTrusted() else {
            return DriveRunReport(
                outcome: .denied(reason: "Accessibility permission is required for Drive."),
                postedEvents: [],
                cleanupEvents: [],
                discardedQueuedCount: events.count
            )
        }

        if let authorizedEpoch, authorizedEpoch != interruptEpoch {
            return DriveRunReport(
                outcome: .cancelled(reason: "Drive was stopped before this step ran.", mayHaveCompleted: false),
                postedEvents: [],
                cleanupEvents: [],
                discardedQueuedCount: events.count
            )
        }
        // Refuse the whole sequence up front when any part of it is not allowed.
        if let refusal, let reason = events.lazy.compactMap({ refusal($0) }).first {
            return DriveRunReport(
                outcome: .denied(reason: reason),
                postedEvents: [],
                cleanupEvents: [],
                discardedQueuedCount: events.count
            )
        }

        activeInterrupt = nil
        interruptRequestedAt = nil
        let startEpoch = interruptEpoch
        isExecuting = true
        defer { isExecuting = false }
        var posted: [DriveInputEvent] = []
        var cleanup: [DriveInputEvent] = []

        /// Lets go of everything held. What cannot be posted stays held, so it is neither reported
        /// as released nor forgotten: the next sequence lets go of it before doing anything.
        func releaseHeldInput() async {
            func release(_ event: DriveInputEvent) async -> Bool {
                guard (try? await sink.post(event)) != nil else { return false }
                cleanup.append(event)
                return true
            }
            if let point = heldMousePoint, await release(.mouseUp(x: point.x, y: point.y)) { heldMousePoint = nil }
            if let point = heldRightMousePoint, await release(.rightMouseUp(x: point.x, y: point.y)) { heldRightMousePoint = nil }
            for keyCode in heldModifiers.reversed() where await release(.modifierUp(keyCode: keyCode)) {
                heldModifiers.removeAll { $0 == keyCode }
            }
        }

        await releaseHeldInput()
        guard !hasUnreleasedInput else {
            return DriveRunReport(
                outcome: .unknown(reason: "A button or key from an earlier step is still held.", mayHaveCompleted: false),
                postedEvents: [],
                cleanupEvents: cleanup,
                discardedQueuedCount: events.count
            )
        }

        for (index, event) in events.enumerated() {
            // Check interruption, permission, sensitive app, and foreground target BEFORE every single event.
            // The epoch also catches an interruption whose marker a quick resume already cleared.
            if let reason = activeInterrupt ?? (interruptEpoch != startEpoch ? .emergencyStop : nil) {
                await releaseHeldInput()
                let stopLatency = interruptRequestedAt.map { max(0, clock().timeIntervalSince($0)) }
                return DriveRunReport(
                    outcome: .cancelled(
                        reason: "Drive interrupted (\(reason.rawValue)).",
                        mayHaveCompleted: !posted.isEmpty
                    ),
                    postedEvents: posted,
                    cleanupEvents: cleanup,
                    discardedQueuedCount: events.count - index,
                    interruptReason: reason,
                    stopLatencySeconds: stopLatency
                )
            }
            guard !Task.isCancelled else {
                await releaseHeldInput()
                return DriveRunReport(
                    outcome: .cancelled(reason: "Drive task cancelled.", mayHaveCompleted: !posted.isEmpty),
                    postedEvents: posted,
                    cleanupEvents: cleanup,
                    discardedQueuedCount: events.count - index,
                    interruptReason: .emergencyStop
                )
            }
            guard sink.isAccessibilityTrusted() else {
                interrupt(reason: .permissionLost)
                await releaseHeldInput()
                return DriveRunReport(
                    outcome: .cancelled(reason: "Accessibility permission revoked during Drive.", mayHaveCompleted: !posted.isEmpty),
                    postedEvents: posted,
                    cleanupEvents: cleanup,
                    discardedQueuedCount: events.count - index,
                    interruptReason: .permissionLost,
                    stopLatencySeconds: 0
                )
            }
            if let sensitiveApp = sensitiveAppCheck?() {
                interrupt(reason: .sensitiveAppActive)
                await releaseHeldInput()
                return DriveRunReport(
                    outcome: .handOverRequired(reason: "Drive paused for privacy: \(sensitiveApp) is active.", appName: sensitiveApp),
                    postedEvents: posted,
                    cleanupEvents: cleanup,
                    discardedQueuedCount: events.count - index,
                    interruptReason: .sensitiveAppActive,
                    stopLatencySeconds: 0
                )
            }
            if let reason = refusal?(event) {
                await releaseHeldInput()
                return DriveRunReport(
                    outcome: .denied(reason: reason),
                    postedEvents: posted,
                    cleanupEvents: cleanup,
                    discardedQueuedCount: events.count - index
                )
            }
            if let boundTarget, sink.currentForegroundTarget() != boundTarget {
                interrupt(reason: .unexpectedFocusChange)
                await releaseHeldInput()
                return DriveRunReport(
                    outcome: .cancelled(reason: "Foreground window changed during Drive.", mayHaveCompleted: !posted.isEmpty),
                    postedEvents: posted,
                    cleanupEvents: cleanup,
                    discardedQueuedCount: events.count - index,
                    interruptReason: .unexpectedFocusChange,
                    stopLatencySeconds: 0
                )
            }

            do {
                try await sink.post(event)
                posted.append(event)
                switch event {
                case let .modifierDown(code):
                    if !heldModifiers.contains(code) { heldModifiers.append(code) }
                case let .modifierUp(code):
                    heldModifiers.removeAll { $0 == code }
                case let .mouseMove(x, y):
                    onCursorEvent?(x, y, false)
                case let .mouseDown(x, y):
                    heldMousePoint = (x, y)
                    onCursorEvent?(x, y, true)
                case let .mouseDrag(x, y):
                    heldMousePoint = (x, y)
                    onCursorEvent?(x, y, true)
                case let .mouseUp(x, y):
                    heldMousePoint = nil
                    onCursorEvent?(x, y, false)
                case let .rightMouseDown(x, y):
                    heldRightMousePoint = (x, y)
                    onCursorEvent?(x, y, true)
                case let .rightMouseUp(x, y):
                    heldRightMousePoint = nil
                    onCursorEvent?(x, y, false)
                case let .scroll(x, y, _, _):
                    onCursorEvent?(x, y, false)
                case .keyPress, .typeText:
                    break
                }
            } catch {
                await releaseHeldInput()
                return DriveRunReport(
                    outcome: .unknown(reason: error.localizedDescription, mayHaveCompleted: !posted.isEmpty),
                    postedEvents: posted,
                    cleanupEvents: cleanup,
                    discardedQueuedCount: events.count - index - 1
                )
            }
        }

        // Release any lingering held input on normal exit too.
        await releaseHeldInput()
        return DriveRunReport(
            outcome: .verified(detail: "Drive sequence completed (\(posted.count) events).", postObservation: nil),
            postedEvents: posted,
            cleanupEvents: cleanup,
            discardedQueuedCount: 0
        )
    }
}
