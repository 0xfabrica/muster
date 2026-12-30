import Foundation

/// Optional MCP bridge (Guide & Preview only) and unattended routine policy router (Phase 7,
/// ADR 0057, ADR 0058). Routes direct chat, bridge and routine calls through the exact same
/// `DesktopCoordinator`, grants and single-use approval bindings.

public enum DesktopAccessChannel: String, Equatable, Sendable {
    case directChat
    case mcpBridge
    case routine
}

/// Scoped session access granted to the local loopback MCP bridge for one teammate.
/// Restricted strictly to Guide and Preview modes; never exposes raw capture or physical input.
public struct DesktopBridgeAccessGrant: Equatable, Sendable {
    public var sessionID: UUID
    public var agentID: UUID
    public var allowedModes: Set<DesktopMode>
    public var expiresAt: Date

    public init(
        sessionID: UUID,
        agentID: UUID,
        allowedModes: Set<DesktopMode> = [.guide, .preview],
        expiresAt: Date
    ) {
        self.sessionID = sessionID
        self.agentID = agentID
        // Phase 7 bridge starts with Guide and Preview only — strip any mutating modes by construction.
        self.allowedModes = allowedModes.intersection([.guide, .preview])
        self.expiresAt = expiresAt
    }
}

/// Routes MCP bridge and routine desktop requests through `DesktopCoordinator` with parity
/// against direct chat, rejecting expired sessions, cross-teammate calls, replayed approvals,
/// raw capture/input primitives and unattended desktop mutations (Phase 7).
@MainActor
public final class DesktopBridgeAndRoutineRouter {
    public let coordinator: DesktopCoordinator
    private let clock: @Sendable () -> Date
    private let waitUntil: DesktopDeadlineWait
    public private(set) var bridgeGrants: [UUID: DesktopBridgeAccessGrant] = [:]

    public init(
        coordinator: DesktopCoordinator,
        clock: @escaping @Sendable () -> Date = { .now },
        waitUntil: @escaping DesktopDeadlineWait = { deadline in
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        }
    ) {
        self.coordinator = coordinator
        self.clock = clock
        self.waitUntil = waitUntil
    }

    // MARK: MCP Bridge (Guide & Preview only)

    /// Opens a bridge-scoped Guide or Preview session for `agentID`. Never authorizes Background or Drive.
    @discardableResult
    public func openBridgeSession(
        for agentID: UUID,
        mode: DesktopMode = .guide,
        duration: TimeInterval? = nil
    ) -> DesktopBridgeAccessGrant? {
        guard mode == .guide || mode == .preview else { return nil }
        let session = coordinator.startSession(agentID: agentID, mode: mode)
        let ttl = duration ?? coordinator.controller.budgets.maxSessionDuration
        let grant = DesktopBridgeAccessGrant(
            sessionID: session.id,
            agentID: agentID,
            allowedModes: [mode],
            expiresAt: clock().addingTimeInterval(ttl)
        )
        bridgeGrants[session.id] = grant
        return grant
    }

    /// Closes bridge access and stops the underlying desktop session immediately.
    public func closeBridgeSession(_ sessionID: UUID, reason: String = "Bridge session closed.") {
        bridgeGrants[sessionID] = nil
        coordinator.stopSession(sessionID, reason: reason)
    }

    public func bridgeObserve(
        sessionID: UUID,
        callingAgentID: UUID,
        app: String,
        preferredTarget: DesktopTarget? = nil,
        readConsentGranted: Bool
    ) async -> DesktopStepResult<DesktopObservation> {
        if let blocked = validateBridgeGrant(sessionID: sessionID, callingAgentID: callingAgentID) {
            return .blocked(blocked)
        }
        return await coordinator.observe(
            sessionID: sessionID,
            app: app,
            preferredTarget: preferredTarget,
            readConsentGranted: readConsentGranted
        )
    }

    public func bridgePerform(
        _ request: DesktopOperationRequest,
        callingAgentID: UUID,
        approve: @MainActor (DesktopOperationRequest) async -> DesktopApprovalBinding?
    ) async -> DesktopOutcome {
        if let blocked = validateBridgeGrant(sessionID: request.sessionID, callingAgentID: callingAgentID) {
            return blocked
        }
        guard let session = coordinator.controller.session(request.sessionID) else {
            return .cancelled(reason: "Desktop session does not exist.", mayHaveCompleted: false)
        }
        guard session.mode == .guide || session.mode == .preview else {
            return .denied(reason: "MCP bridge allows Guide and Preview modes only.")
        }
        // Route through the exact same coordinator as direct chat (zero writes in Guide/Preview).
        return await coordinator.perform(request, approve: approve)
    }

    /// Bridge never exposes raw capture primitives.
    public func bridgeAttemptRawCapture(sessionID: UUID, callingAgentID: UUID) -> DesktopOutcome {
        if let blocked = validateBridgeGrant(sessionID: sessionID, callingAgentID: callingAgentID) {
            return blocked
        }
        return .unsupported(capability: "raw capture over MCP bridge", reason: "MCP bridge does not expose raw capture primitives.")
    }

    private func validateBridgeGrant(sessionID: UUID, callingAgentID: UUID) -> DesktopOutcome? {
        guard let grant = bridgeGrants[sessionID] else {
            return .cancelled(reason: "MCP bridge desktop session is closed or unknown.", mayHaveCompleted: false)
        }
        guard grant.agentID == callingAgentID else {
            return .denied(reason: "Cross-teammate MCP bridge desktop calls are not allowed.")
        }
        if clock() > grant.expiresAt {
            closeBridgeSession(sessionID, reason: "MCP bridge desktop session expired.")
            return .cancelled(reason: "MCP bridge desktop session expired.", mayHaveCompleted: false)
        }
        guard let session = coordinator.controller.session(sessionID), session.state.isActive else {
            bridgeGrants[sessionID] = nil
            return .cancelled(reason: "MCP bridge desktop session is no longer active.", mayHaveCompleted: false)
        }
        guard session.agentID == callingAgentID else {
            return .denied(reason: "Session does not belong to calling teammate.")
        }
        return nil
    }

    // MARK: Routines (no unattended desktop grants, inherited approvals or automatic Drive)

    /// A routine asks for help on the desktop. If no person responds within `waitTimeout`, the
    /// request expires cleanly without observing or touching the desktop (Phase 7).
    public func routineRequestDesktopHelp(
        agentID: UUID,
        app: String,
        requestedMode: DesktopMode = .guide,
        waitTimeout: TimeInterval = 30,
        awaitPersonConsent: @escaping @Sendable () async -> Bool
    ) async -> DesktopStepResult<DesktopObservation> {
        // Routines can NEVER automatically enter Drive.
        guard requestedMode != .drive else {
            return .blocked(.unsupported(
                capability: "automatic Drive in routines",
                reason: "Routines cannot enable Drive mode automatically."
            ))
        }

        // Start a brand-new isolated session with zero inherited grants or approvals.
        let session = coordinator.startSession(agentID: agentID, mode: requestedMode)

        // Wait for a present person to grant read consent; if nobody responds before `waitTimeout`,
        // expire without touching the desktop.
        let consentGranted = await waitForPerson(timeout: waitTimeout, check: awaitPersonConsent)
        guard let consentGranted else {
            coordinator.stopSession(session.id, reason: "Routine desktop request expired with no person present.")
            return .blocked(.cancelled(
                reason: "Routine desktop request expired with no person present; nothing touched the desktop.",
                mayHaveCompleted: false
            ))
        }
        guard consentGranted else {
            coordinator.stopSession(session.id, reason: "Routine desktop request denied by user.")
            return .blocked(.denied(reason: "Routine desktop request was denied."))
        }

        return await coordinator.observe(
            sessionID: session.id,
            app: app,
            preferredTarget: nil,
            readConsentGranted: true
        )
    }

    /// Routines executing an operation after a present person granted read consent still route through
    /// the exact same coordinator and single-use approval binding as direct chat (no inherited approvals).
    public func routinePerform(
        _ request: DesktopOperationRequest,
        callingAgentID: UUID,
        approve: @MainActor (DesktopOperationRequest) async -> DesktopApprovalBinding?
    ) async -> DesktopOutcome {
        guard let session = coordinator.controller.session(request.sessionID) else {
            return .cancelled(reason: "Routine desktop session does not exist.", mayHaveCompleted: false)
        }
        guard session.agentID == callingAgentID else {
            return .denied(reason: "Routines cannot bypass desktop policy through another teammate.")
        }
        guard session.mode != .drive else {
            return .unsupported(capability: "Drive in routines", reason: "Routines cannot run Drive mode.")
        }
        return await coordinator.perform(request, approve: approve)
    }

    private func waitForPerson(
        timeout: TimeInterval,
        check: @escaping @Sendable () async -> Bool
    ) async -> Bool? {
        let deadline = clock().addingTimeInterval(timeout)
        let wait = waitUntil
        let clockFn = clock
        let start = clock()

        final class ConsentRace: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: CheckedContinuation<Bool?, Never>?
            private var done = false
            private var pending: Bool??
            private var tasks: [Task<Void, Never>] = []

            func register(_ newTasks: [Task<Void, Never>]) {
                let cancelNow = lock.withLock { () -> Bool in
                    tasks = newTasks
                    return done
                }
                if cancelNow { newTasks.forEach { $0.cancel() } }
            }

            func attach(_ continuation: CheckedContinuation<Bool?, Never>) {
                let immediate = lock.withLock { () -> Bool?? in
                    if let p = pending {
                        pending = nil
                        return p
                    }
                    cont = continuation
                    return nil
                }
                if let immediate { continuation.resume(returning: immediate) }
            }

            func resolve(_ value: Bool?) {
                let (c, toCancel) = lock.withLock { () -> (CheckedContinuation<Bool?, Never>?, [Task<Void, Never>]) in
                    guard !done else { return (nil, []) }
                    done = true
                    let c = cont
                    cont = nil
                    if c == nil { pending = value }
                    let t = tasks
                    tasks = []
                    return (c, t)
                }
                toCancel.forEach { $0.cancel() }
                c?.resume(returning: value)
            }
        }

        let race = ConsentRace()
        return await withCheckedContinuation { continuation in
            race.attach(continuation)
            let personTask = Task {
                let granted = await check()
                if clockFn().timeIntervalSince(start) > timeout {
                    race.resolve(nil)
                } else {
                    race.resolve(granted)
                }
            }
            let timerTask = Task {
                await wait(deadline)
                guard !Task.isCancelled else { return }
                race.resolve(nil)
            }
            race.register([personTask, timerTask])
        }
    }
}
