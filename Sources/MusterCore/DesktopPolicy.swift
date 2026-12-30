import Foundation

/// Policy rules, budgets, session state and approval validation for Other apps (ADR 0058).
/// All time and deadline checks use an injected clock and deadline waiter so tests can verify
/// staleness, timeouts and budget exhaustion deterministically without sleeping.

// MARK: Budgets and deadline waiting

/// Suspends until `deadline` according to the injected clock (or returns early on cancellation).
public typealias DesktopDeadlineWait = @Sendable (Date) async -> Void

/// Initial numeric limits enforced across a desktop session (ADR 0058).
public struct DesktopBudgets: Codable, Equatable, Sendable {
    public var maxObservationsPerSession: Int
    public var maxActionsPerSession: Int
    public var maxReadRetries: Int
    /// Post-dispatch retries stay 0: never blindly replay an action that may have taken effect.
    public var maxPostDispatchRetries: Int
    public var maxSessionDuration: TimeInterval
    public var observationMaxAge: TimeInterval
    /// Maximum backend wait for one observe, capture, revalidation or execute call.
    /// Distinct from human approval wait time, which is bounded by `observationMaxAge` and `maxSessionDuration`.
    public var operationTimeout: TimeInterval
    public var maxTreeDepth: Int
    public var maxNodeCount: Int
    public var maxOutlineCharacters: Int
    public var maxCaptureImagesPerAnswer: Int
    public var maxCaptureDimension: Int
    public var maxCaptureBytes: Int

    public init(
        maxObservationsPerSession: Int = 24,
        maxActionsPerSession: Int = 12,
        maxReadRetries: Int = 1,
        maxPostDispatchRetries: Int = 0,
        maxSessionDuration: TimeInterval = 300,
        observationMaxAge: TimeInterval = 30,
        operationTimeout: TimeInterval = 15,
        maxTreeDepth: Int = 48,
        maxNodeCount: Int = 2_400,
        maxOutlineCharacters: Int = DesktopOutput.limit,
        maxCaptureImagesPerAnswer: Int = 4,
        maxCaptureDimension: Int = 1_568,
        maxCaptureBytes: Int = 1_500_000
    ) {
        self.maxObservationsPerSession = maxObservationsPerSession
        self.maxActionsPerSession = maxActionsPerSession
        self.maxReadRetries = maxReadRetries
        self.maxPostDispatchRetries = max(0, min(0, maxPostDispatchRetries))
        self.maxSessionDuration = maxSessionDuration
        self.observationMaxAge = observationMaxAge
        self.operationTimeout = operationTimeout
        self.maxTreeDepth = maxTreeDepth
        self.maxNodeCount = maxNodeCount
        self.maxOutlineCharacters = maxOutlineCharacters
        self.maxCaptureImagesPerAnswer = maxCaptureImagesPerAnswer
        self.maxCaptureDimension = maxCaptureDimension
        self.maxCaptureBytes = maxCaptureBytes
    }

    public static let initial = DesktopBudgets()
}

// MARK: Approval binding

/// Ties one user approval strictly to a session, teammate, target, generation, operation and payload.
public struct DesktopApprovalBinding: Equatable, Hashable, Sendable {
    public var approvalID: UUID
    public var sessionID: UUID
    public var agentID: UUID
    public var target: DesktopTarget
    public var generation: DesktopSnapshotGeneration
    public var operation: DesktopOperationKind
    public var payloadDigest: String
    public var approvedAt: Date

    public init(
        approvalID: UUID,
        sessionID: UUID,
        agentID: UUID,
        target: DesktopTarget,
        generation: DesktopSnapshotGeneration,
        operation: DesktopOperationKind,
        payloadDigest: String,
        approvedAt: Date
    ) {
        self.approvalID = approvalID
        self.sessionID = sessionID
        self.agentID = agentID
        self.target = target
        self.generation = generation
        self.operation = operation
        self.payloadDigest = payloadDigest
        self.approvedAt = approvedAt
    }

    public static func matching(
        _ request: DesktopOperationRequest,
        approvalID: UUID = UUID(),
        agentID: UUID,
        approvedAt: Date
    ) -> DesktopApprovalBinding {
        DesktopApprovalBinding(
            approvalID: approvalID,
            sessionID: request.sessionID,
            agentID: agentID,
            target: request.target,
            generation: request.generation,
            operation: request.operation,
            payloadDigest: request.payloadDigest,
            approvedAt: approvedAt
        )
    }

    public func matches(_ request: DesktopOperationRequest, session: DesktopSession) -> Bool {
        sessionID == session.id
            && agentID == session.agentID
            && target == request.target
            && generation == request.generation
            && operation == request.operation
            && payloadDigest == request.payloadDigest
    }
}

// MARK: Session state

/// One desktop session bound to one teammate, answer, backend, mode and target window.
public struct DesktopSession: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case active
        case suspendedForHandOver(reason: String)
        case stopped(reason: String)
        case expired(reason: String)

        public var isActive: Bool {
            if case .active = self { return true }
            return false
        }
    }

    public var id: UUID
    public var agentID: UUID
    public var answerID: UUID
    public var backend: DesktopBackendKind
    public var mode: DesktopMode
    public var boundTarget: DesktopTarget?
    public var startedAt: Date
    public var state: State
    public var observationCount: Int
    public var actionCount: Int
    public var readRetryCount: Int
    public var captureCount: Int
    public var latestObservation: DesktopObservation?
    public var captureConsent: DesktopCaptureConsent
    public var consumedApprovalIDs: Set<UUID>

    public init(
        id: UUID = UUID(),
        agentID: UUID,
        answerID: UUID,
        backend: DesktopBackendKind,
        mode: DesktopMode = .guide,
        boundTarget: DesktopTarget? = nil,
        startedAt: Date
    ) {
        self.id = id
        self.agentID = agentID
        self.answerID = answerID
        self.backend = backend
        self.mode = mode
        self.boundTarget = boundTarget
        self.startedAt = startedAt
        self.state = .active
        self.observationCount = 0
        self.actionCount = 0
        self.readRetryCount = 0
        self.captureCount = 0
        self.latestObservation = nil
        self.captureConsent = DesktopCaptureConsent()
        self.consumedApprovalIDs = []
    }
}

// MARK: Pure policy helpers

public enum DesktopPolicy {
    /// Explicit read-only tool allowlist for Guide and Preview modes (ADR 0058).
    /// Anything not listed — including every connector, `use_connector_tool`, `ask_teammate`,
    /// workspace writes, commands, web reads, desktop mutations, vault fills, drafts, Mac/Google
    /// writes, Daytona, routines and memory mutations — fails closed at dispatch.
    public static let readOnlyAllowedTools: Set<String> = [
        "list_open_apps",
        "look_at_app",
        "point_at_control",
        "preview_action",
        "capture_window",
        "hand_over",
        "list_files",
        "find_files",
        "read_file",
        "search_files",
        "read_git",
        "read_output",
        "job_list",
        "job_output",
        "list_routines",
        "use_skill",
        "read_skill_file",
        "calendar_events",
        "list_reminders",
        "find_contact",
        "gmail_search",
        "gmail_read",
        "gcal_events",
        "drive_search",
        "drive_read",
        "docs_read",
        "sheets_read",
        "list_logins",
        "list_cards",
        "list_addresses",
        "tool_search",
        "connector_tool_details",
        "ask_choices",
        "show_table",
        "show_chart",
        "show_document",
    ]

    /// Whether a tool may be dispatched while a teammate is in `mode`.
    /// Enforces zero mutation in Guide and Preview across all tools, connectors and handoffs.
    public static func isToolAllowedInMode(_ toolName: String, isConnector: Bool, mode: DesktopMode) -> Bool {
        guard !mode.allowsMutation else { return true }
        if isConnector { return false }
        return readOnlyAllowedTools.contains(toolName)
    }

    /// Plain explanation returned to the model when a mutating tool is blocked in Guide or Preview.
    public static func modeRefusalMessage(tool: String, mode: DesktopMode) -> String {
        "\(mode.displayName) mode is read-only and cannot run `\(tool)`. Explain or preview the step without making changes, or ask the person to switch modes explicitly."
    }
}

// MARK: Session controller

/// Coordinates desktop sessions, read/capture/action budgets, target binding, approval verification,
/// operation deadlines and global handover suspension (ADR 0058).
@MainActor
public final class DesktopSessionController {
    public let observer: any DesktopObserver
    public let capturer: any DesktopCapturer
    public let executor: any DesktopExecutor
    public let budgets: DesktopBudgets
    private let clock: @Sendable () -> Date
    private let waitUntil: DesktopDeadlineWait
    private let isEnabled: () -> Bool
    /// Live target check invoked after approval and before dispatch. Required for mutations (fail closed if nil).
    private let revalidateTarget: (@Sendable (DesktopTarget) async -> DesktopTarget?)?

    public private(set) var sessions: [UUID: DesktopSession] = [:]
    private var activeSessionByAgent: [UUID: UUID] = [:]
    private var activeHandOverSessions: Set<UUID> = []
    /// Exclusive per-session token for an active mutating operation, preventing concurrent approval races.
    private var inFlightOperations: [UUID: UUID] = [:]
    /// Monotonic crew-wide generation bumped on every handover entry/exit and emergency stop so
    /// in-flight observations, captures and pending approvals started before a takeover are
    /// actively cancelled and dropped even if they finish after resume (ADR 0025, ADR 0058).
    public private(set) var takeoverEpoch: UInt64 = 0
    /// Active cancellers for suspended async work (`observe`, `capture`, `revalidateTarget`, `execute`),
    /// allowing immediate cancellation across the crew on handover or session stop.
    private var inFlightWorkCancellers: [UUID: (sessionID: UUID?, cancel: () -> Void)] = [:]

    public init(
        observer: any DesktopObserver,
        capturer: any DesktopCapturer = UnavailableDesktopCapturer(),
        executor: any DesktopExecutor = ReadOnlyDesktopExecutor(),
        budgets: DesktopBudgets = .initial,
        clock: @escaping @Sendable () -> Date = { .now },
        waitUntil: @escaping DesktopDeadlineWait = { deadline in
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        },
        isEnabled: @escaping () -> Bool = { true },
        revalidateTarget: (@Sendable (DesktopTarget) async -> DesktopTarget?)? = nil
    ) {
        self.observer = observer
        self.capturer = capturer
        self.executor = executor
        self.budgets = budgets
        self.clock = clock
        self.waitUntil = waitUntil
        self.isEnabled = isEnabled
        self.revalidateTarget = revalidateTarget
    }

    public var isHandOverSuspended: Bool { !activeHandOverSessions.isEmpty }

    public func session(_ id: UUID) -> DesktopSession? { sessions[id] }

    public func activeSession(for agentID: UUID) -> DesktopSession? {
        activeSessionByAgent[agentID].flatMap { sessions[$0] }
    }

    /// Starts a new session for `agentID`, defaulting to Guide. Ends any previous session for that teammate.
    @discardableResult
    public func startSession(
        agentID: UUID,
        answerID: UUID = UUID(),
        mode: DesktopMode = .guide
    ) -> DesktopSession {
        if let previousID = activeSessionByAgent[agentID] {
            stopSession(previousID, reason: "Replaced by a new desktop session.")
        }
        let session = DesktopSession(
            agentID: agentID,
            answerID: answerID,
            backend: observer.backendKind,
            mode: mode,
            startedAt: clock()
        )
        sessions[session.id] = session
        activeSessionByAgent[agentID] = session.id
        return session
    }

    /// Switching mode ends the old session, invalidates its observations/grants, and starts fresh.
    @discardableResult
    public func changeMode(
        for agentID: UUID,
        answerID: UUID = UUID(),
        to mode: DesktopMode
    ) -> DesktopSession {
        if let previousID = activeSessionByAgent[agentID] {
            stopSession(previousID, reason: "Mode changed to \(mode.displayName).")
        }
        return startSession(agentID: agentID, answerID: answerID, mode: mode)
    }

    /// Cancels tracked in-flight work for a specific session (or for all sessions when `sessionID == nil`).
    private func cancelInFlightWork(for sessionID: UUID?) {
        var toCancel: [() -> Void] = []
        for (workID, entry) in inFlightWorkCancellers {
            if sessionID == nil || entry.sessionID == sessionID {
                toCancel.append(entry.cancel)
                inFlightWorkCancellers.removeValue(forKey: workID)
            }
        }
        for cancel in toCancel { cancel() }
    }

    /// Bumps the crew-wide takeover epoch, clears ALL cached observations and pending capture grants
    /// across ALL sessions, and cancels ALL in-flight async desktop work immediately.
    public func recordTakeoverBoundary() {
        takeoverEpoch &+= 1
        for id in Array(sessions.keys) {
            sessions[id]?.latestObservation = nil
            sessions[id]?.captureConsent.revokeAllPending()
        }
        cancelInFlightWork(for: nil)
    }

    /// Stops one session and invalidates its cached observation, pending capture grants and in-flight ownership.
    public func stopSession(_ sessionID: UUID, reason: String = "Stopped by user.") {
        guard var session = sessions[sessionID] else { return }
        session.state = .stopped(reason: reason)
        session.latestObservation = nil
        session.captureConsent.revokeAllPending()
        sessions[sessionID] = session
        activeHandOverSessions.remove(sessionID)
        inFlightOperations[sessionID] = nil
        cancelInFlightWork(for: sessionID)
        if activeSessionByAgent[session.agentID] == sessionID {
            activeSessionByAgent[session.agentID] = nil
        }
    }

    /// Emergency stop: halts every desktop session, invalidates all observations/grants, bumps the
    /// takeover epoch, cancels all in-flight work and clears handovers.
    public func stopAllSessions(reason: String = "Stopped by user.") {
        takeoverEpoch &+= 1
        for id in Array(sessions.keys) {
            stopSession(id, reason: reason)
        }
        activeHandOverSessions.removeAll()
        inFlightOperations.removeAll()
        cancelInFlightWork(for: nil)
    }

    /// Enters handover on `sessionID`, bumps the crew-wide takeover epoch, cancels all in-flight
    /// desktop work and suspends observation and capture across ALL sessions (ADR 0025, 0058).
    public func beginHandOver(sessionID: UUID, reason: String) {
        takeoverEpoch &+= 1
        if var session = sessions[sessionID], session.state.isActive {
            session.state = .suspendedForHandOver(reason: reason)
            session.latestObservation = nil
            session.captureConsent.revokeAllPending()
            sessions[sessionID] = session
            activeHandOverSessions.insert(sessionID)
            inFlightOperations[sessionID] = nil
        }
        // Clear cached observations and pending capture grants across ALL sessions and cancel in-flight work.
        for otherID in Array(sessions.keys) where otherID != sessionID {
            sessions[otherID]?.latestObservation = nil
            sessions[otherID]?.captureConsent.revokeAllPending()
        }
        cancelInFlightWork(for: nil)
    }

    /// Finishes handover on `sessionID` and bumps the takeover epoch so nothing started before or
    /// during handover can ever be accepted after resume. Never revives a stopped or expired session.
    public func endHandOver(sessionID: UUID) {
        takeoverEpoch &+= 1
        activeHandOverSessions.remove(sessionID)
        if var session = sessions[sessionID],
           case .suspendedForHandOver = session.state {
            session.state = .active
            session.latestObservation = nil
            session.captureConsent.revokeAllPending()
            sessions[sessionID] = session
        }
        for otherID in Array(sessions.keys) where otherID != sessionID {
            sessions[otherID]?.latestObservation = nil
            sessions[otherID]?.captureConsent.revokeAllPending()
        }
        cancelInFlightWork(for: nil)
    }

    /// Reserves a single-use local window capture grant bound strictly to one `requestID`,
    /// one `answerGeneration`, and one exact `scope` (target window/document + crop or full window).
    /// Does NOT authorize remote transfer and cannot be reused by another request.
    public func grantCapture(
        sessionID: UUID,
        requestID: UUID,
        answerGeneration: UInt64 = 0,
        scope: DesktopCaptureScope
    ) {
        guard !isHandOverSuspended,
              var session = sessions[sessionID],
              session.state.isActive,
              !session.captureConsent.consumedRequestIDs.contains(requestID) else {
            return
        }
        session.captureConsent.pendingGrants[requestID] = DesktopCaptureGrant(
            requestID: requestID,
            answerGeneration: answerGeneration,
            scope: scope,
            remoteTransferGranted: false
        )
        sessions[sessionID] = session
    }

    /// Attaches single-use remote image transfer consent strictly to the matching pending capture
    /// grant (`requestID`, `answerGeneration`, exact `scope`) and exact named provider configuration.
    /// Never creates a capture grant on its own and never carries over to another capture or scope.
    public func grantRemoteTransfer(
        sessionID: UUID,
        requestID: UUID,
        answerGeneration: UInt64 = 0,
        scope: DesktopCaptureScope,
        provider: String,
        providerID: UUID? = nil,
        providerHost: String? = nil
    ) {
        guard !isHandOverSuspended,
              var session = sessions[sessionID],
              session.state.isActive,
              !session.captureConsent.consumedRequestIDs.contains(requestID),
              var grant = session.captureConsent.pendingGrants[requestID],
              grant.answerGeneration == answerGeneration,
              grant.scope == scope else {
            return
        }
        grant.remoteTransferGranted = true
        grant.remoteProvider = provider
        grant.remoteProviderID = providerID
        grant.remoteProviderHost = providerHost
        session.captureConsent.pendingGrants[requestID] = grant
        sessions[sessionID] = session
    }

    /// Revokes one pending capture/transfer grant (e.g. on denial, error, or cancellation).
    public func revokeCaptureGrant(sessionID: UUID, requestID: UUID) {
        sessions[sessionID]?.captureConsent.pendingGrants.removeValue(forKey: requestID)
    }

    /// Revokes all pending capture/transfer grants for `sessionID`.
    public func revokeAllCaptureGrants(sessionID: UUID) {
        sessions[sessionID]?.captureConsent.revokeAllPending()
    }

    /// Explicitly rebinds a session to a newly consented window target, clearing any prior look
    /// and ALL pending capture and remote-transfer grants (ADR 0058).
    public func rebindTarget(sessionID: UUID, to target: DesktopTarget) {
        guard var session = sessions[sessionID], session.state.isActive else { return }
        session.boundTarget = target
        session.latestObservation = nil
        session.captureConsent.revokeAllPending()
        sessions[sessionID] = session
    }

    // MARK: Observation

    /// Observes `app` within `sessionID`, enforcing availability, consent, handover privacy,
    /// target identity verification, operation timeout and observation/retry/time budgets.
    public func observe(
        sessionID: UUID,
        app: String,
        preferredTarget: DesktopTarget? = nil,
        readConsentGranted: Bool
    ) async -> DesktopStepResult<DesktopObservation> {
        guard isEnabled() else {
            return .blocked(.denied(reason: "Other apps is switched off."))
        }
        guard !Task.isCancelled else {
            return .blocked(.cancelled(reason: "Observation was cancelled.", mayHaveCompleted: false))
        }
        let availability = observer.availability()
        guard availability.isReady else {
            return .blocked(unavailableOutcome(from: availability))
        }
        guard availability.capabilities.contains(.observeAX) else {
            return .blocked(.unsupported(capability: "observeAX", reason: "Backend does not support Accessibility observation."))
        }
        if let blocked = activeSessionCheck(sessionID: sessionID, appName: app) {
            return .blocked(blocked)
        }
        guard readConsentGranted else {
            return .blocked(.denied(reason: "Read consent for \(app) was denied."))
        }
        guard let initial = sessions[sessionID] else {
            return .blocked(.cancelled(reason: "Session not found.", mayHaveCompleted: false))
        }
        guard initial.observationCount < budgets.maxObservationsPerSession else {
            return .blocked(.denied(reason: "Observation budget exhausted (\(budgets.maxObservationsPerSession))."))
        }

        let startEpoch = takeoverEpoch
        let obsProvider = observer
        // Pre-read window identity check: resolve metadata BEFORE reading window contents so an
        // unauthorized window's contents are never read when the user switches windows (ADR 0058).
        if let bound = initial.boundTarget {
            let preCheck = await runWithOperationTimeout(sessionID: sessionID) {
                try await obsProvider.resolveTarget(app: app, preferredTarget: preferredTarget)
            }
            guard takeoverEpoch == startEpoch else {
                return .blocked(.cancelled(reason: "Desktop observation invalidated by handover or takeover; look again.", mayHaveCompleted: false))
            }
            if case let .completed(resolved?) = preCheck, resolved != bound {
                return .blocked(.stale(reason: "Target window changed from bound window; fresh consent is required before reading."))
            }
        }
        var attempt = 0
        while true {
            guard takeoverEpoch == startEpoch else {
                return .blocked(.cancelled(reason: "Desktop observation invalidated by handover or takeover; look again.", mayHaveCompleted: false))
            }
            let timed = await runWithOperationTimeout(sessionID: sessionID) {
                try await obsProvider.observe(app: app, preferredTarget: preferredTarget)
            }
            guard takeoverEpoch == startEpoch else {
                return .blocked(.cancelled(reason: "Desktop observation invalidated by handover or takeover; look again.", mayHaveCompleted: false))
            }
            switch timed {
            case let .completed(observation):
                guard isEnabled() else {
                    return .blocked(.denied(reason: "Other apps was switched off during observation."))
                }
                guard !Task.isCancelled else {
                    return .blocked(.cancelled(reason: "Observation was cancelled.", mayHaveCompleted: false))
                }
                if let blocked = activeSessionCheck(sessionID: sessionID, appName: app) {
                    return .blocked(blocked)
                }
                guard var current = sessions[sessionID] else {
                    return .blocked(.cancelled(reason: "Session ended during observation.", mayHaveCompleted: false))
                }
                guard observation.generation.backend == current.backend else {
                    return .blocked(.stale(reason: "Observation backend does not match session backend."))
                }
                // Never claim a requested target was matched if the backend cannot verify target identity.
                if preferredTarget != nil, !observation.targetIdentityVerified {
                    return .blocked(.stale(reason: "Backend could not verify the requested target window identity."))
                }
                if observation.targetIdentityVerified {
                    if let bound = current.boundTarget, bound != observation.target {
                        return .blocked(.stale(reason: "Observed target changed from bound window; fresh consent is required."))
                    }
                    current.boundTarget = current.boundTarget ?? observation.target
                } else if current.boundTarget != nil {
                    return .blocked(.stale(reason: "Backend could not verify the bound target window identity."))
                }
                current.observationCount += 1
                current.latestObservation = observation
                sessions[sessionID] = current
                return .value(observation)

            case .cancelled:
                return .blocked(.cancelled(reason: "Observation was cancelled.", mayHaveCompleted: false))

            case .timedOut:
                guard canRetryRead(sessionID: sessionID, attempt: attempt) else {
                    return .blocked(.cancelled(reason: "Observation timed out after \(Int(budgets.operationTimeout)) s.", mayHaveCompleted: false))
                }
                recordReadRetry(sessionID: sessionID)
                attempt += 1
                if let blocked = activeSessionCheck(sessionID: sessionID, appName: app) {
                    return .blocked(blocked)
                }

            case let .failed(error):
                if let desktopError = error as? DesktopError,
                   case let .unsupportedCapability(capability) = desktopError {
                    return .blocked(.unsupported(capability: capability, reason: desktopError.localizedDescription))
                }
                guard canRetryRead(sessionID: sessionID, attempt: attempt) else {
                    return .blocked(.unknown(reason: error.localizedDescription, mayHaveCompleted: false))
                }
                recordReadRetry(sessionID: sessionID)
                attempt += 1
                if let blocked = activeSessionCheck(sessionID: sessionID, appName: app) {
                    return .blocked(blocked)
                }
            }
        }
    }

    // MARK: Capture

    /// Captures the authorized window on demand using a single-use per-request reservation.
    /// Atomically reserves and consumes the one-shot grant BEFORE awaiting asynchronous capture work,
    /// clears pending grants on denial/errors/rebind/cancellation/handover, and fails closed on
    /// incomplete AX coverage, protected controls, scope mismatch, timeouts and cap violations.
    public func capture(_ request: DesktopCaptureRequest) async -> DesktopStepResult<DesktopCaptureResult> {
        func clearPendingGrant() {
            sessions[request.sessionID]?.captureConsent.pendingGrants.removeValue(forKey: request.requestID)
        }
        guard isEnabled() else {
            clearPendingGrant()
            return .blocked(.denied(reason: "Other apps is switched off."))
        }
        guard !Task.isCancelled else {
            clearPendingGrant()
            return .blocked(.cancelled(reason: "Capture was cancelled.", mayHaveCompleted: false))
        }
        guard capturer.supportsCapture, observer.capabilities.contains(.captureWindow) else {
            clearPendingGrant()
            return .blocked(.unsupported(capability: "window capture", reason: "Window capture is not supported by this backend."))
        }
        let target = request.scope.target
        if let blocked = activeSessionCheck(sessionID: request.sessionID, appName: target.app.appName) {
            clearPendingGrant()
            return .blocked(blocked)
        }
        guard var session = sessions[request.sessionID] else {
            return .blocked(.cancelled(reason: "Session not found.", mayHaveCompleted: false))
        }
        guard session.boundTarget == target else {
            clearPendingGrant()
            return .blocked(.stale(reason: "Capture target does not match the session's bound window."))
        }
        guard !session.captureConsent.consumedRequestIDs.contains(request.requestID) else {
            clearPendingGrant()
            return .blocked(.denied(reason: "Capture consent was already used; each capture requires a fresh one-shot approval."))
        }
        guard let pendingGrant = session.captureConsent.pendingGrants[request.requestID] else {
            return .blocked(.denied(reason: "Window capture requires a fresh one-shot consent matching this exact request and scope; a read or prior capture grant does not cover it."))
        }
        guard pendingGrant.answerGeneration == request.answerGeneration,
              pendingGrant.scope == request.scope else {
            clearPendingGrant()
            return .blocked(.denied(reason: "Window capture requires separate consent matching this exact window, answer and scope."))
        }
        if let provider = request.remoteProvider {
            guard pendingGrant.authorizes(request) else {
                clearPendingGrant()
                return .blocked(.denied(reason: "Sending images to \(provider) requires a fresh one-shot remote-transfer consent for this exact capture and provider configuration."))
            }
        }
        // Derive protected regions from the session's fresh, complete, bound AX observation and fail
        // closed if AX coverage is incomplete, protected controls overlap, or bounds are unknown (ADR 0058).
        guard let latestObs = session.latestObservation, latestObs.target == target else {
            clearPendingGrant()
            return .blocked(.stale(reason: "A fresh Accessibility observation of the target window is required before capturing."))
        }
        let obsAge = clock().timeIntervalSince(latestObs.generation.capturedAt)
        guard obsAge >= 0, obsAge <= budgets.observationMaxAge else {
            clearPendingGrant()
            return .blocked(.stale(reason: "Accessibility observation expired before capture; look again first."))
        }
        if let blockedReason = DesktopVisionPolicy.validateProtectedExclusion(scope: request.scope, observation: latestObs) {
            clearPendingGrant()
            return .blocked(.denied(reason: blockedReason))
        }
        guard session.captureCount < budgets.maxCaptureImagesPerAnswer else {
            clearPendingGrant()
            return .blocked(.denied(reason: "Capture image budget exhausted (\(budgets.maxCaptureImagesPerAnswer))."))
        }
        guard request.maxDimension > 0, request.maxDimension <= budgets.maxCaptureDimension else {
            clearPendingGrant()
            return .blocked(.denied(reason: "Capture dimension exceeds budget (\(budgets.maxCaptureDimension) px)."))
        }
        guard request.maxBytes > 0, request.maxBytes <= budgets.maxCaptureBytes else {
            clearPendingGrant()
            return .blocked(.denied(reason: "Capture byte limit exceeds budget (\(budgets.maxCaptureBytes) B)."))
        }

        // Atomic single-use reservation and consumption BEFORE any asynchronous capture work begins.
        let startEpoch = takeoverEpoch
        session.captureConsent.pendingGrants.removeValue(forKey: request.requestID)
        session.captureConsent.consumedRequestIDs.insert(request.requestID)
        session.captureCount += 1
        sessions[request.sessionID] = session

        let cap = capturer
        let timed = await runWithOperationTimeout(sessionID: request.sessionID) {
            try await cap.capture(request)
        }
        guard takeoverEpoch == startEpoch else {
            return .blocked(.cancelled(reason: "Window capture invalidated by handover or takeover; look again and request fresh consent.", mayHaveCompleted: false))
        }
        switch timed {
        case let .completed(result):
            guard isEnabled() else {
                return .blocked(.denied(reason: "Other apps was switched off during capture."))
            }
            guard !Task.isCancelled else {
                return .blocked(.cancelled(reason: "Capture was cancelled.", mayHaveCompleted: false))
            }
            if let blocked = activeSessionCheck(sessionID: request.sessionID, appName: target.app.appName) {
                return .blocked(blocked)
            }
            guard result.target == target else {
                return .blocked(.stale(reason: "Captured target did not match the authorized window."))
            }
            guard max(result.width, result.height) <= budgets.maxCaptureDimension,
                  result.bytes.count <= budgets.maxCaptureBytes else {
                return .blocked(.denied(reason: "Captured image exceeded configured size limits."))
            }
            return .value(result)

        case .timedOut:
            return .blocked(.cancelled(reason: "Capture timed out after \(Int(budgets.operationTimeout)) s.", mayHaveCompleted: false))

        case .cancelled:
            return .blocked(.cancelled(reason: "Capture was cancelled.", mayHaveCompleted: false))

        case let .failed(error):
            if let desktopError = error as? DesktopError,
               case let .unsupportedCapability(capability) = desktopError {
                return .blocked(.unsupported(capability: capability, reason: desktopError.localizedDescription))
            }
            return .blocked(.unknown(reason: error.localizedDescription, mayHaveCompleted: false))
        }
    }

    // MARK: Operations

    /// Evaluates policy, reserves exclusive session ownership, obtains and validates approval,
    /// runs bounded live target revalidation, atomically rechecks all invariants and commits before
    /// dispatching at most once, then verifies the outcome without blind retries (ADR 0058).
    public func perform(
        _ request: DesktopOperationRequest,
        approve: @MainActor (DesktopOperationRequest) async -> DesktopApprovalBinding?
    ) async -> DesktopOutcome {
        guard isEnabled() else {
            return .denied(reason: "Other apps is switched off.")
        }
        guard !Task.isCancelled else {
            return .cancelled(reason: "Operation was cancelled.", mayHaveCompleted: false)
        }
        if let blocked = activeSessionCheck(sessionID: request.sessionID, appName: request.target.app.appName) {
            return blocked
        }
        guard let session = sessions[request.sessionID] else {
            return .cancelled(reason: "Session not found.", mayHaveCompleted: false)
        }

        // Guide mode never mutates and never asks for execution approval.
        if session.mode == .guide {
            return .denied(reason: "Guide mode is read-only and cannot perform desktop actions.")
        }

        // Validate observation, target identity, control, sensitivity and expected effect.
        let validated: ValidatedOperation
        switch validateOperation(request, in: session, requireVerifiedTarget: session.mode.allowsMutation) {
        case let .valid(ok): validated = ok
        case let .blocked(outcome): return outcome
        }

        // Preview mode shows the proposed effect with zero execution and never counts as approval.
        if session.mode == .preview {
            let conditional = request.expectedEffect.kind == .unknown || !validated.targetIdentityVerified
            return .previewed(
                summary: request.expectedEffect.summary,
                bounds: validated.control?.bounds,
                conditional: conditional
            )
        }

        // Fail closed when live target validation is absent for mutating operations.
        guard let revalidateTarget else {
            return .unsupported(
                capability: "live target validation",
                reason: "Live target validation is required before mutating a window."
            )
        }

        // Verify backend readiness and mode support before asking the person.
        if let capabilityBlocked = checkMutationCapabilities(for: session) {
            return capabilityBlocked
        }

        guard session.actionCount < budgets.maxActionsPerSession else {
            return .denied(reason: "Action budget exhausted (\(budgets.maxActionsPerSession)).")
        }

        // Reserve exclusive ownership for this session so duplicate/concurrent callers cannot race
        // across approval or revalidation, and rejected duplicates never disturb a valid pending op.
        guard inFlightOperations[request.sessionID] == nil else {
            return .denied(reason: "Another operation is already in progress for this session.")
        }
        let opToken = UUID()
        inFlightOperations[request.sessionID] = opToken
        defer {
            if inFlightOperations[request.sessionID] == opToken {
                inFlightOperations[request.sessionID] = nil
            }
        }

        // Wait for explicit human approval. Human approval time is bounded by observationMaxAge
        // and maxSessionDuration, distinct from backend operationTimeout.
        let startEpoch = takeoverEpoch
        let binding = await approve(request)
        guard takeoverEpoch == startEpoch else {
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .cancelled(reason: "Operation invalidated by handover or takeover while waiting for approval.", mayHaveCompleted: false)
        }

        // Post-approval checks before calling backend live target validation.
        if let failure = postApprovalCheck(
            request: request,
            binding: binding,
            opToken: opToken,
            consumeMatchingGeneration: true
        ) {
            return failure
        }
        guard let binding else {
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .denied(reason: "Action was denied.")
        }

        // Bounded live target revalidation (detects window/document switch or app relaunch during approval).
        let targetToCheck = request.target
        let liveCheck = await runWithOperationTimeout(sessionID: request.sessionID) {
            await revalidateTarget(targetToCheck)
        }
        guard takeoverEpoch == startEpoch else {
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .cancelled(reason: "Operation invalidated by handover or takeover before dispatch.", mayHaveCompleted: false)
        }
        let liveTarget: DesktopTarget?
        switch liveCheck {
        case let .completed(resolved):
            liveTarget = resolved
        case .timedOut:
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .cancelled(reason: "Target validation timed out after \(Int(budgets.operationTimeout)) s.", mayHaveCompleted: false)
        case .cancelled:
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .cancelled(reason: "Target validation was cancelled.", mayHaveCompleted: false)
        case let .failed(error):
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .stale(reason: "Target validation failed: \(error.localizedDescription)")
        }

        // Final atomic synchronous recheck of EVERY invariant after the last `await`, then commit
        // in one uninterrupted @MainActor turn before dispatching.
        if let finalFailure = postApprovalCheck(
            request: request,
            binding: binding,
            opToken: opToken,
            consumeMatchingGeneration: true
        ) {
            return finalFailure
        }
        guard takeoverEpoch == startEpoch else {
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .cancelled(reason: "Operation invalidated by handover or takeover before dispatch.", mayHaveCompleted: false)
        }
        guard liveTarget == request.target else {
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .stale(reason: "Target window or document changed during approval.")
        }
        guard var committing = sessions[request.sessionID],
              committing.state.isActive,
              inFlightOperations[request.sessionID] == opToken,
              committing.actionCount < budgets.maxActionsPerSession,
              !committing.consumedApprovalIDs.contains(binding.approvalID),
              binding.matches(request, session: committing),
              let latestCommit = committing.latestObservation,
              latestCommit.targetIdentityVerified,
              latestCommit.generation == request.generation,
              latestCommit.target == request.target else {
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .stale(reason: "Session state changed before dispatch.")
        }
        let commitAge = clock().timeIntervalSince(latestCommit.generation.capturedAt)
        guard commitAge >= 0, commitAge <= budgets.observationMaxAge else {
            consumeObservation(in: request.sessionID, matching: request.generation)
            return .stale(reason: "Observation expired before dispatch.")
        }

        // Atomic single-use commit BEFORE dispatch.
        committing.consumedApprovalIDs.insert(binding.approvalID)
        committing.latestObservation = nil
        committing.actionCount += 1
        sessions[request.sessionID] = committing

        // Dispatch ONCE under operationTimeout. Never retry after dispatch (maxPostDispatchRetries == 0).
        let exec = executor
        let resolvedControl = validated.control
        let dispatchMode = committing.mode
        let executionResult = await runWithOperationTimeout(sessionID: request.sessionID) {
            try await exec.execute(request, control: resolvedControl, mode: dispatchMode)
        }

        let report: DesktopExecutionReport
        switch executionResult {
        case let .completed(execReport):
            report = execReport
        case .timedOut:
            return .unknown(
                reason: "Action timed out after \(Int(budgets.operationTimeout)) s; it may have taken effect.",
                mayHaveCompleted: true
            )
        case .cancelled:
            return .cancelled(reason: "Action was cancelled in flight.", mayHaveCompleted: true)
        case let .failed(error):
            if let desktopError = error as? DesktopError,
               case let .unsupportedCapability(capability) = desktopError {
                return .unsupported(capability: capability, reason: desktopError.localizedDescription)
            }
            return .unknown(reason: error.localizedDescription, mayHaveCompleted: true)
        }

        if let afterDispatch = sessions[request.sessionID], !afterDispatch.state.isActive {
            return .cancelled(
                reason: "Session stopped while the action was running.",
                mayHaveCompleted: report.dispatched
            )
        }
        guard report.dispatched else {
            return .unknown(reason: report.detail, mayHaveCompleted: false)
        }

        return await verifyPostActionOutcome(
            request: request,
            report: report,
            preObservation: latestCommit,
            preControl: resolvedControl,
            sessionBackend: committing.backend
        )
    }

    // MARK: Private helpers

    private enum TimedWorkResult<T: Sendable>: Sendable {
        case completed(T)
        case timedOut
        case cancelled
        case failed(any Error)
    }

    private final class TimeoutRaceState<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<TimedWorkResult<Value>, Never>?
        private var resolved = false
        private var pendingResult: TimedWorkResult<Value>?
        private var tasks: [Task<Void, Never>] = []

        func registerTasks(_ newTasks: [Task<Void, Never>]) {
            let shouldCancel = lock.withLock { () -> Bool in
                tasks = newTasks
                return resolved
            }
            if shouldCancel {
                for task in newTasks { task.cancel() }
            }
        }

        func attach(_ cont: CheckedContinuation<TimedWorkResult<Value>, Never>) {
            let immediate = lock.withLock { () -> TimedWorkResult<Value>? in
                if let pending = pendingResult {
                    pendingResult = nil
                    return pending
                }
                continuation = cont
                return nil
            }
            if let immediate { cont.resume(returning: immediate) }
        }

        func resolve(_ result: TimedWorkResult<Value>) {
            let (cont, toCancel) = lock.withLock { () -> (CheckedContinuation<TimedWorkResult<Value>, Never>?, [Task<Void, Never>]) in
                guard !resolved else { return (nil, []) }
                resolved = true
                let cont = continuation
                continuation = nil
                if cont == nil { pendingResult = result }
                let toCancel = tasks
                tasks = []
                return (cont, toCancel)
            }
            for task in toCancel { task.cancel() }
            cont?.resume(returning: result)
        }
    }

    /// Races backend work against `budgets.operationTimeout` using the injected clock and deadline waiter.
    /// Registers an active canceller so handover or session stop immediately cancels suspended work
    /// rather than letting it outlive the boundary and resume after handover ends.
    private func runWithOperationTimeout<T: Sendable>(
        sessionID: UUID? = nil,
        _ work: @escaping @Sendable () async throws -> T
    ) async -> TimedWorkResult<T> {
        guard !Task.isCancelled else { return .cancelled }
        let start = clock()
        let deadline = start.addingTimeInterval(budgets.operationTimeout)
        let wait = waitUntil
        let clockFn = clock
        let timeoutSeconds = budgets.operationTimeout

        let state = TimeoutRaceState<T>()
        let workID = UUID()
        inFlightWorkCancellers[workID] = (sessionID: sessionID, cancel: {
            state.resolve(.cancelled)
        })
        defer {
            inFlightWorkCancellers.removeValue(forKey: workID)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.attach(continuation)
                let workTask = Task {
                    do {
                        let value = try await work()
                        if clockFn().timeIntervalSince(start) > timeoutSeconds {
                            state.resolve(.timedOut)
                        } else if Task.isCancelled {
                            state.resolve(.cancelled)
                        } else {
                            state.resolve(.completed(value))
                        }
                    } catch is CancellationError {
                        state.resolve(.cancelled)
                    } catch {
                        if clockFn().timeIntervalSince(start) > timeoutSeconds {
                            state.resolve(.timedOut)
                        } else {
                            state.resolve(.failed(error))
                        }
                    }
                }
                let timerTask = Task {
                    await wait(deadline)
                    guard !Task.isCancelled else { return }
                    state.resolve(.timedOut)
                }
                state.registerTasks([workTask, timerTask])
            }
        } onCancel: {
            state.resolve(.cancelled)
        }
    }

    private func verifyPostActionOutcome(
        request: DesktopOperationRequest,
        report: DesktopExecutionReport,
        preObservation: DesktopObservation,
        preControl: DesktopControl?,
        sessionBackend: DesktopBackendKind
    ) async -> DesktopOutcome {
        guard request.expectedEffect.requiresPostObservationVerification else {
            if report.effectVerified {
                return .verified(detail: report.detail, postObservation: nil)
            }
            return .unknown(
                reason: "Action was dispatched (\(report.detail)), but the backend provided no structured verification evidence.",
                mayHaveCompleted: true
            )
        }

        let verifyEpoch = takeoverEpoch
        let obsProvider = observer
        let timed = await runWithOperationTimeout(sessionID: request.sessionID) {
            try await obsProvider.observe(app: request.target.app.appName, preferredTarget: request.target)
        }
        guard takeoverEpoch == verifyEpoch else {
            return .unknown(
                reason: "Action was dispatched (\(report.detail)), but handover or takeover occurred before post-action verification completed.",
                mayHaveCompleted: true
            )
        }
        guard case let .completed(postObs) = timed else {
            return .unknown(
                reason: "Action was dispatched, but post-action observation did not complete in time to verify the result.",
                mayHaveCompleted: true
            )
        }
        guard postObs.targetIdentityVerified,
              postObs.generation.backend == sessionBackend else {
            return .unknown(
                reason: "Action was dispatched, but post-action observation could not verify the target window.",
                mayHaveCompleted: true
            )
        }
        let targetChanged = postObs.target != request.target
        if targetChanged && request.expectedEffect.kind != .navigation {
            return .unknown(
                reason: "Action was dispatched, but post-action observation could not verify the target window.",
                mayHaveCompleted: true
            )
        }
        // Check AX coverage completeness BEFORE EVERY success path that relies on post-observation
        // (expectedValue, destination, reported verification, and targeted control transitions).
        guard postObs.coverage.isComplete else {
            let details = postObs.coverage.incompletenessReasons.joined(separator: ", ")
            return .unknown(
                reason: "Action was dispatched (\(report.detail)), but post-action Accessibility observation was incomplete (\(details)).",
                mayHaveCompleted: true
            )
        }

        // Verify expected value against the SAME stable control identity — never by ephemeral short ref `e1`.
        if let expectedValue = request.expectedEffect.expectedValue {
            guard let preControl else {
                return .unknown(
                    reason: "Action was dispatched, but no control identity was available to verify expected value “\(expectedValue)”.",
                    mayHaveCompleted: true
                )
            }
            guard let matchedPost = postObs.findMatchingControl(for: preControl) else {
                return .unknown(
                    reason: "Post-action observation could not uniquely relocate \(preControl.displayDescription) to verify “\(expectedValue)”.",
                    mayHaveCompleted: true
                )
            }
            guard matchedPost.value == expectedValue else {
                return .unknown(
                    reason: "Post-action observation did not confirm expected value “\(expectedValue)” on \(preControl.displayDescription).",
                    mayHaveCompleted: true
                )
            }
            return .verified(detail: report.detail, postObservation: postObs)
        }

        if let destination = request.expectedEffect.destination, !destination.isEmpty {
            let matchesDestination = postObs.target.window.title.localizedCaseInsensitiveContains(destination)
                || (postObs.target.window.documentIdentity?.localizedCaseInsensitiveContains(destination) == true)
                || postObs.outline.localizedCaseInsensitiveContains(destination)
            guard matchesDestination else {
                return .unknown(
                    reason: "Post-action observation did not confirm expected destination “\(destination)”.",
                    mayHaveCompleted: true
                )
            }
            return .verified(detail: report.detail, postObservation: postObs)
        }

        if report.effectVerified {
            return .verified(detail: report.detail, postObservation: postObs)
        }

        // Backend did not provide structured confirmation (e.g. AXPress returned AXError.success):
        // require specific post-action evidence on the targeted control itself — NEVER trust an
        // unrelated outline/label update elsewhere in the window.
        if request.expectedEffect.kind == .externalEffect {
            return .unknown(
                reason: "Action was dispatched (\(report.detail)), but external effects require explicit confirmation or handover.",
                mayHaveCompleted: true
            )
        }
        if let unverifiedReason = Self.verifyTargetedControlChange(from: preObservation, to: postObs, control: preControl) {
            return .unknown(
                reason: "Action was dispatched (\(report.detail)), but \(unverifiedReason)",
                mayHaveCompleted: true
            )
        }
        return .verified(detail: report.detail, postObservation: postObs)
    }

    /// Returns `nil` ONLY when post-action observation uniquely relocates the targeted control AND
    /// observes a concrete state transition on it. Missing or ambiguous matches are NEVER treated as verified.
    private static func verifyTargetedControlChange(
        from pre: DesktopObservation,
        to post: DesktopObservation,
        control: DesktopControl?
    ) -> String? {
        guard let control else {
            return "no control identity was available to verify the intended effect."
        }
        switch post.matchControl(for: control) {
        case let .unique(after):
            if after.value != control.value
                || after.label != control.label
                || after.isEnabled != control.isEnabled {
                return nil
            }
            return "post-action observation saw no confirmed change on \(control.displayDescription)."
        case let .ambiguous(count):
            return "post-action observation matched \(count) controls ambiguously for \(control.displayDescription)."
        case .missing:
            return "post-action observation could not uniquely relocate \(control.displayDescription) to verify the intended effect."
        }
    }

    private func checkMutationCapabilities(for session: DesktopSession) -> DesktopOutcome? {
        let availability = observer.availability()
        guard availability.isReady else {
            return unavailableOutcome(from: availability)
        }
        guard executor.backendKind == session.backend else {
            return .unsupported(
                capability: "backend matching",
                reason: "Executor backend does not match session backend; never replay across backends."
            )
        }
        if session.mode == .background {
            guard availability.capabilities.contains(.actAX), executor.supportedModes.contains(.background) else {
                return .unsupported(capability: "background AX execution", reason: "Backend does not support Background actions.")
            }
        } else if session.mode == .drive {
            guard availability.capabilities.contains(.physicalInput), executor.supportedModes.contains(.drive) else {
                return .unsupported(capability: "drive physical input", reason: "Drive mode is not enabled on this backend.")
            }
        }
        return nil
    }

    private func postApprovalCheck(
        request: DesktopOperationRequest,
        binding: DesktopApprovalBinding?,
        opToken: UUID,
        consumeMatchingGeneration: Bool
    ) -> DesktopOutcome? {
        func consumeIfRequested() {
            if consumeMatchingGeneration {
                consumeObservation(in: request.sessionID, matching: request.generation)
            }
        }
        guard isEnabled() else {
            consumeIfRequested()
            return .denied(reason: "Other apps was switched off while waiting for approval.")
        }
        guard !Task.isCancelled else {
            consumeIfRequested()
            return .cancelled(reason: "Operation was cancelled while waiting for approval.", mayHaveCompleted: false)
        }
        guard inFlightOperations[request.sessionID] == opToken else {
            return .cancelled(reason: "Operation ownership was revoked while waiting.", mayHaveCompleted: false)
        }
        if let blocked = activeSessionCheck(sessionID: request.sessionID, appName: request.target.app.appName) {
            consumeIfRequested()
            return blocked
        }
        guard let current = sessions[request.sessionID] else {
            return .cancelled(reason: "Session ended while waiting for approval.", mayHaveCompleted: false)
        }
        if let capabilityBlocked = checkMutationCapabilities(for: current) {
            consumeIfRequested()
            return capabilityBlocked
        }
        guard current.actionCount < budgets.maxActionsPerSession else {
            consumeIfRequested()
            return .denied(reason: "Action budget exhausted (\(budgets.maxActionsPerSession)).")
        }
        guard let binding else {
            consumeIfRequested()
            return .denied(reason: "Action was denied.")
        }
        guard !current.consumedApprovalIDs.contains(binding.approvalID) else {
            consumeIfRequested()
            return .denied(reason: "Approval has already been used.")
        }
        guard binding.matches(request, session: current) else {
            consumeIfRequested()
            return .denied(reason: "Approval does not match the target, generation, operation or payload.")
        }
        guard let latestAfter = current.latestObservation,
              latestAfter.targetIdentityVerified,
              latestAfter.generation == request.generation,
              latestAfter.target == request.target else {
            consumeIfRequested()
            return .stale(reason: "Observation changed or was cleared while waiting for approval.")
        }
        let ageAfter = clock().timeIntervalSince(latestAfter.generation.capturedAt)
        guard ageAfter >= 0, ageAfter <= budgets.observationMaxAge else {
            consumeIfRequested()
            return .stale(reason: "Observation expired while waiting for approval.")
        }
        return nil
    }

    private func canRetryRead(sessionID: UUID, attempt: Int) -> Bool {
        guard isEnabled(),
              !Task.isCancelled,
              !isHandOverSuspended,
              let current = sessions[sessionID],
              current.state.isActive,
              attempt < budgets.maxReadRetries,
              current.readRetryCount < budgets.maxReadRetries else {
            return false
        }
        return true
    }

    private func recordReadRetry(sessionID: UUID) {
        sessions[sessionID]?.readRetryCount += 1
    }

    private struct ValidatedOperation {
        let control: DesktopControl?
        let targetIdentityVerified: Bool
    }

    private enum OperationValidation {
        case valid(ValidatedOperation)
        case blocked(DesktopOutcome)
    }

    private func validateOperation(
        _ request: DesktopOperationRequest,
        in session: DesktopSession,
        requireVerifiedTarget: Bool
    ) -> OperationValidation {
        // Fresh observation is required for EVERY operation in the new path, including shortcuts (ADR 0058).
        guard let latest = session.latestObservation else {
            return .blocked(.stale(reason: "A fresh observation of the target window is required before acting."))
        }
        if requireVerifiedTarget, !latest.targetIdentityVerified {
            return .blocked(.stale(reason: "Target identity could not be verified by this backend."))
        }
        guard request.generation.backend == session.backend, latest.generation.backend == session.backend else {
            return .blocked(.stale(reason: "Snapshot backend does not match session backend."))
        }
        guard request.generation == latest.generation else {
            return .blocked(.stale(reason: "Snapshot generation is stale; observe the window again."))
        }
        let age = clock().timeIntervalSince(latest.generation.capturedAt)
        guard age >= 0, age <= budgets.observationMaxAge else {
            return .blocked(.stale(reason: "Observation is older than \(Int(budgets.observationMaxAge)) s; observe again."))
        }
        if requireVerifiedTarget {
            guard session.boundTarget == request.target, latest.target == request.target else {
                return .blocked(.stale(reason: "Operation target does not match the bound observed window."))
            }
        } else {
            guard latest.target == request.target else {
                return .blocked(.stale(reason: "Operation target does not match the observed window."))
            }
        }

        var resolvedControl: DesktopControl?
        switch request.operation {
        case let .press(ref):
            guard let control = latest.control(for: ref) else {
                return .blocked(.stale(reason: "Control \(ref) is no longer present in the latest observation."))
            }
            if control.sensitivity.requiresHandOver {
                beginHandOver(sessionID: session.id, reason: "Protected control \(control.displayDescription) requires handover.")
                return .blocked(.handOverRequired(
                    reason: "\(control.displayDescription) is protected (\(control.sensitivity.rawValue)).",
                    appName: request.target.app.appName
                ))
            }
            guard control.isEnabled else {
                return .blocked(.denied(reason: "\(control.displayDescription) is disabled."))
            }
            guard control.supportedOperations.contains(.press) else {
                return .blocked(.unsupported(
                    capability: DesktopControlOperation.press.rawValue,
                    reason: "\(control.displayDescription) does not support press."
                ))
            }
            resolvedControl = control

        case let .setValue(ref, text):
            guard !text.isEmpty, text.count <= 2_000 else {
                return .blocked(.denied(reason: "Text must be between 1 and 2,000 characters."))
            }
            guard let control = latest.control(for: ref) else {
                return .blocked(.stale(reason: "Control \(ref) is no longer present in the latest observation."))
            }
            if control.sensitivity.requiresHandOver {
                beginHandOver(sessionID: session.id, reason: "Protected field \(control.displayDescription) requires handover.")
                return .blocked(.handOverRequired(
                    reason: "\(control.displayDescription) is protected (\(control.sensitivity.rawValue)).",
                    appName: request.target.app.appName
                ))
            }
            guard control.isEnabled else {
                return .blocked(.denied(reason: "\(control.displayDescription) is disabled."))
            }
            guard control.supportedOperations.contains(.setValue) else {
                return .blocked(.unsupported(
                    capability: DesktopControlOperation.setValue.rawValue,
                    reason: "\(control.displayDescription) does not support setting a value."
                ))
            }
            resolvedControl = control

        case let .shortcut(keys):
            let normalized = keys.trimmingCharacters(in: .whitespaces).lowercased()
            guard DesktopAction.isKeys(normalized) else {
                return .blocked(.denied(reason: "Shortcut must be key names and modifiers joined with +."))
            }
        }

        if request.expectedEffect.kind == .externalEffect {
            let destination = request.expectedEffect.destination?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !destination.isEmpty else {
                return .blocked(.handOverRequired(
                    reason: "External effect destination could not be established.",
                    appName: request.target.app.appName
                ))
            }
        }
        if case .press = request.operation,
           request.expectedEffect.kind == .unknown,
           resolvedControl?.effectEvidence != .boundedLocalUI {
            let destination = request.expectedEffect.destination?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !destination.isEmpty else {
                return .blocked(.handOverRequired(
                    reason: "Control effect and destination could not be established from typed Accessibility evidence.",
                    appName: request.target.app.appName
                ))
            }
        }

        return .valid(ValidatedOperation(control: resolvedControl, targetIdentityVerified: latest.targetIdentityVerified))
    }

    private func activeSessionCheck(sessionID: UUID, appName: String) -> DesktopOutcome? {
        guard var session = sessions[sessionID] else {
            return .cancelled(reason: "Desktop session does not exist.", mayHaveCompleted: false)
        }
        switch session.state {
        case .active:
            break
        case let .stopped(reason):
            return .cancelled(reason: reason, mayHaveCompleted: false)
        case let .expired(reason):
            return .cancelled(reason: reason, mayHaveCompleted: false)
        case let .suspendedForHandOver(reason):
            return .handOverRequired(reason: reason, appName: appName)
        }
        if isHandOverSuspended {
            return .handOverRequired(
                reason: "Observation and actions are suspended across sessions while a handover is active.",
                appName: appName
            )
        }
        let elapsed = clock().timeIntervalSince(session.startedAt)
        if elapsed > budgets.maxSessionDuration {
            session.state = .expired(reason: "Desktop session exceeded \(Int(budgets.maxSessionDuration)) s limit.")
            session.latestObservation = nil
            session.captureConsent.revokeAllPending()
            sessions[sessionID] = session
            inFlightOperations[sessionID] = nil
            if activeSessionByAgent[session.agentID] == sessionID {
                activeSessionByAgent[session.agentID] = nil
            }
            return .cancelled(reason: "Desktop session expired.", mayHaveCompleted: false)
        }
        return nil
    }

    /// Consumes the cached observation ONLY if it still matches `generation`, so a stale or
    /// duplicate caller can never wipe out a newer observation.
    private func consumeObservation(in sessionID: UUID, matching generation: DesktopSnapshotGeneration) {
        guard sessions[sessionID]?.latestObservation?.generation == generation else { return }
        sessions[sessionID]?.latestObservation = nil
    }

    private func unavailableOutcome(from availability: DesktopAvailability) -> DesktopOutcome {
        switch availability {
        case .ready:
            .unknown(reason: "Unexpected availability state.", mayHaveCompleted: false)
        case let .missingTool(name, message):
            .unsupported(capability: name, reason: message)
        case let .missingAccessibilityPermission(message):
            .denied(reason: message)
        case let .unavailable(reason):
            .unsupported(capability: "desktop backend", reason: reason)
        }
    }
}
