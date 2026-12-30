import Foundation
import MusterCore
import Testing

// MARK: Deterministic offline fixture, clock, gates and delayed approvals

/// Deterministic clock with deadline waiters for testing staleness, session limits and
/// `operationTimeout` without wall-clock sleeps.
final class MutableDesktopClock: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let deadline: Date
        let continuation: CheckedContinuation<Void, Never>
    }

    private let lock = NSLock()
    private var current: Date
    private var waiters: [Waiter] = []

    init(start: Date = Date()) {
        self.current = start
    }

    var now: Date { lock.withLock { current } }

    func advance(by seconds: TimeInterval) {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            current = current.addingTimeInterval(seconds)
            var due: [CheckedContinuation<Void, Never>] = []
            waiters.removeAll { waiter in
                if waiter.deadline <= current {
                    due.append(waiter.continuation)
                    return true
                }
                return false
            }
            return due
        }
        for continuation in ready {
            continuation.resume()
        }
    }

    func waitUntil(_ deadline: Date) async {
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let shouldResumeImmediately = lock.withLock { () -> Bool in
                    if Task.isCancelled || current >= deadline {
                        return true
                    }
                    waiters.append(Waiter(id: waiterID, deadline: deadline, continuation: continuation))
                    return false
                }
                if shouldResumeImmediately {
                    continuation.resume()
                }
            }
        } onCancel: {
            let cancelled: CheckedContinuation<Void, Never>? = lock.withLock {
                guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return nil }
                return waiters.remove(at: index).continuation
            }
            cancelled?.resume()
        }
    }
}

/// Thread-safe one-shot controlled gate so tests can pause a backend call, inspect or mutate state,
/// and release it deterministically without multi-party deadlocks.
final class ControlledGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enterWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilEntered() async {
        await withCheckedContinuation { continuation in
            let alreadyEntered = lock.withLock { () -> Bool in
                if entered { return true }
                enterWaiter = continuation
                return false
            }
            if alreadyEntered { continuation.resume() }
        }
    }

    func enterAndWaitForRelease() async {
        let notifyEnter: CheckedContinuation<Void, Never>? = lock.withLock {
            entered = true
            let waiter = enterWaiter
            enterWaiter = nil
            return waiter
        }
        notifyEnter?.resume()

        await withCheckedContinuation { continuation in
            let alreadyReleased = lock.withLock { () -> Bool in
                if released { return true }
                releaseWaiters.append(continuation)
                return false
            }
            if alreadyReleased { continuation.resume() }
        }
    }

    func release() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let list = releaseWaiters
            releaseWaiters = []
            return list
        }
        for continuation in toResume { continuation.resume() }
    }
}

/// Suspends an approval callback until the test mutates state (e.g. switches windows, advances
/// the clock, or stops the session) and explicitly resumes it.
@MainActor
final class DelayedApprovalGate {
    private var continuation: CheckedContinuation<DesktopApprovalBinding?, Never>?
    private var waitingContinuation: CheckedContinuation<DesktopOperationRequest, Never>?
    private(set) var receivedRequest: DesktopOperationRequest?

    func waitForApproval(_ request: DesktopOperationRequest) async -> DesktopApprovalBinding? {
        receivedRequest = request
        waitingContinuation?.resume(returning: request)
        waitingContinuation = nil
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilRequested() async -> DesktopOperationRequest {
        if let receivedRequest { return receivedRequest }
        return await withCheckedContinuation { continuation in
            self.waitingContinuation = continuation
        }
    }

    func resolve(with binding: DesktopApprovalBinding?) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: binding)
    }
}

/// Deterministic offline desktop fixture with two windows, a secure field, a changing button,
/// optional capture, suspension hooks and a recording executor (Phase 0).
final class DeterministicDesktopFixture: DesktopObserver, DesktopCapturer, DesktopExecutor, @unchecked Sendable {
    struct ChangingButtonState: Sendable {
        var label: String = "Save"
        var isEnabled: Bool = true
        var isPresent: Bool = true
        var bounds: DesktopRect = DesktopRect(x: 420, y: 80, width: 88, height: 32, displayID: 1, scale: 2.0)
    }

    private let lock = NSLock()
    private let clock: MutableDesktopClock

    private var _backendKind: DesktopBackendKind = .nativeAX
    private var _capabilities: DesktopCapabilities = [.listApps, .observeAX, .actAX]
    private var _availability: DesktopAvailability?
    private var _supportsCapture: Bool = false
    private var _supportedModes: Set<DesktopMode> = [.background]

    // Two windows in the same app instance, plus relaunch support via `processID`.
    private var _processID: Int32 = 4100
    private var _activeWindowKey: String = "windowA"
    private var _windowADocument: String = "doc-april"
    private var _titleFieldValue: String = "April"
    private var _titleFieldLabel: String = "Title"
    private var _checkboxLabel: String = "Pinned"
    private var _checkboxValue: String = "0"
    private var _applyTitleEdit: Bool = true
    private var _button = ChangingButtonState()
    private var _coverage: DesktopObservationCoverage = .complete
    private var _sequence = 0

    // Scripted behaviors
    private var _observeErrorsRemaining: Int = 0
    private var _nextExecutionReport = DesktopExecutionReport(dispatched: true, effectVerified: true, detail: "Done.")
    private var _nextExecutionError: (any Error)?
    private var _onObserve: (@Sendable () async -> Void)?
    private var _onExecute: (@Sendable () async -> Void)?

    // Recordings
    private var _observations: [DesktopObservation] = []
    private var _dispatched: [(request: DesktopOperationRequest, mode: DesktopMode)] = []
    private var _captured: [DesktopCaptureRequest] = []

    init(clock: MutableDesktopClock = MutableDesktopClock()) {
        self.clock = clock
    }

    var backendKind: DesktopBackendKind { lock.withLock { _backendKind } }
    var capabilities: DesktopCapabilities { lock.withLock { _capabilities } }
    var supportsCapture: Bool { lock.withLock { _supportsCapture } }
    var supportedModes: Set<DesktopMode> { lock.withLock { _supportedModes } }

    var observations: [DesktopObservation] { lock.withLock { _observations } }
    var dispatched: [(request: DesktopOperationRequest, mode: DesktopMode)] { lock.withLock { _dispatched } }
    var captured: [DesktopCaptureRequest] { lock.withLock { _captured } }

    var windowATarget: DesktopTarget {
        let (pid, doc) = lock.withLock { (_processID, _windowADocument) }
        return DesktopTarget(
            app: DesktopAppInstance(appName: "Notes", bundleID: "com.example.Notes", processID: pid),
            window: DesktopWindowID(windowID: "win-a", title: "Meeting Notes", documentIdentity: doc)
        )
    }

    var windowBTarget: DesktopTarget {
        let pid = lock.withLock { _processID }
        return DesktopTarget(
            app: DesktopAppInstance(appName: "Notes", bundleID: "com.example.Notes", processID: pid),
            window: DesktopWindowID(windowID: "win-b", title: "Budget", documentIdentity: "doc-budget")
        )
    }

    var activeTarget: DesktopTarget {
        lock.withLock { _activeWindowKey } == "windowB" ? windowBTarget : windowATarget
    }

    func setBackend(
        kind: DesktopBackendKind = .nativeAX,
        capabilities: DesktopCapabilities = [.listApps, .observeAX, .actAX],
        availability: DesktopAvailability? = nil,
        supportsCapture: Bool = false,
        supportedModes: Set<DesktopMode> = [.background]
    ) {
        lock.withLock {
            _backendKind = kind
            _capabilities = capabilities
            _availability = availability
            _supportsCapture = supportsCapture
            _supportedModes = supportedModes
        }
    }

    func switchToWindowB() { lock.withLock { _activeWindowKey = "windowB" } }
    func switchToWindowA() { lock.withLock { _activeWindowKey = "windowA" } }
    func replaceDocumentInWindowA(_ newDocument: String) { lock.withLock { _windowADocument = newDocument } }
    func setLocalizedControls(titleLabel: String, checkboxLabel: String) {
        lock.withLock {
            _titleFieldLabel = titleLabel
            _checkboxLabel = checkboxLabel
        }
    }
    func setCoverage(_ coverage: DesktopObservationCoverage) { lock.withLock { _coverage = coverage } }
    func relaunchApp(newPID: Int32 = 4200) { lock.withLock { _processID = newPID } }
    func mutateButton(_ update: (inout ChangingButtonState) -> Void) { lock.withLock { update(&_button) } }
    func failNextObservations(_ count: Int) { lock.withLock { _observeErrorsRemaining = count } }
    func setApplyTitleEdit(_ apply: Bool) { lock.withLock { _applyTitleEdit = apply } }
    func setObserveHook(_ hook: (@Sendable () async -> Void)?) { lock.withLock { _onObserve = hook } }
    func setExecuteHook(_ hook: (@Sendable () async -> Void)?) { lock.withLock { _onExecute = hook } }
    func setNextExecution(report: DesktopExecutionReport, error: (any Error)? = nil) {
        lock.withLock {
            _nextExecutionReport = report
            _nextExecutionError = error
        }
    }

    func availability() -> DesktopAvailability {
        lock.withLock {
            if let override = _availability { return override }
            return .ready(backend: _backendKind, capabilities: _capabilities)
        }
    }

    func openApps() async throws -> [DesktopAppInstance] {
        [windowATarget.app]
    }

    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? {
        if let preferredTarget {
            let pid = lock.withLock { _processID }
            guard preferredTarget.app.processID == pid else { return activeTarget }
            if preferredTarget.window.windowID == "win-a" { return windowATarget }
            if preferredTarget.window.windowID == "win-b" { return windowBTarget }
        }
        return activeTarget
    }

    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        let hook = lock.withLock { _onObserve }
        if let hook { await hook() }

        let shouldFail = lock.withLock { () -> Bool in
            if _observeErrorsRemaining > 0 {
                _observeErrorsRemaining -= 1
                return true
            }
            return false
        }
        if shouldFail {
            throw DesktopError.failed("Transient AX timeout while reading \(app).")
        }

        let target: DesktopTarget
        if let preferredTarget, preferredTarget.window.windowID == "win-b" {
            target = windowBTarget
        } else if let preferredTarget, preferredTarget.window.windowID == "win-a" {
            target = windowATarget
        } else {
            target = activeTarget
        }

        return lock.withLock {
            _sequence += 1
            let snapshotID = "snap-\(_sequence)"
            let generation = DesktopSnapshotGeneration(
                backend: _backendKind,
                snapshotID: snapshotID,
                sequence: _sequence,
                capturedAt: clock.now
            )

            var controls: [String: DesktopControl] = [:]
            if target.window.windowID == "win-a" {
                controls["e1"] = DesktopControl(
                    ref: "e1",
                    backendRef: "@\(snapshotID):e1",
                    role: "textfield",
                    label: _titleFieldLabel,
                    value: _titleFieldValue,
                    bounds: DesktopRect(x: 100, y: 80, width: 300, height: 32, displayID: 1, scale: 2.0),
                    supportedOperations: [.focus, .setValue],
                    sensitivity: .normal,
                    isEnabled: true
                )
                if _button.isPresent {
                    controls["e2"] = DesktopControl(
                        ref: "e2",
                        backendRef: "@\(snapshotID):e2",
                        role: "button",
                        label: _button.label,
                        value: nil,
                        bounds: _button.bounds,
                        supportedOperations: [.press],
                        sensitivity: .normal,
                        isEnabled: _button.isEnabled
                    )
                }
                // Intentionally pass a non-nil secret string to verify DesktopControl strips it at init.
                controls["e3"] = DesktopControl(
                    ref: "e3",
                    backendRef: "@\(snapshotID):e3",
                    role: "securetextfield",
                    label: "Password",
                    value: "super-secret-value-must-never-leak",
                    bounds: DesktopRect(x: 100, y: 140, width: 300, height: 32, displayID: 1, scale: 2.0),
                    supportedOperations: [.focus, .setValue],
                    sensitivity: .password,
                    isEnabled: true
                )
                controls["e4"] = DesktopControl(
                    ref: "e4",
                    backendRef: "@\(snapshotID):e4",
                    role: "checkbox",
                    label: _checkboxLabel,
                    value: _checkboxValue,
                    bounds: DesktopRect(x: 100, y: 248, width: 120, height: 24, displayID: 1, scale: 2.0),
                    supportedOperations: [.press],
                    sensitivity: .normal,
                    isEnabled: true
                )
            } else {
                controls["e1"] = DesktopControl(
                    ref: "e1",
                    backendRef: "@\(snapshotID):e1",
                    role: "textfield",
                    label: "Budget Title",
                    value: "Q4 Plan",
                    bounds: DesktopRect(x: 120, y: 90, width: 280, height: 32, displayID: 1, scale: 2.0),
                    supportedOperations: [.focus, .setValue],
                    sensitivity: .normal,
                    isEnabled: true
                )
                controls["e2"] = DesktopControl(
                    ref: "e2",
                    backendRef: "@\(snapshotID):e2",
                    role: "button",
                    label: "Export",
                    value: nil,
                    bounds: DesktopRect(x: 420, y: 90, width: 88, height: 32, displayID: 1, scale: 2.0),
                    supportedOperations: [.press],
                    sensitivity: .normal,
                    isEnabled: true
                )
            }

            let outline = controls.keys.sorted().compactMap { key -> String? in
                guard let c = controls[key] else { return nil }
                let valuePart = c.value.map { " = \($0)" } ?? ""
                return "  \(c.displayDescription)\(valuePart) [\(c.ref)]"
            }.joined(separator: "\n")

            let observation = DesktopObservation(
                target: target,
                targetIdentityVerified: true,
                generation: generation,
                outline: "window “\(target.window.title)”\n\(outline)",
                controls: controls,
                windowBounds: DesktopRect(x: 0, y: 0, width: 600, height: 400, displayID: 1, scale: 2.0),
                coverage: _coverage
            )
            _observations.append(observation)
            return observation
        }
    }

    func capture(_ request: DesktopCaptureRequest) async throws -> DesktopCaptureResult {
        let supported = lock.withLock { _supportsCapture }
        guard supported else { throw DesktopError.unsupportedCapability("window capture") }
        lock.withLock { _captured.append(request) }
        return DesktopCaptureResult(
            target: request.scope.target,
            mediaType: "image/png",
            bytes: Data([0x89, 0x50, 0x4E, 0x47]),
            width: min(request.maxDimension, 640),
            height: min(request.maxDimension, 400),
            capturedAt: clock.now,
            frameHash: "frame-\(clock.now.timeIntervalSince1970)"
        )
    }

    func execute(
        _ request: DesktopOperationRequest,
        control: DesktopControl?,
        mode: DesktopMode
    ) async throws -> DesktopExecutionReport {
        let (modes, report, error, hook, applyTitle) = lock.withLock {
            (_supportedModes, _nextExecutionReport, _nextExecutionError, _onExecute, _applyTitleEdit)
        }
        guard modes.contains(mode) else {
            throw DesktopError.unsupportedCapability("\(mode.displayName) execution")
        }
        lock.withLock {
            _dispatched.append((request, mode))
            if applyTitle, case let .setValue(ref, text) = request.operation, ref == "e1" {
                _titleFieldValue = text
            }
            if case let .press(ref) = request.operation, ref == "e4" {
                _checkboxValue = (_checkboxValue == "0") ? "1" : "0"
            }
        }
        if let hook { await hook() }
        if let error { throw error }
        return report
    }
}

/// Minimal native DesktopReader fake with `toolURL() == nil` to prove availability is decoupled from CLI presence.
struct NativeOnlyFakeReader: DesktopReader {
    let trusted: Bool
    var backendKind: DesktopBackendKind { .nativeAX }
    var capabilities: DesktopCapabilities { [.listApps, .observeAX] }
    func isTrusted() -> Bool { trusted }
    func openApps() async throws -> [String] { ["Notes"] }
    func look(at app: String) async throws -> DesktopWindow {
        DesktopWindow(app: app, snapshotID: "native-1", outline: "window “Notes”", controls: [:])
    }
    func act(_ action: DesktopAction) async throws -> String {
        throw DesktopError.unsupportedCapability("actAX")
    }
}

/// DesktopReader whose `look(at:)` suspends on a `ControlledGate` for testing late reads on mode/off/stop changes.
final class SuspendedReadDesktop: DesktopReader, @unchecked Sendable {
    private let lock = NSLock()
    let gate = ControlledGate()
    private var _actions: [DesktopAction] = []
    var actions: [DesktopAction] { lock.withLock { _actions } }

    func toolURL() -> URL? { URL(fileURLWithPath: "/usr/local/bin/agent-desktop") }
    func isTrusted() -> Bool { true }
    func openApps() async throws -> [String] { ["Safari"] }

    func look(at app: String) async throws -> DesktopWindow {
        await gate.enterAndWaitForRelease()
        return DesktopWindow(
            app: app,
            snapshotID: "s1",
            outline: "window “\(app)”\n  button “Reload” [e2]",
            controls: ["e2": "button “Reload”"]
        )
    }

    func act(_ action: DesktopAction) async throws -> String {
        lock.withLock { _actions.append(action) }
        return "Done."
    }
}

// MARK: Availability, legacy adapter and evidence integrity tests

@Suite("Desktop backend availability and contracts")
struct DesktopAvailabilityTests {
    @Test func availabilityIsSeparatedFromCLIToolURL() {
        let nativeReady = NativeOnlyFakeReader(trusted: true)
        #expect(nativeReady.toolURL() == nil)
        #expect(nativeReady.availability() == .ready(backend: .nativeAX, capabilities: [.listApps, .observeAX]))

        let nativeUntrusted = NativeOnlyFakeReader(trusted: false)
        #expect(nativeUntrusted.toolURL() == nil)
        #expect(nativeUntrusted.availability().isMissingAccessibility)
        #expect(!nativeUntrusted.availability().requiresExternalTool)

        let legacyMissing = FakeDesktop()
        legacyMissing.installed = false
        #expect(legacyMissing.toolURL() == nil)
        #expect(legacyMissing.availability().requiresExternalTool)
        #expect(!legacyMissing.availability().isReady)

        let legacyReady = FakeDesktop()
        #expect(legacyReady.toolURL() != nil)
        #expect(legacyReady.availability() == .ready(backend: .legacyCLI, capabilities: [.listApps, .observeAX, .actAX]))
    }

    @Test func sensitiveControlStripsValueAtConstruction() {
        let secure = DesktopControl(
            ref: "e3",
            backendRef: "@s1:e3",
            role: "securetextfield",
            label: "Password",
            value: "hunter2",
            supportedOperations: [.focus, .setValue],
            sensitivity: .password
        )
        #expect(secure.value == nil)
        #expect(secure.sensitivity.requiresHandOver)
    }

    @Test func legacyAdapterNeverFabricatesTargetIdentityOrVerifiedEffectFromFreeText() async throws {
        let clock = MutableDesktopClock()
        let fake = FakeDesktop()
        let adapter = LegacyDesktopAdapter(reader: fake, clock: { clock.now })
        let preferred = DesktopTarget(
            app: DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 777),
            window: DesktopWindowID(windowID: "win-42", title: "Invoice", documentIdentity: "doc-42")
        )

        // 1. Unprovable target: adapter never echoes `preferredTarget` and marks identity unverified.
        let directObs = try await adapter.observe(app: "Safari", preferredTarget: preferred)
        #expect(!directObs.targetIdentityVerified)
        #expect(directObs.target != preferred)
        #expect(directObs.target.app.processID == 0)
        #expect(directObs.control(for: "e2")?.role == "button")
        #expect(directObs.control(for: "e2")?.label == "Reload")

        // 2. Typed session refuses claiming a requested target or mutating an unverified legacy target.
        let controller = await MainActor.run {
            DesktopSessionController(
                observer: adapter,
                executor: adapter,
                clock: { clock.now },
                waitUntil: { deadline in await clock.waitUntil(deadline) },
                revalidateTarget: { target in target }
            )
        }
        let agentID = UUID()
        let session = await MainActor.run { controller.startSession(agentID: agentID, mode: .background) }

        let targetedResult = await controller.observe(
            sessionID: session.id,
            app: "Safari",
            preferredTarget: preferred,
            readConsentGranted: true
        )
        guard case .blocked(.stale) = targetedResult else {
            Issue.record("Unprovable preferredTarget must fail closed as stale, got \(targetedResult)")
            return
        }

        // Observing without preferredTarget succeeds for read-only inspection, but mutation refuses unverified target.
        let unverifiedObs = try #require(await controller.observe(
            sessionID: session.id,
            app: "Safari",
            readConsentGranted: true
        ).value)
        #expect(!unverifiedObs.targetIdentityVerified)

        let req = DesktopOperationRequest(
            sessionID: session.id,
            target: unverifiedObs.target,
            generation: unverifiedObs.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Reload page")
        )
        let outcome = await controller.perform(req) { r in
            DesktopApprovalBinding.matching(r, agentID: agentID, approvedAt: clock.now)
        }
        guard case .stale = outcome else {
            Issue.record("Typed session must refuse mutating an unverified legacy target, got \(outcome)")
            return
        }
        #expect(fake.actions.isEmpty)

        // 3. Direct legacy execution returning generic "Done." string never claims effectVerified == true.
        let report = try await adapter.execute(req, control: unverifiedObs.control(for: "e2"), mode: .background)
        #expect(report.dispatched)
        #expect(!report.effectVerified)
        #expect(report.detail == "Done.")
    }
}

// MARK: Policy, zero-dispatch, concurrency, timeout and budget exhaustion tests

@MainActor
@Suite("Desktop policy, sessions and zero-dispatch invariants")
struct DesktopPolicyTests {
    let agentA = UUID()
    let agentB = UUID()

    private func makeHarness(
        budgets: DesktopBudgets = .initial,
        revalidateLiveTarget: Bool = true
    ) -> (clock: MutableDesktopClock, fixture: DeterministicDesktopFixture, controller: DesktopSessionController) {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let controller = DesktopSessionController(
            observer: fixture,
            capturer: fixture,
            executor: fixture,
            budgets: budgets,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: revalidateLiveTarget ? { @Sendable _ in fixture.activeTarget } : nil
        )
        return (clock, fixture, controller)
    }

    @Test func unsupportedCapabilitiesFailClosedWithZeroDispatch() async throws {
        let (clock, fixture, controller) = makeHarness()
        let session = controller.startSession(agentID: agentA, mode: .background)
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)

        // 1. Capture is unsupported on the fixture by default -> fails closed.
        let unsupportedScope: DesktopCaptureScope = .windowFull(target: obs.target)
        let unsupportedReqID = UUID()
        controller.grantCapture(sessionID: session.id, requestID: unsupportedReqID, scope: unsupportedScope)
        let captureReq = DesktopCaptureRequest(
            requestID: unsupportedReqID,
            sessionID: session.id,
            scope: unsupportedScope,
            maxDimension: 1_024,
            maxBytes: 500_000
        )
        let captureResult = await controller.capture(captureReq)
        guard case .blocked(.unsupported(let capability, _)) = captureResult else {
            Issue.record("Expected unsupported capture failure, got \(captureResult)")
            return
        }
        #expect(capability == "window capture")
        #expect(fixture.captured.isEmpty)

        // 2. Drive mode is unsupported by default -> fails closed with zero dispatch.
        let driveSession = controller.changeMode(for: agentA, to: .drive)
        let driveObs = try #require(await controller.observe(sessionID: driveSession.id, app: "Notes", readConsentGranted: true).value)
        let driveReq = DesktopOperationRequest(
            sessionID: driveSession.id,
            target: driveObs.target,
            generation: driveObs.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save")
        )
        let driveOutcome = await controller.perform(driveReq) { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case .unsupported = driveOutcome else {
            Issue.record("Expected unsupported Drive outcome, got \(driveOutcome)")
            return
        }
        #expect(fixture.dispatched.isEmpty)

        // 3. Unsupported control operation (setValue on a button supporting only press) -> fails closed.
        let bgSession = controller.changeMode(for: agentA, to: .background)
        let bgObs = try #require(await controller.observe(sessionID: bgSession.id, app: "Notes", readConsentGranted: true).value)
        let badOpReq = DesktopOperationRequest(
            sessionID: bgSession.id,
            target: bgObs.target,
            generation: bgObs.generation,
            operation: .setValue(ref: "e2", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Type into button")
        )
        let badOpOutcome = await controller.perform(badOpReq) { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case .unsupported = badOpOutcome else {
            Issue.record("Expected unsupported control operation outcome, got \(badOpOutcome)")
            return
        }
        #expect(fixture.dispatched.isEmpty)
    }

    @Test func captureRequiresSeparateCaptureAndNamedRemoteProviderConsents() async throws {
        let (_, fixture, controller) = makeHarness()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .actAX, .captureWindow],
            supportsCapture: true,
            supportedModes: [.background]
        )
        let session = controller.startSession(agentID: agentA, mode: .guide)
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)

        // Read consent alone does NOT cover capture.
        let safeCropScope: DesktopCaptureScope = .windowCrop(
            target: obs.target,
            rect: DesktopRect(x: 0, y: 0, width: 200, height: 100)
        )
        let localReq = DesktopCaptureRequest(
            sessionID: session.id,
            scope: safeCropScope,
            maxDimension: 1_024,
            maxBytes: 500_000
        )
        guard case .blocked(.denied) = await controller.capture(localReq) else {
            Issue.record("Read grant must not authorize capture")
            return
        }
        #expect(fixture.captured.isEmpty)

        // Grant local capture for one request: remote transfer still denied, and denial clears the pending grant.
        let reqID1 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID1, scope: safeCropScope)
        let remoteReq1 = DesktopCaptureRequest(
            requestID: reqID1,
            sessionID: session.id,
            scope: safeCropScope,
            maxDimension: 1_024,
            maxBytes: 500_000,
            remoteProvider: "Anthropic"
        )
        guard case .blocked(.denied) = await controller.capture(remoteReq1) else {
            Issue.record("Capture grant must not authorize remote transfer")
            return
        }

        // Granting remote transfer for OpenAI must NOT allow Anthropic.
        let reqID2 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID2, scope: safeCropScope)
        controller.grantRemoteTransfer(sessionID: session.id, requestID: reqID2, scope: safeCropScope, provider: "OpenAI")
        let remoteReq2 = DesktopCaptureRequest(
            requestID: reqID2,
            sessionID: session.id,
            scope: safeCropScope,
            maxDimension: 1_024,
            maxBytes: 500_000,
            remoteProvider: "Anthropic"
        )
        guard case .blocked(.denied) = await controller.capture(remoteReq2) else {
            Issue.record("Wrong remote provider consent must fail closed")
            return
        }
        #expect(fixture.captured.isEmpty)

        // Granting exact provider for a fresh one-shot request succeeds ONCE, and replaying it fails closed.
        let reqID3 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID3, scope: safeCropScope)
        controller.grantRemoteTransfer(sessionID: session.id, requestID: reqID3, scope: safeCropScope, provider: "Anthropic")
        let remoteReq3 = DesktopCaptureRequest(
            requestID: reqID3,
            sessionID: session.id,
            scope: safeCropScope,
            maxDimension: 1_024,
            maxBytes: 500_000,
            remoteProvider: "Anthropic"
        )
        let captured = try #require(await controller.capture(remoteReq3).value)
        #expect(captured.target == obs.target)
        #expect(fixture.captured.count == 1)

        // Replaying the same requestID or a fresh requestID without a new consent must fail closed!
        guard case .blocked(.denied) = await controller.capture(remoteReq3) else {
            Issue.record("Consumed one-shot capture grant must never be replayed")
            return
        }
        let remoteReq4 = DesktopCaptureRequest(
            sessionID: session.id,
            scope: safeCropScope,
            maxDimension: 1_024,
            maxBytes: 500_000,
            remoteProvider: "Anthropic"
        )
        guard case .blocked(.denied) = await controller.capture(remoteReq4) else {
            Issue.record("A second capture request must require its own fresh consent")
            return
        }
        #expect(fixture.captured.count == 1)
    }

    @Test func zeroDispatchForStaleRefExpiredLookChangedButtonAndWindowSwitch() async throws {
        let (clock, fixture, controller) = makeHarness()
        let session = controller.startSession(agentID: agentA, mode: .background)
        let obs1 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)

        // 1. Changing button disappears on fresh look -> old ref is stale, zero dispatch.
        fixture.mutateButton { $0.isPresent = false }
        let obs2 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let staleGenReq = DesktopOperationRequest(
            sessionID: session.id,
            target: obs1.target,
            generation: obs1.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save")
        )
        guard case .stale = await controller.perform(staleGenReq, approve: { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected stale outcome for old snapshot generation")
            return
        }

        let missingButtonReq = DesktopOperationRequest(
            sessionID: session.id,
            target: obs2.target,
            generation: obs2.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press vanished Save")
        )
        guard case .stale = await controller.perform(missingButtonReq, approve: { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected stale outcome for missing button ref")
            return
        }

        // 2. Observation expires past observationMaxAge via injected clock -> stale, zero dispatch.
        fixture.mutateButton { $0.isPresent = true }
        let obs3 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        clock.advance(by: DesktopBudgets.initial.observationMaxAge + 1)
        let expiredLookReq = DesktopOperationRequest(
            sessionID: session.id,
            target: obs3.target,
            generation: obs3.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save")
        )
        guard case .stale = await controller.perform(expiredLookReq, approve: { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected stale outcome for expired observation")
            return
        }

        // 3. Switching documents/windows DURING a delayed approval -> stale, zero dispatch.
        let obs4 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let gate = DelayedApprovalGate()
        let renameReq = DesktopOperationRequest(
            sessionID: session.id,
            target: obs4.target,
            generation: obs4.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename title to June", expectedValue: "June")
        )
        let task = Task { @MainActor in
            await controller.perform(renameReq) { req in
                await gate.waitForApproval(req)
            }
        }
        let requested = await gate.waitUntilRequested()
        fixture.switchToWindowB() // Person switched documents while approval card was open!
        gate.resolve(with: DesktopApprovalBinding.matching(requested, agentID: agentA, approvedAt: clock.now))
        let switchedOutcome = await task.value
        guard case .stale = switchedOutcome else {
            Issue.record("Expected stale outcome when document switched during approval, got \(switchedOutcome)")
            return
        }

        // 4. App relaunch (PID change) during delayed approval -> stale, zero dispatch.
        fixture.switchToWindowA()
        let obs5 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let relaunchGate = DelayedApprovalGate()
        let relaunchReq = DesktopOperationRequest(
            sessionID: session.id,
            target: obs5.target,
            generation: obs5.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save")
        )
        let relaunchTask = Task { @MainActor in
            await controller.perform(relaunchReq) { req in
                await relaunchGate.waitForApproval(req)
            }
        }
        let pendingRelaunch = await relaunchGate.waitUntilRequested()
        fixture.relaunchApp(newPID: 9999)
        relaunchGate.resolve(with: DesktopApprovalBinding.matching(pendingRelaunch, agentID: agentA, approvedAt: clock.now))
        guard case .stale = await relaunchTask.value else {
            Issue.record("Expected stale outcome after app relaunch during approval")
            return
        }

        #expect(fixture.dispatched.isEmpty)
    }

    @Test func zeroDispatchForUnobservedShortcutInNewPath() async throws {
        let (clock, fixture, controller) = makeHarness()
        let session = controller.startSession(agentID: agentA, mode: .background)
        let fabricatedGeneration = DesktopSnapshotGeneration(
            backend: .nativeAX,
            snapshotID: "snap-never-observed",
            sequence: 1,
            capturedAt: clock.now
        )
        let shortcutReq = DesktopOperationRequest(
            sessionID: session.id,
            target: fixture.windowATarget,
            generation: fabricatedGeneration,
            operation: .shortcut(keys: "cmd+s"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save document")
        )
        var approvalCalled = false
        let outcome = await controller.perform(shortcutReq) { req in
            approvalCalled = true
            return DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case .stale = outcome else {
            Issue.record("Expected stale outcome for unobserved shortcut, got \(outcome)")
            return
        }
        #expect(!approvalCalled)
        #expect(fixture.dispatched.isEmpty)

        // After a fresh observation, the shortcut is allowed once approved and consumes the look.
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let observedShortcut = DesktopOperationRequest(
            sessionID: session.id,
            target: obs.target,
            generation: obs.generation,
            operation: .shortcut(keys: "cmd+s"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save document")
        )
        let okOutcome = await controller.perform(observedShortcut) { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case .verified = okOutcome else {
            Issue.record("Expected verified shortcut after fresh observation, got \(okOutcome)")
            return
        }
        #expect(fixture.dispatched.count == 1)
        // Second shortcut without observing again must fail closed.
        guard case .stale = await controller.perform(observedShortcut, approve: { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected second shortcut without fresh observation to be stale")
            return
        }
        #expect(fixture.dispatched.count == 1)
    }

    @Test func zeroDispatchForMismatchedOrReplayedApproval() async throws {
        let (clock, fixture, controller) = makeHarness()
        let sessionA = controller.startSession(agentID: agentA, mode: .background)
        let obsA = try #require(await controller.observe(sessionID: sessionA.id, app: "Notes", readConsentGranted: true).value)

        let editReq = DesktopOperationRequest(
            sessionID: sessionA.id,
            target: obsA.target,
            generation: obsA.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to June", expectedValue: "June")
        )

        // 1. Approval bound to a different teammate (agentB) -> denied, zero dispatch.
        let wrongAgent = DesktopApprovalBinding.matching(editReq, agentID: agentB, approvedAt: clock.now)
        guard case .denied = await controller.perform(editReq, approve: { _ in wrongAgent }) else {
            Issue.record("Expected denied for mismatched agentID")
            return
        }
        #expect(fixture.dispatched.isEmpty)

        // 2. Approval bound to a tampered payload ("July" vs "June") -> denied, zero dispatch.
        let obsA2 = try #require(await controller.observe(sessionID: sessionA.id, app: "Notes", readConsentGranted: true).value)
        let reqJune = DesktopOperationRequest(
            sessionID: sessionA.id,
            target: obsA2.target,
            generation: obsA2.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to June", expectedValue: "June")
        )
        let reqJuly = DesktopOperationRequest(
            sessionID: sessionA.id,
            target: obsA2.target,
            generation: obsA2.generation,
            operation: .setValue(ref: "e1", text: "July"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to July", expectedValue: "July")
        )
        let tamperedBinding = DesktopApprovalBinding.matching(reqJuly, agentID: agentA, approvedAt: clock.now)
        guard case .denied = await controller.perform(reqJune, approve: { _ in tamperedBinding }) else {
            Issue.record("Expected denied for mismatched payload digest")
            return
        }
        #expect(fixture.dispatched.isEmpty)

        // 3. Replaying an already-consumed approvalID -> denied, zero additional dispatch.
        let obsA3 = try #require(await controller.observe(sessionID: sessionA.id, app: "Notes", readConsentGranted: true).value)
        let req3 = DesktopOperationRequest(
            sessionID: sessionA.id,
            target: obsA3.target,
            generation: obsA3.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        let reusedID = UUID()
        guard case .verified = await controller.perform(req3, approve: { req in
            DesktopApprovalBinding.matching(req, approvalID: reusedID, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected initial valid approval to succeed")
            return
        }
        #expect(fixture.dispatched.count == 1)

        let obsA4 = try #require(await controller.observe(sessionID: sessionA.id, app: "Notes", readConsentGranted: true).value)
        let req4 = DesktopOperationRequest(
            sessionID: sessionA.id,
            target: obsA4.target,
            generation: obsA4.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save again")
        )
        guard case .denied = await controller.perform(req4, approve: { req in
            DesktopApprovalBinding.matching(req, approvalID: reusedID, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected replayed approvalID to be denied")
            return
        }
        #expect(fixture.dispatched.count == 1)
    }

    @Test func zeroDispatchWhenSessionStoppedDuringDelayedApprovalOrEmergencyStop() async throws {
        let (clock, fixture, controller) = makeHarness()
        let sessionA = controller.startSession(agentID: agentA, mode: .background)
        let sessionB = controller.startSession(agentID: agentB, mode: .background)
        let obsA = try #require(await controller.observe(sessionID: sessionA.id, app: "Notes", preferredTarget: fixture.windowATarget, readConsentGranted: true).value)
        let obsB = try #require(await controller.observe(sessionID: sessionB.id, app: "Notes", preferredTarget: fixture.windowBTarget, readConsentGranted: true).value)

        let gate = DelayedApprovalGate()
        let reqA = DesktopOperationRequest(
            sessionID: sessionA.id,
            target: obsA.target,
            generation: obsA.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save A")
        )
        let task = Task { @MainActor in
            await controller.perform(reqA) { req in
                await gate.waitForApproval(req)
            }
        }
        let pending = await gate.waitUntilRequested()

        // Emergency stop hits while waiting on approval (e.g. double Escape).
        controller.stopAllSessions(reason: "Emergency stop")
        // Late approval arrives AFTER stop -> must still return .cancelled and dispatch zero times.
        gate.resolve(with: DesktopApprovalBinding.matching(pending, agentID: agentA, approvedAt: clock.now))
        let outcomeA = await task.value
        guard case .cancelled(_, let mayHaveCompleted) = outcomeA else {
            Issue.record("Expected cancelled outcome for stopped session, got \(outcomeA)")
            return
        }
        #expect(!mayHaveCompleted)

        // Teammate B's session was also stopped by emergency stop -> zero dispatch.
        let reqB = DesktopOperationRequest(
            sessionID: sessionB.id,
            target: obsB.target,
            generation: obsB.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Export B")
        )
        guard case .cancelled(_, let mayHaveCompletedB) = await controller.perform(reqB, approve: { req in
            DesktopApprovalBinding.matching(req, agentID: agentB, approvedAt: clock.now)
        }) else {
            Issue.record("Expected Teammate B session to be cancelled after emergency stop")
            return
        }
        #expect(!mayHaveCompletedB)
        #expect(fixture.dispatched.isEmpty)
    }

    @Test func guideAndPreviewProduceZeroDispatchAndPreviewNeverApproves() async throws {
        let (clock, fixture, controller) = makeHarness()

        // Guide mode refuses execution without asking for approval.
        let guide = controller.startSession(agentID: agentA, mode: .guide)
        let guideObs = try #require(await controller.observe(sessionID: guide.id, app: "Notes", readConsentGranted: true).value)
        var approvalCalled = false
        let guideReq = DesktopOperationRequest(
            sessionID: guide.id,
            target: guideObs.target,
            generation: guideObs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename title to June", expectedValue: "June")
        )
        guard case .denied = await controller.perform(guideReq, approve: { req in
            approvalCalled = true
            return DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected Guide mode to deny execution")
            return
        }
        #expect(!approvalCalled)
        #expect(fixture.dispatched.isEmpty)

        // Changing mode to Preview invalidates Guide's observation and requires fresh observation.
        let preview = controller.changeMode(for: agentA, to: .preview)
        #expect(controller.session(guide.id)?.state != .active)
        let staleAfterSwitch = DesktopOperationRequest(
            sessionID: preview.id,
            target: guideObs.target,
            generation: guideObs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename title to June")
        )
        guard case .stale = await controller.perform(staleAfterSwitch, approve: { _ in nil }) else {
            Issue.record("Expected stale outcome after mode switch without fresh observation")
            return
        }

        // Fresh observation in Preview returns .previewed with bounds, zero execution, and zero approval calls.
        let previewObs = try #require(await controller.observe(sessionID: preview.id, app: "Notes", readConsentGranted: true).value)
        let previewReq = DesktopOperationRequest(
            sessionID: preview.id,
            target: previewObs.target,
            generation: previewObs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename title to June", expectedValue: "June")
        )
        let previewOutcome = await controller.perform(previewReq) { req in
            approvalCalled = true
            return DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case let .previewed(summary, bounds, conditional) = previewOutcome else {
            Issue.record("Expected previewed outcome, got \(previewOutcome)")
            return
        }
        #expect(summary == "Rename title to June")
        #expect(bounds == previewObs.control(for: "e1")?.bounds)
        #expect(!conditional)
        #expect(!approvalCalled)
        #expect(fixture.dispatched.isEmpty)
    }

    @Test func secureFieldTriggersHandOverAndSuspendsOtherSessionsAcrossCrew() async throws {
        let (clock, fixture, controller) = makeHarness(revalidateLiveTarget: false)
        let sessionA = controller.startSession(agentID: agentA, mode: .background)
        let sessionB = controller.startSession(agentID: agentB, mode: .guide)
        let obsA = try #require(await controller.observe(sessionID: sessionA.id, app: "Notes", preferredTarget: fixture.windowATarget, readConsentGranted: true).value)
        _ = try #require(await controller.observe(sessionID: sessionB.id, app: "Notes", preferredTarget: fixture.windowBTarget, readConsentGranted: true).value)

        // Secure field value is never exposed in observation.
        #expect(obsA.control(for: "e3")?.value == nil)
        #expect(!obsA.outline.contains("super-secret-value"))

        // Attempting to type into the password field triggers handover with zero dispatch.
        let passwordReq = DesktopOperationRequest(
            sessionID: sessionA.id,
            target: obsA.target,
            generation: obsA.generation,
            operation: .setValue(ref: "e3", text: "secret"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Enter password")
        )
        let handOverOutcome = await controller.perform(passwordReq) { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case .handOverRequired(_, let appName) = handOverOutcome else {
            Issue.record("Expected handOverRequired for secure field, got \(handOverOutcome)")
            return
        }
        #expect(appName == "Notes")
        #expect(controller.isHandOverSuspended)
        #expect(fixture.dispatched.isEmpty)

        // While Teammate A is in handover, Teammate B's observation is ALSO suspended (ADR 0025, 0058).
        guard case .blocked(.handOverRequired) = await controller.observe(
            sessionID: sessionB.id, app: "Notes", preferredTarget: fixture.windowBTarget, readConsentGranted: true
        ) else {
            Issue.record("Expected Teammate B observation to be suspended during Teammate A handover")
            return
        }

        // Ending handover lets Teammate B observe again cleanly.
        controller.endHandOver(sessionID: sessionA.id)
        #expect(!controller.isHandOverSuspended)
        _ = try #require(await controller.observe(
            sessionID: sessionB.id, app: "Notes", preferredTarget: fixture.windowBTarget, readConsentGranted: true
        ).value)
    }

    @Test func unknownExecutionOutcomeIsNotRetriedAndBudgetsExhaustDeterministically() async throws {
        let budgets = DesktopBudgets(
            maxObservationsPerSession: 3,
            maxActionsPerSession: 2,
            maxReadRetries: 1,
            maxPostDispatchRetries: 0,
            maxSessionDuration: 60,
            observationMaxAge: 10,
            operationTimeout: 5,
            maxCaptureImagesPerAnswer: 1,
            maxCaptureDimension: 800,
            maxCaptureBytes: 1_000
        )
        let (clock, fixture, controller) = makeHarness(budgets: budgets)
        let session = controller.startSession(agentID: agentA, mode: .background)

        // 1. Read retry budget: 1 transient error succeeds on retry; 2 consecutive errors exceed maxReadRetries (1).
        fixture.failNextObservations(1)
        let obs1 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        #expect(controller.session(session.id)?.readRetryCount == 1)

        // 2. Generic/unconfirmed execution returns .unknown(mayHaveCompleted: true) and is NEVER retried (dispatched == 1).
        fixture.setNextExecution(report: DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "Done."))
        let req1 = DesktopOperationRequest(
            sessionID: session.id,
            target: obs1.target,
            generation: obs1.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save")
        )
        let unknownOutcome = await controller.perform(req1) { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case .unknown(_, let mayHaveCompleted) = unknownOutcome else {
            Issue.record("Expected unknown outcome for generic unverified report, got \(unknownOutcome)")
            return
        }
        #expect(mayHaveCompleted)
        #expect(fixture.dispatched.count == 1)

        // 3. Second action consumes action budget (2/2).
        fixture.setNextExecution(report: DesktopExecutionReport(dispatched: true, effectVerified: true, detail: "Done."))
        let obs2 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let req2 = DesktopOperationRequest(
            sessionID: session.id,
            target: obs2.target,
            generation: obs2.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save again")
        )
        guard case .verified = await controller.perform(req2, approve: { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected second action to succeed")
            return
        }
        #expect(fixture.dispatched.count == 2)

        // 4. Third action hits action budget exhaustion (maxActionsPerSession = 2) -> denied, zero dispatch.
        let obs3 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let req3 = DesktopOperationRequest(
            sessionID: session.id,
            target: obs3.target,
            generation: obs3.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save third time")
        )
        guard case .denied = await controller.perform(req3, approve: { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected action budget exhaustion to deny third action")
            return
        }
        #expect(fixture.dispatched.count == 2)

        // 5. Fourth observation hits observation budget exhaustion (maxObservationsPerSession = 3).
        guard case .blocked(.denied) = await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true) else {
            Issue.record("Expected observation budget exhaustion on 4th observation")
            return
        }

        // 6. Session time limit exhaustion via injected clock.
        let timedSession = controller.startSession(agentID: agentB, mode: .background)
        clock.advance(by: 61)
        guard case .blocked(.cancelled) = await controller.observe(sessionID: timedSession.id, app: "Notes", readConsentGranted: true) else {
            Issue.record("Expected expired session to cancel observation")
            return
        }
        if case .expired = controller.session(timedSession.id)?.state {
            // Expected.
        } else {
            Issue.record("Expected session state to become .expired")
        }
    }

    // MARK: Phase 0 Review Regression Tests (Findings 1, 3, 4, 5)

    /// Regression for Finding 1: two concurrent callers using the same approval while the first
    /// is suspended in `revalidateTarget` dispatch at most once, respect `maxActionsPerSession = 1`,
    /// and the rejected duplicate does not interfere with the valid pending operation or a newer observation.
    @Test func concurrentDuplicatePerformDispatchesOnceAndNeverConsumesNewerObservation() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let revalidationGate = ControlledGate()

        let controller = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            budgets: DesktopBudgets(maxActionsPerSession: 1),
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable target in
                await revalidationGate.enterAndWaitForRelease()
                return target
            }
        )

        let session = controller.startSession(agentID: agentA, mode: .background)
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let req = DesktopOperationRequest(
            sessionID: session.id,
            target: obs.target,
            generation: obs.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        let binding = DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)

        let firstTask = Task { @MainActor in
            await controller.perform(req) { _ in binding }
        }
        await revalidationGate.waitUntilEntered()

        // Duplicate caller arrives while first is suspended in `revalidateTarget`.
        // It must be rejected immediately without clearing `latestObservation` or disturbing `firstTask`.
        let duplicateOutcome = await controller.perform(req) { _ in binding }
        guard case .denied = duplicateOutcome else {
            Issue.record("Expected concurrent duplicate to be denied immediately, got \(duplicateOutcome)")
            return
        }
        #expect(controller.session(session.id)?.latestObservation?.generation == obs.generation)

        // Release firstTask: it completes cleanly with exactly one dispatch.
        revalidationGate.release()
        let firstOutcome = await firstTask.value
        guard case .verified = firstOutcome else {
            Issue.record("Expected first valid operation to succeed, got \(firstOutcome)")
            return
        }
        #expect(fixture.dispatched.count == 1)

        // A stale duplicate using `obs.generation` after a newer observation arrives must not wipe the newer observation.
        let newerObs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let staleOutcome = await controller.perform(req) { _ in binding }
        guard case .stale = staleOutcome else {
            Issue.record("Expected stale outcome for old generation, got \(staleOutcome)")
            return
        }
        #expect(controller.session(session.id)?.latestObservation?.generation == newerObs.generation)
        #expect(fixture.dispatched.count == 1)
    }

    /// Regression for Finding 3: require live target validation before mutation and recheck
    /// enablement, cancellation, capability, session, target, generation, age, budget and binding
    /// after the last `await`.
    @Test(arguments: ["disable", "cancel", "expire", "noValidation", "capabilityLost"])
    func lateApprovalNeverDispatches(_ scenario: String) async throws {
        final class Switch: @unchecked Sendable { var on = true }

        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let enabled = Switch()
        let controller = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            isEnabled: { enabled.on },
            revalidateTarget: scenario == "noValidation" ? nil : { @Sendable target in
                if scenario == "expire" { clock.advance(by: 31) }
                if scenario == "capabilityLost" {
                    fixture.setBackend(kind: .nativeAX, capabilities: [.listApps, .observeAX], supportedModes: [])
                }
                return target
            }
        )
        let session = controller.startSession(agentID: agentA, mode: .background)
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let request = DesktopOperationRequest(
            sessionID: session.id,
            target: obs.target,
            generation: obs.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        let task = Task { @MainActor in
            await controller.perform(request) { req in
                if scenario == "disable" { enabled.on = false }
                if scenario == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
                if scenario == "noValidation" { fixture.switchToWindowB() }
                return .matching(req, agentID: session.agentID, approvedAt: clock.now)
            }
        }
        let outcome = await task.value
        #expect(fixture.dispatched.isEmpty, "scenario \(scenario) dispatched unexpectedly with outcome \(outcome)")
        if case .verified = outcome {
            Issue.record("scenario \(scenario) must never return .verified")
        }
    }

    /// Regression for Finding 4: enforce `operationTimeout` with injected clock across suspended
    /// observation, revalidation and post-dispatch execution; drop late responses; never retry
    /// post-dispatch; keep human approval wait distinct from backend `operationTimeout`.
    @Test func operationTimeoutEnforcedWithInjectedClockAndDistinctFromHumanApprovalWait() async throws {
        let budgets = DesktopBudgets(
            maxReadRetries: 0,
            maxSessionDuration: 300,
            observationMaxAge: 30,
            operationTimeout: 5
        )
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)

        // 1. Suspended `observe` times out when injected clock passes `operationTimeout`, and late response is dropped.
        let observeGate = ControlledGate()
        fixture.setObserveHook { await observeGate.enterAndWaitForRelease() }
        let obsController = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            budgets: budgets,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )
        let obsSession = obsController.startSession(agentID: agentA, mode: .background)
        let obsTask = Task { @MainActor in
            await obsController.observe(sessionID: obsSession.id, app: "Notes", readConsentGranted: true)
        }
        await observeGate.waitUntilEntered()
        clock.advance(by: 6)
        let timedOutObs = await obsTask.value
        guard case .blocked(.cancelled) = timedOutObs else {
            Issue.record("Expected observation timeout to cancel, got \(timedOutObs)")
            return
        }
        // Release late observation response; session must NOT record it.
        observeGate.release()
        await Task.yield()
        #expect(obsController.session(obsSession.id)?.latestObservation == nil)
        #expect(obsController.session(obsSession.id)?.boundTarget == nil)

        // 2. Suspended `revalidateTarget` times out with zero dispatch and drops late response.
        fixture.setObserveHook(nil)
        let revalidateGate = ControlledGate()
        let revalController = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            budgets: budgets,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable target in
                await revalidateGate.enterAndWaitForRelease()
                return target
            }
        )
        let revalSession = revalController.startSession(agentID: agentA, mode: .background)
        let revalObs = try #require(await revalController.observe(sessionID: revalSession.id, app: "Notes", readConsentGranted: true).value)
        let revalReq = DesktopOperationRequest(
            sessionID: revalSession.id,
            target: revalObs.target,
            generation: revalObs.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        let revalTask = Task { @MainActor in
            await revalController.perform(revalReq) { req in
                DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
            }
        }
        await revalidateGate.waitUntilEntered()
        clock.advance(by: 6)
        let revalOutcome = await revalTask.value
        guard case .cancelled(_, let mayHaveCompleted) = revalOutcome, !mayHaveCompleted else {
            Issue.record("Expected pre-dispatch revalidation timeout to return .cancelled(mayHaveCompleted: false), got \(revalOutcome)")
            return
        }
        revalidateGate.release()
        await Task.yield()
        #expect(fixture.dispatched.isEmpty)

        // 3. Suspended `execute` times out -> .unknown(mayHaveCompleted: true), 0 retries, late report ignored.
        let execGate = ControlledGate()
        fixture.setExecuteHook { await execGate.enterAndWaitForRelease() }
        let execController = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            budgets: budgets,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )
        let execSession = execController.startSession(agentID: agentA, mode: .background)
        let execObs = try #require(await execController.observe(sessionID: execSession.id, app: "Notes", readConsentGranted: true).value)
        let execReq = DesktopOperationRequest(
            sessionID: execSession.id,
            target: execObs.target,
            generation: execObs.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        let execTask = Task { @MainActor in
            await execController.perform(execReq) { req in
                DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
            }
        }
        await execGate.waitUntilEntered()
        clock.advance(by: 6)
        let execOutcome = await execTask.value
        guard case .unknown(_, let postMayHaveCompleted) = execOutcome, postMayHaveCompleted else {
            Issue.record("Expected post-dispatch timeout to return .unknown(mayHaveCompleted: true), got \(execOutcome)")
            return
        }
        execGate.release()
        await Task.yield()
        #expect(fixture.dispatched.count == 1)

        // 4. Human approval taking 12 s (> 5 s operationTimeout, < 30 s observationMaxAge) still succeeds
        // when backend calls complete within `operationTimeout`.
        fixture.setExecuteHook(nil)
        let humanObs = try #require(await execController.observe(sessionID: execSession.id, app: "Notes", readConsentGranted: true).value)
        let humanReq = DesktopOperationRequest(
            sessionID: execSession.id,
            target: humanObs.target,
            generation: humanObs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to June", expectedValue: "June")
        )
        let humanOutcome = await execController.perform(humanReq) { req in
            clock.advance(by: 12) // Human thinks for 12 s (> 5 s operationTimeout).
            return DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case .verified(_, let postObs) = humanOutcome else {
            Issue.record("Expected human approval wait < observationMaxAge to succeed, got \(humanOutcome)")
            return
        }
        #expect(postObs?.control(for: "e1")?.value == "June")
    }

    /// Regression for Finding 5: post-action observation must confirm expected value before claiming `.verified`.
    @Test func postActionValueMismatchReturnsUnknownInsteadOfVerified() async throws {
        let (clock, fixture, controller) = makeHarness()
        fixture.setApplyTitleEdit(false) // Backend dispatches without changing "April" -> "June".
        let session = controller.startSession(agentID: agentA, mode: .background)
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let req = DesktopOperationRequest(
            sessionID: session.id,
            target: obs.target,
            generation: obs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to June", expectedValue: "June")
        )
        let outcome = await controller.perform(req) { r in
            DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now)
        }
        guard case .unknown(_, let mayHaveCompleted) = outcome, mayHaveCompleted else {
            Issue.record("Expected .unknown when post-action observation does not match expected value, got \(outcome)")
            return
        }
        #expect(fixture.dispatched.count == 1)
    }
}

// MARK: End-to-end AppModel dispatch, generation binding and mode regression tests

@MainActor
@Suite("Other apps mode enforcement in AppModel", .serialized)
struct AppModelDesktopModeTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test(arguments: [DesktopMode.guide, DesktopMode.preview])
    func guideAndPreviewBlockAllMutationsIncludingConnectorsCommandsFilesAndHandoffs(mode: DesktopMode) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        let connectorClient = FakeMCPClient(tools: [MCPTool(name: "delete_issue", summary: "Delete an issue")])
        let provider = ScriptedProvider([
            [call("list_open_apps", "{}")],
            [
                call("click_in_app", #"{"app":"Safari","ref":"e2"}"#, id: "c1"),
                call("type_in_app", #"{"app":"Safari","ref":"e3","text":"hi"}"#, id: "c2"),
                call("press_keys", #"{"app":"Safari","keys":"cmd+s"}"#, id: "c3"),
                call("write_file", #"{"path":"sneaky.txt","content":"mutated"}"#, id: "c4"),
                call("run_command", #"{"command":"echo hi"}"#, id: "c5"),
                call("ask_teammate", #"{"teammate":"Rentals","message":"do it for me"}"#, id: "c6"),
                call("use_connector_tool", #"{"tool":"tracker__delete_issue","arguments":{}}"#, id: "c7"),
                call("tracker__delete_issue", #"{}"#, id: "c8"),
            ],
            [.text("I can only explain or preview in this mode.")],
        ])

        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            makeConnectorClient: { _, _ in connectorClient },
            desktop: desktop
        ).offeringEveryTool()

        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        // Attach a connector to the teammate to verify connector dispatch is also blocked.
        let connector = model.addConnector(Connector(name: "tracker", transport: .stdio(command: "/usr/bin/true", arguments: [])))
        var updatedAgent = agent
        updatedAgent.connectors.append(AgentConnector(connectorID: connector.id, allowsReadOnly: true))
        model.updateAgent(updatedAgent)

        model.setDesktopMode(mode, for: agent.id)
        model.send("help me with Safari", to: agent.id)
        await model.waitForReply(agent.id)

        // Read-only list_open_apps ran cleanly.
        let messages = model.messages(for: agent.id)
        let listedApps = messages.contains { $0.activity?.kind == .openApps && $0.activity?.status == .done }
        #expect(listedApps)
        // Zero mutations occurred across desktop, files, commands, connectors or handoffs.
        #expect(desktop.actions.isEmpty)
        #expect(connectorClient.callRecords.isEmpty)
        let sneakyPath = model.workspace(for: agent.id).root.appendingPathComponent("sneaky.txt")
        #expect(!FileManager.default.fileExists(atPath: sneakyPath.path))
        let operateCards = messages.filter { $0.activity?.kind == .operate }
        let handoffCards = messages.filter { $0.handoff != nil }
        #expect(operateCards.isEmpty)
        #expect(handoffCards.isEmpty)

        // 1 read-only tool turn (list_open_apps) followed by 8 blocked mutating tool turns.
        let toolTurns = provider.received[2].turns.filter { $0.role == .tool }
        #expect(toolTurns.count == 9)
        #expect(toolTurns.first?.content?.contains("Safari") == true)
        for turn in toolTurns.dropFirst() {
            #expect(turn.content?.contains("\(mode.displayName) mode is read-only") == true)
        }
    }

    @Test func backgroundModeRequiresFreshLookForPressKeysWhileLegacyPathPreservesBehavior() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        let provider = ScriptedProvider([
            [call("press_keys", #"{"app":"Notes","keys":"cmd+s"}"#)],
            [.text("I need to look first.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: desktop
        ).offeringEveryTool()
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)

        // In Background mode (new path), unobserved press_keys is refused before any approval card.
        model.setDesktopMode(.background, for: agent.id)
        model.send("save notes", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(desktop.actions.isEmpty)
        let operateCards = model.messages(for: agent.id).filter { $0.activity?.kind == .operate }
        #expect(operateCards.isEmpty)
        #expect(provider.received[1].turns.last?.content?.contains("Look at Notes first") == true)
    }

    /// Regression for Finding 2: pending Background card invalidated on switching to Guide,
    /// switching to Guide and BACK to Background, turning Other apps off, or stopping.
    @Test(arguments: ["switchToGuide", "switchToGuideAndBack", "turnOffComputerUse", "stopTeammate"])
    func pendingBackgroundCardIsInvalidatedOnModeSwitchOffOrStop(_ trigger: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let desktop = FakeDesktop()
        desktop.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Finished")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: desktop,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)
        model.setDesktopMode(.background, for: id)
        model.send("Pin note", to: id)

        await eventually { model.isWaitingForApproval(id) }
        let look = try #require(model.pendingApproval(of: id))
        model.resolveApproval(look.id, approve: true)

        await eventually { model.pendingApproval(of: id)?.activity.kind == .operate }
        let click = try #require(model.pendingApproval(of: id))

        switch trigger {
        case "switchToGuide":
            model.setDesktopMode(.guide, for: id)
        case "switchToGuideAndBack":
            model.setDesktopMode(.guide, for: id)
            model.setDesktopMode(.background, for: id)
        case "turnOffComputerUse":
            model.setComputerUse(false)
        case "stopTeammate":
            model.stop(id)
        default:
            Issue.record("Unknown trigger \(trigger)")
        }

        // Even if a late approval resolves true, the invalidated card must never dispatch.
        model.resolveApproval(click.id, approve: true)
        await model.waitForReply(id)
        #expect(fixture.dispatched.isEmpty, "trigger \(trigger) allowed a stale click")
        #expect(desktop.actions.isEmpty, "trigger \(trigger) allowed a stale CLI click")
    }

    /// Regression for Finding 2: a late `look_at_app` read completing after a mode bounce or switch-off
    /// must be rejected and must not populate cached looks or grants.
    @Test(arguments: ["modeBounce", "turnOff"])
    func lateLookAtAppReadIsRejectedAndNeverPopulatesLooks(_ trigger: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = SuspendedReadDesktop()
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("click_in_app", #"{"app":"Safari","ref":"e2"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: desktop
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)
        model.setDesktopMode(.background, for: id)
        model.send("Look and click", to: id)

        await eventually { model.isWaitingForApproval(id) }
        let look = try #require(model.pendingApproval(of: id))
        model.resolveApproval(look.id, approve: true)

        // Wait until `desktop.look(at: "Safari")` is actively suspended in flight.
        await desktop.gate.waitUntilEntered()

        if trigger == "modeBounce" {
            // Switch to Guide and back to Background while read is in flight.
            model.setDesktopMode(.guide, for: id)
            model.setDesktopMode(.background, for: id)
        } else {
            model.setComputerUse(false)
        }

        // Release the late read response.
        desktop.gate.release()
        await model.waitForReply(id)

        // Late read was discarded; click_in_app had no valid look and dispatched zero actions.
        #expect(desktop.actions.isEmpty, "trigger \(trigger) leaked a late read")
        let operateCards = model.messages(for: id).filter { $0.activity?.kind == .operate }
        #expect(operateCards.isEmpty)
        let lookCard = try #require(model.messages(for: id).first { $0.activity?.kind == .lookAt })
        #expect(lookCard.activity?.status == .denied)
    }

    /// Regression for Finding 2: unsupported Drive mode fails closed in the active AppModel mode path.
    @Test func driveModeFailsClosedInAppModelWithoutPhysicalInputCapability() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("click_in_app", #"{"app":"Safari","ref":"e2"}"#)],
            [.text("Drive is unavailable.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: desktop
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)
        model.setDesktopMode(.drive, for: id)
        model.send("Click Reload in Drive mode", to: id)

        await eventually { model.isWaitingForApproval(id) }
        let look = try #require(model.pendingApproval(of: id))
        model.resolveApproval(look.id, approve: true)
        await model.waitForReply(id)

        #expect(desktop.actions.isEmpty)
        let operateCards = model.messages(for: id).filter { $0.activity?.kind == .operate }
        #expect(operateCards.isEmpty)
        #expect(provider.received[2].turns.last?.content?.contains("Drive mode is not supported") == true)
    }
}
