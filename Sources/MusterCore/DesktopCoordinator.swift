import Foundation
#if os(macOS)
import ApplicationServices
#endif

/// Single coordinator for all desktop sessions and native Accessibility Background actions
/// (Phase 4, ADR 0058). Serializes conflicting work per window (locking the app when scope is
/// uncertain), allows isolated independent apps concurrently, detects loops, enforces verified
/// post-action checks and rejects actions that require physical input or focus changes.

// MARK: Lock scopes

public enum DesktopLockScope: Equatable, Hashable, Sendable {
    /// Scoped lock on a verified app instance + window.
    case window(processID: Int32, windowID: String)
    /// Broader app lock used whenever window identity cannot be isolated.
    case app(name: String)
}

// MARK: Native AX Background execution bridge

/// Low-level Accessibility action bridge for Background mode (AXPress and settable AXValue only).
/// Never posts CGEvent physical input and never steals window focus.
public protocol AXActionBridge: Sendable {
    func performPress(target: DesktopTarget, control: DesktopControl, timeout: TimeInterval) async throws -> DesktopExecutionReport
    func performSetValue(target: DesktopTarget, control: DesktopControl, text: String, timeout: TimeInterval) async throws -> DesktopExecutionReport
    func performSetValue(target: DesktopTarget, control: DesktopControl, text: String, submit: Bool, timeout: TimeInterval) async throws -> DesktopExecutionReport
}

public extension AXActionBridge {
    func performSetValue(target: DesktopTarget, control: DesktopControl, text: String, submit: Bool, timeout: TimeInterval) async throws -> DesktopExecutionReport {
        try await performSetValue(target: target, control: control, text: text, timeout: timeout)
    }
}

#if os(macOS)
/// Real macOS Accessibility Background action implementation (`AXPress` and `kAXValueAttribute`).
/// Binds strictly to the target window and a unique stable control identity, revalidates sensitivity
/// and cancellation right before dispatch, and NEVER marks `effectVerified = true` solely from an
/// `AXError.success` return code (post-action observation confirms the effect).
public struct SystemAXActionBridge: AXActionBridge {
    public init() {}

    public func performPress(target: DesktopTarget, control: DesktopControl, timeout: TimeInterval) async throws -> DesktopExecutionReport {
        guard AXIsProcessTrusted() else { throw DesktopError.notTrusted }
        guard target.app.processID > 0 else {
            throw DesktopError.failed("Cannot perform native AXPress without a verified process ID.")
        }
        guard !control.sensitivity.requiresHandOver else {
            throw DesktopError.failed("Protected controls require hand_over and cannot be pressed by AX.")
        }
        try Task.checkCancellation()
        return try await SystemAXBridge.runDetachedCancellable(priority: .userInitiated) {
            try Task.checkCancellation()
            let axApp = AXUIElementCreateApplication(target.app.processID)
            AXUIElementSetMessagingTimeout(axApp, Float(max(0.5, min(timeout, 15))))
            let element = try Self.locateUniqueControl(in: axApp, target: target, control: control)
            try Self.revalidateLiveControlSafety(element, control: control)
            try Task.checkCancellation()
            let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
            guard status == .success else {
                throw DesktopError.failed("AXPress failed with code \(status.rawValue).")
            }
            // Never claim effectVerified solely from AXError.success; post-action observation must confirm.
            return DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "Dispatched AXPress on \(control.displayDescription).")
        }
    }

    public func performSetValue(target: DesktopTarget, control: DesktopControl, text: String, timeout: TimeInterval) async throws -> DesktopExecutionReport {
        try await performSetValue(target: target, control: control, text: text, submit: false, timeout: timeout)
    }

    public func performSetValue(target: DesktopTarget, control: DesktopControl, text: String, submit: Bool, timeout: TimeInterval) async throws -> DesktopExecutionReport {
        guard AXIsProcessTrusted() else { throw DesktopError.notTrusted }
        guard target.app.processID > 0 else {
            throw DesktopError.failed("Cannot perform native AXValue edit without a verified process ID.")
        }
        guard !control.sensitivity.requiresHandOver else {
            throw DesktopError.failed("Protected controls require hand_over and cannot be edited by AX.")
        }
        try Task.checkCancellation()
        return try await SystemAXBridge.runDetachedCancellable(priority: .userInitiated) {
            try Task.checkCancellation()
            let axApp = AXUIElementCreateApplication(target.app.processID)
            AXUIElementSetMessagingTimeout(axApp, Float(max(0.5, min(timeout, 15))))
            let element = try Self.locateUniqueControl(in: axApp, target: target, control: control)
            try Self.revalidateLiveControlSafety(element, control: control)
            var settable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
                  settable.boolValue else {
                throw DesktopError.unsupportedCapability("editable AXValue on \(control.displayDescription)")
            }
            try Task.checkCancellation()
            let status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFTypeRef)
            guard status == .success else {
                throw DesktopError.failed("AXSetAttributeValue failed with code \(status.rawValue).")
            }
            if submit {
                // Native AXConfirm submits address bars or forms; check its actual AXError instead
                // of ignoring failures so callers never assume submission succeeded.
                let confirmStatus = AXUIElementPerformAction(element, kAXConfirmAction as CFString)
                guard confirmStatus == .success else {
                    throw DesktopError.failed("AXValue updated on \(control.displayDescription), but AXConfirm failed with code \(confirmStatus.rawValue).")
                }
            }
            // Never claim effectVerified solely from AXError.success; post-action observation must confirm.
            let verb = submit ? "Dispatched AXValue + AXConfirm" : "Dispatched AXValue update"
            return DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "\(verb) on \(control.displayDescription).")
        }
    }

    private static func revalidateLiveControlSafety(_ element: AXUIElement, control: DesktopControl) throws {
        let role = SystemAXBridge.axString(element, attribute: kAXRoleAttribute as CFString) ?? ""
        let subrole = SystemAXBridge.axString(element, attribute: kAXSubroleAttribute as CFString)
        let title = SystemAXBridge.axString(element, attribute: kAXTitleAttribute as CFString)
        let desc = SystemAXBridge.axString(element, attribute: kAXDescriptionAttribute as CFString)
        let placeholder = SystemAXBridge.axString(element, attribute: kAXPlaceholderValueAttribute as CFString)
        if SystemAXBridge.isProtectedAX(role: role, subrole: subrole, title: title, description: desc, placeholder: placeholder) {
            throw DesktopError.failed("Control \(control.displayDescription) became protected; use hand_over instead.")
        }
        if let enabled = SystemAXBridge.axBool(element, attribute: kAXEnabledAttribute as CFString), !enabled {
            throw DesktopError.failed("Control \(control.displayDescription) is disabled.")
        }
    }

    private static func locateUniqueControl(
        in axApp: AXUIElement,
        target: DesktopTarget,
        control: DesktopControl
    ) throws -> AXUIElement {
        try Task.checkCancellation()
        // Scope strictly to the authorized target window — never scan unrelated windows.
        let window = try SystemAXBridge.selectWindowElement(in: axApp, app: target.app, preferredWindow: target.window)
        try Task.checkCancellation()

        // 1. Prefer exact structural path when available, verifying role and label at that node.
        if !control.structuralPath.isEmpty,
           let byPath = element(at: control.structuralPath, in: window),
           matches(element: byPath, control: control) {
            return byPath
        }

        // 2. Collect all matching elements inside ONLY this target window; require a unique match.
        var matchesFound: [AXUIElement] = []
        collectMatches(in: window, control: control, depth: 0, results: &matchesFound)
        try Task.checkCancellation()
        if let axID = control.axIdentifier, !axID.isEmpty {
            guard matchesFound.count == 1 else {
                throw DesktopError.failed("Control \(control.displayDescription) could not be uniquely relocated in “\(target.window.title)” (found \(matchesFound.count)).")
            }
            return matchesFound[0]
        }
        let targetIndex = control.occurrenceIndex - 1
        if matchesFound.count == 1, targetIndex == 0 {
            return matchesFound[0]
        }
        if targetIndex >= 0, targetIndex < matchesFound.count, let expectedBounds = control.bounds {
            let candidate = matchesFound[targetIndex]
            if let liveBounds = SystemAXBridge.axBounds(candidate),
               abs(liveBounds.x - expectedBounds.x) <= 24,
               abs(liveBounds.y - expectedBounds.y) <= 24 {
                return candidate
            }
        }
        throw DesktopError.failed("Control \(control.displayDescription) could not be uniquely relocated in “\(target.window.title)” (found \(matchesFound.count) candidates).")
    }

    private static func element(at path: [Int], in root: AXUIElement) -> AXUIElement? {
        var current = root
        for index in path {
            let children = SystemAXBridge.axElements(current, attribute: kAXChildrenAttribute as CFString)
            guard index >= 0, index < children.count else { return nil }
            current = children[index]
        }
        return current
    }

    private static func baseLabel(of displayLabel: String) -> String {
        if let range = displayLabel.range(of: #" \(#\d+\)$"#, options: .regularExpression) {
            return String(displayLabel[..<range.lowerBound])
        }
        return displayLabel
    }

    private static func matches(element: AXUIElement, control: DesktopControl) -> Bool {
        let rawRole = SystemAXBridge.axString(element, attribute: kAXRoleAttribute as CFString) ?? ""
        let subrole = SystemAXBridge.axString(element, attribute: kAXSubroleAttribute as CFString)
        let normalizedRole: String
        if let sub = subrole?.lowercased(), sub.contains("secure") {
            normalizedRole = "securetextfield"
        } else {
            let stripped = rawRole.hasPrefix("AX") ? String(rawRole.dropFirst(2)) : rawRole
            normalizedRole = stripped.isEmpty ? "element" : stripped.lowercased()
        }
        guard normalizedRole == control.role.lowercased() else { return false }

        if let expectedID = control.axIdentifier, !expectedID.isEmpty {
            return SystemAXBridge.axString(element, attribute: kAXIdentifierAttribute as CFString) == expectedID
        }
        let expectedBase = baseLabel(of: control.label)
        let candidates = [
            SystemAXBridge.axString(element, attribute: kAXTitleAttribute as CFString),
            SystemAXBridge.axString(element, attribute: kAXDescriptionAttribute as CFString),
            SystemAXBridge.axString(element, attribute: kAXPlaceholderValueAttribute as CFString),
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let liveLabel = candidates.first ?? ""
        return liveLabel == expectedBase
    }

    private static func collectMatches(
        in element: AXUIElement,
        control: DesktopControl,
        depth: Int,
        results: inout [AXUIElement]
    ) {
        guard depth <= 24, !Task.isCancelled else { return }
        if matches(element: element, control: control) {
            results.append(element)
        }
        let children = SystemAXBridge.axElements(element, attribute: kAXChildrenAttribute as CFString)
        for child in children {
            collectMatches(in: child, control: control, depth: depth + 1, results: &results)
        }
    }
}
#endif

/// Native Accessibility Background executor supporting ONLY AX press and editable AX value edits.
/// Rejects shortcuts and any action requiring physical input or focus changes (Phase 4).
public struct NativeAXBackgroundExecutor: DesktopExecutor {
    public let backendKind: DesktopBackendKind = .nativeAX
    public let supportedModes: Set<DesktopMode> = [.background]
    private let actionBridge: any AXActionBridge
    private let timeout: TimeInterval

    public init(actionBridge: any AXActionBridge = SystemAXActionBridge(), timeout: TimeInterval = DesktopBudgets.initial.operationTimeout) {
        self.actionBridge = actionBridge
        self.timeout = timeout
    }

    public func execute(
        _ request: DesktopOperationRequest,
        control: DesktopControl?,
        mode: DesktopMode
    ) async throws -> DesktopExecutionReport {
        guard mode == .background else {
            throw DesktopError.unsupportedCapability("\(mode.displayName) mode on native AX Background executor")
        }
        switch request.operation {
        case .press:
            guard let control else { throw DesktopError.failed("Missing control for AXPress.") }
            guard control.supportedOperations.contains(.press) else {
                throw DesktopError.unsupportedCapability("AXPress on \(control.displayDescription)")
            }
            return try await actionBridge.performPress(target: request.target, control: control, timeout: timeout)

        case let .setValue(_, text):
            guard let control else { throw DesktopError.failed("Missing control for AXValue edit.") }
            guard control.supportedOperations.contains(.setValue) else {
                throw DesktopError.unsupportedCapability("editable AXValue on \(control.displayDescription)")
            }
            return try await actionBridge.performSetValue(
                target: request.target,
                control: control,
                text: text,
                submit: request.submit,
                timeout: timeout
            )

        case .shortcut:
            throw DesktopError.unsupportedCapability("keyboard shortcuts require physical input or focus changes, disallowed in Background AX mode")
        }
    }
}

// MARK: Unified DesktopCoordinator

/// Coordinates every desktop session across the crew: per-window / per-app reservation locks,
/// loop detection, handoff isolation, exclusive Drive ownership and emergency release (Phase 4).
@MainActor
public final class DesktopCoordinator {
    public let controller: DesktopSessionController
    public let maxRepeatedOperations: Int

    /// Active lock reservations keyed by scope -> owning sessionID.
    public private(set) var reservations: [DesktopLockScope: UUID] = [:]
    /// Exclusive desktop-wide owner when experimental Drive mode is active (Phase 6).
    public private(set) var exclusiveDriveOwner: UUID?
    /// Full Live Drive steps waiting for or holding the desktop. A step is not a desktop session:
    /// starting one would replace the teammate's own, and stopping it could end its handover.
    private var driveLeases: Set<UUID> = []
    /// Sessions waiting for a reservation, oldest first. An exclusive Drive waiter conflicts with
    /// every scope, so waiters are never filed under the one scope they asked for.
    private var lockWaiters: [CheckedContinuation<Bool, Never>] = []
    /// Recent operation fingerprints per session for loop detection.
    private var recentOperations: [UUID: [String]] = [:]

    public init(
        controller: DesktopSessionController,
        maxRepeatedOperations: Int = 3
    ) {
        self.controller = controller
        self.maxRepeatedOperations = max(2, maxRepeatedOperations)
    }

    /// Starts a fresh desktop session for `agentID` (defaulting to `.guide`).
    @discardableResult
    public func startSession(
        agentID: UUID,
        answerID: UUID = UUID(),
        mode: DesktopMode = .guide
    ) -> DesktopSession {
        let session = controller.startSession(agentID: agentID, answerID: answerID, mode: mode)
        recentOperations[session.id] = []
        // The session this one replaced may have been waiting for a reservation.
        wakeLockWaiters()
        return session
    }

    /// Starts an isolated session for a handoff target: zero inherited grants, zero inherited refs (Phase 4).
    @discardableResult
    public func startHandoffSession(
        for targetAgentID: UUID,
        answerID: UUID = UUID(),
        mode: DesktopMode = .guide
    ) -> DesktopSession {
        startSession(agentID: targetAgentID, answerID: answerID, mode: mode)
    }

    /// Changes mode on `agentID`, releasing any prior reservations and requiring fresh observation.
    @discardableResult
    public func changeMode(for agentID: UUID, answerID: UUID = UUID(), to mode: DesktopMode) -> DesktopSession {
        if let prev = controller.activeSession(for: agentID) {
            releaseReservations(for: prev.id)
            recentOperations[prev.id] = nil
        }
        let next = controller.changeMode(for: agentID, answerID: answerID, to: mode)
        recentOperations[next.id] = []
        return next
    }

    public func observe(
        sessionID: UUID,
        app: String,
        preferredTarget: DesktopTarget? = nil,
        readConsentGranted: Bool
    ) async -> DesktopStepResult<DesktopObservation> {
        if let driveOwner = exclusiveDriveOwner, driveOwner != sessionID {
            return .blocked(.denied(reason: "Another session holds exclusive Drive ownership."))
        }
        return await controller.observe(
            sessionID: sessionID,
            app: app,
            preferredTarget: preferredTarget,
            readConsentGranted: readConsentGranted
        )
    }

    /// Executes a desktop operation with per-window (or app-wide when uncertain) serialization,
    /// loop detection, exclusive Drive guard and guaranteed reservation release on every exit path.
    public func perform(
        _ request: DesktopOperationRequest,
        approve: @MainActor (DesktopOperationRequest) async -> DesktopApprovalBinding?
    ) async -> DesktopOutcome {
        guard let session = controller.session(request.sessionID) else {
            return .cancelled(reason: "Desktop session does not exist.", mayHaveCompleted: false)
        }

        // If another session holds exclusive Drive ownership, reject all concurrent desktop work.
        if let driveOwner = exclusiveDriveOwner, driveOwner != session.id {
            return .denied(reason: "Another session holds exclusive desktop Drive ownership.")
        }

        // Non-mutating modes (Guide, Preview) delegate directly with zero lock acquisition and zero dispatch.
        if !session.mode.allowsMutation {
            return await controller.perform(request, approve: approve)
        }

        // Loop detection: stop before dispatching the exact same target + operation repeatedly.
        let fingerprint = loopFingerprint(for: request)
        let priorRepeats = (recentOperations[session.id] ?? []).filter { $0 == fingerprint }.count
        if priorRepeats >= maxRepeatedOperations - 1 {
            return .denied(reason: "Loop detected: repeated the same desktop operation \(maxRepeatedOperations) times without progress.")
        }

        // Determine lock scope: per-window when target identity is isolated, app-wide when uncertain.
        let scope = lockScope(for: request.target, in: session)
        let acquired = await acquireReservation(scope: scope, sessionID: session.id, exclusiveDesktop: session.mode == .drive)
        guard acquired else {
            return .cancelled(reason: "Stopped while waiting for exclusive access to \(request.target.app.appName).", mayHaveCompleted: false)
        }
        defer { releaseReservation(scope: scope, sessionID: session.id) }

        let outcome = await controller.perform(request, approve: approve)
        switch outcome {
        case .verified, .unknown:
            recentOperations[session.id, default: []].append(fingerprint)
        case .denied, .cancelled, .stale, .handOverRequired, .previewed, .unsupported:
            break
        }
        return outcome
    }

    /// Emergency stop: halts all sessions, releases all reservations and wakes all lock waiters as cancelled.
    public func emergencyStop(reason: String = "Emergency stop") {
        controller.stopAllSessions(reason: reason)
        exclusiveDriveOwner = nil
        driveLeases.removeAll()
        reservations.removeAll()
        recentOperations.removeAll()
        wakeLockWaiters(granted: false)
    }

    public func stopSession(_ sessionID: UUID, reason: String = "Stopped by user.") {
        controller.stopSession(sessionID, reason: reason)
        releaseReservations(for: sessionID)
        recentOperations[sessionID] = nil
        wakeLockWaiters()
    }

    /// Waits until no desktop work is running and takes the whole desktop for one Drive step
    /// (ADR 0059, 0061). Returns `nil` when the step was stopped while it waited.
    public func acquireDriveLease() async -> UUID? {
        let lease = UUID()
        driveLeases.insert(lease)
        guard await acquireReservation(scope: .app(name: "__full_live_drive__"), sessionID: lease, exclusiveDesktop: true) else {
            driveLeases.remove(lease)
            return nil
        }
        return lease
    }

    public func releaseDriveLease(_ lease: UUID) {
        driveLeases.remove(lease)
        releaseReservations(for: lease)
    }

    /// Ends every Drive step still waiting. The one holding the desktop releases it itself, after
    /// letting go of any held button or key.
    public func cancelWaitingDriveLeases() {
        driveLeases = driveLeases.filter { $0 == exclusiveDriveOwner }
        wakeLockWaiters()
    }

    private func mayReserve(_ id: UUID) -> Bool {
        driveLeases.contains(id) || controller.session(id)?.state.isActive == true
    }

    // MARK: Reservation locking

    private func lockScope(for target: DesktopTarget, in session: DesktopSession) -> DesktopLockScope {
        if let obs = session.latestObservation,
           obs.targetIdentityVerified,
           target.app.processID > 0,
           !target.window.windowID.isEmpty {
            return .window(processID: target.app.processID, windowID: target.window.windowID)
        }
        return .app(name: target.app.appName.lowercased())
    }

    private func hasConflict(for scope: DesktopLockScope, sessionID: UUID, exclusiveDesktop: Bool) -> Bool {
        if let driveOwner = exclusiveDriveOwner, driveOwner != sessionID {
            return true
        }
        if exclusiveDesktop {
            return reservations.values.contains(where: { $0 != sessionID })
        }
        if let owner = reservations[scope], owner != sessionID {
            return true
        }
        // Check cross-scope conflict: a window lock conflicts with an app lock for the same app, and vice versa.
        switch scope {
        case let .window(pid, _):
            for (existingScope, owner) in reservations where owner != sessionID {
                if case .app = existingScope {
                    // Conservative check: if session holds an app-wide lock for the same app name, conflict.
                    if let ownerSession = controller.session(owner),
                       ownerSession.boundTarget?.app.processID == pid || ownerSession.boundTarget == nil {
                        return true
                    }
                }
            }
        case let .app(appName):
            for (existingScope, owner) in reservations where owner != sessionID {
                if case .window = existingScope {
                    if let ownerSession = controller.session(owner),
                       ownerSession.boundTarget?.app.appName.lowercased() == appName {
                        return true
                    }
                }
            }
        }
        return false
    }

    private func acquireReservation(scope: DesktopLockScope, sessionID: UUID, exclusiveDesktop: Bool) async -> Bool {
        while hasConflict(for: scope, sessionID: sessionID, exclusiveDesktop: exclusiveDesktop) {
            guard mayReserve(sessionID), !Task.isCancelled else {
                return false
            }
            let granted = await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    lockWaiters.append(continuation)
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.wakeLockWaiters() }
            }
            guard granted, mayReserve(sessionID), !Task.isCancelled else {
                return false
            }
        }
        guard mayReserve(sessionID), !Task.isCancelled else {
            return false
        }
        reservations[scope] = sessionID
        if exclusiveDesktop { exclusiveDriveOwner = sessionID }
        return true
    }

    private func releaseReservation(scope: DesktopLockScope, sessionID: UUID) {
        if reservations[scope] == sessionID {
            reservations[scope] = nil
        }
        if exclusiveDriveOwner == sessionID {
            exclusiveDriveOwner = nil
        }
        wakeLockWaiters()
    }

    /// Wakes every waiter, oldest first. Each one checks again whether it still conflicts, was
    /// stopped or was cancelled, and goes back to waiting only if another session is in its way.
    private func wakeLockWaiters(granted: Bool = true) {
        let waiting = lockWaiters
        lockWaiters.removeAll()
        for waiter in waiting { waiter.resume(returning: granted) }
    }

    private func releaseReservations(for sessionID: UUID) {
        let scopes = reservations.compactMap { $0.value == sessionID ? $0.key : nil }
        for scope in scopes {
            releaseReservation(scope: scope, sessionID: sessionID)
        }
    }

    private func loopFingerprint(for request: DesktopOperationRequest) -> String {
        let opKey: String = switch request.operation {
        case let .press(ref): "press:\(ref)"
        case let .setValue(ref, text): "setValue:\(ref):\(text)"
        case let .shortcut(keys): "shortcut:\(keys)"
        }
        return "\(request.target.app.processID):\(request.target.window.windowID):\(opKey)"
    }
}
