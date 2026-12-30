import Foundation
import MusterCore
import Testing

/// Isolated offline Drive sink simulating an isolated test app receiving pointer/modifier events.
final class IsolatedDriveTestSink: DriveInputSink, @unchecked Sendable {
    private let lock = NSLock()
    var trusted = true
    var foregroundTarget: DesktopTarget
    var posted: [DriveInputEvent] = []
    var onPost: (@Sendable (DriveInputEvent, Int) async -> Void)?

    init(foregroundTarget: DesktopTarget) {
        self.foregroundTarget = foregroundTarget
    }

    func isAccessibilityTrusted() -> Bool { lock.withLock { trusted } }
    func currentForegroundTarget() -> DesktopTarget? { lock.withLock { foregroundTarget } }

    func post(_ event: DriveInputEvent) async throws {
        let (count, hook) = lock.withLock { () -> (Int, (@Sendable (DriveInputEvent, Int) async -> Void)?) in
            posted.append(event)
            return (posted.count, onPost)
        }
        if let hook { await hook(event, count) }
    }
}

@MainActor
@Suite("Phase 6: Experimental Drive guards and mid-drag interruption")
struct DesktopDriveTests {
    let target = DesktopTarget(
        app: DesktopAppInstance(appName: "CanvasTestApp", bundleID: "com.example.CanvasTest", processID: 8800),
        window: DesktopWindowID(windowID: "canvas-1", title: "Canvas Test")
    )

    @Test func driveIsDisabledByDefaultAndRequiresAllFivePreconditions() async {
        let sink = IsolatedDriveTestSink(foregroundTarget: target)
        let guarder = DriveSessionGuard(sink: sink)
        let sequence: [DriveInputEvent] = [.mouseDown(x: 10, y: 10), .mouseUp(x: 10, y: 10)]

        // Default preconditions keep Drive disabled.
        let defaultReport = await guarder.runSequence(sequence, boundTarget: target, preconditions: DrivePreconditions())
        guard case .unsupported = defaultReport.outcome else {
            Issue.record("Default Drive preconditions must fail closed, got \(defaultReport.outcome)")
            return
        }
        #expect(defaultReport.postedEvents.isEmpty)
        #expect(defaultReport.discardedQueuedCount == 2)

        // Missing armed stop controls fails closed.
        let missingStop = DrivePreconditions(
            experimentalEnabled: true,
            perSessionOptIn: true,
            exclusiveDesktopOwnership: true,
            visibleStatusShown: true,
            stopControlsArmed: false
        )
        let noStopReport = await guarder.runSequence(sequence, boundTarget: target, preconditions: missingStop)
        guard case .unsupported = noStopReport.outcome else {
            Issue.record("Drive without armed stop controls must fail closed")
            return
        }
        #expect(sink.posted.isEmpty)
    }

    @Test func midDragHumanInterruptionStopsImmediatelyCleansUpModifiersAndDropsQueuedEvents() async {
        let clock = MutableDesktopClock()
        let sink = IsolatedDriveTestSink(foregroundTarget: target)
        let guarder = DriveSessionGuard(sink: sink, clock: { clock.now })

        let fullPreconditions = DrivePreconditions(
            experimentalEnabled: true,
            perSessionOptIn: true,
            exclusiveDesktopOwnership: true,
            visibleStatusShown: true,
            stopControlsArmed: true
        )

        // Sequence: hold Shift (56) + Cmd (55), mouseDown, drag step 1, drag step 2, drag step 3, mouseUp, release modifiers.
        let dragSequence: [DriveInputEvent] = [
            .modifierDown(keyCode: 56),
            .modifierDown(keyCode: 55),
            .mouseDown(x: 100, y: 100),
            .mouseDrag(x: 150, y: 120),
            .mouseDrag(x: 220, y: 160),
            .mouseDrag(x: 300, y: 200),
            .mouseUp(x: 300, y: 200),
            .modifierUp(keyCode: 55),
            .modifierUp(keyCode: 56),
        ]

        // Simulate human moving mouse right after the first drag step (event #4).
        sink.onPost = { _, count in
            if count == 4 {
                await MainActor.run {
                    guarder.interrupt(reason: .humanPointerInput)
                }
            }
        }

        let report = await guarder.runSequence(dragSequence, boundTarget: target, preconditions: fullPreconditions)
        guard case .cancelled(_, let mayHaveCompleted) = report.outcome, mayHaveCompleted else {
            Issue.record("Mid-drag interruption must return .cancelled(mayHaveCompleted: true), got \(report.outcome)")
            return
        }
        #expect(report.interruptReason == .humanPointerInput)
        #expect(report.stopLatencySeconds == 0)
        // Exactly 4 events posted before interruption; remaining 5 queued events discarded!
        #expect(report.postedEvents.count == 4)
        #expect(report.discardedQueuedCount == 5)
        // Held mouse button AND both held modifiers (55, 56) were cleanly released in LIFO order!
        #expect(report.cleanupEvents == [
            .mouseUp(x: 150, y: 120),
            .modifierUp(keyCode: 55),
            .modifierUp(keyCode: 56),
        ])
        #expect(guarder.heldModifiers.isEmpty)
        #expect(guarder.heldMousePoint == nil)
    }

    @Test(arguments: [
        DriveInterruptReason.unexpectedFocusChange,
        DriveInterruptReason.systemSleep,
        DriveInterruptReason.screenLocked,
        DriveInterruptReason.permissionLost,
    ])
    func focusChangeSleepLockAndPermissionLossAbortAndReleaseModifiers(_ reason: DriveInterruptReason) async {
        let clock = MutableDesktopClock()
        let sink = IsolatedDriveTestSink(foregroundTarget: target)
        let guarder = DriveSessionGuard(sink: sink, clock: { clock.now })
        let otherTarget = DesktopTarget(
            app: DesktopAppInstance(appName: "Mail", processID: 9999),
            window: DesktopWindowID(windowID: "mail-1", title: "Inbox")
        )

        sink.onPost = { _, count in
            if count == 1 {
                switch reason {
                case .unexpectedFocusChange:
                    sink.foregroundTarget = otherTarget
                case .permissionLost:
                    sink.trusted = false
                case .systemSleep, .screenLocked:
                    await MainActor.run { guarder.interrupt(reason: reason) }
                default:
                    break
                }
            }
        }

        let sequence: [DriveInputEvent] = [
            .modifierDown(keyCode: 55),
            .keyPress(keyCode: 8),
            .modifierUp(keyCode: 55),
        ]
        let report = await guarder.runSequence(
            sequence,
            boundTarget: target,
            preconditions: DrivePreconditions(
                experimentalEnabled: true,
                perSessionOptIn: true,
                exclusiveDesktopOwnership: true,
                visibleStatusShown: true,
                stopControlsArmed: true
            )
        )
        guard case .cancelled = report.outcome else {
            Issue.record("Expected cancellation for \(reason), got \(report.outcome)")
            return
        }
        #expect(report.interruptReason == reason)
        #expect(report.postedEvents == [.modifierDown(keyCode: 55)])
        #expect(report.cleanupEvents == [.modifierUp(keyCode: 55)])
        #expect(report.discardedQueuedCount == 2)
    }

    @Test func driveHoldsExclusiveDesktopOwnershipBlockingConcurrentTeammates() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .actAX, .physicalInput],
            supportedModes: [.background, .drive]
        )
        let driveGate = ControlledGate()
        fixture.setExecuteHook { await driveGate.enterAndWaitForRelease() }

        let controller = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )
        let coordinator = DesktopCoordinator(controller: controller)
        let agentA = UUID()
        let agentB = UUID()

        let driveSession = coordinator.startSession(agentID: agentA, mode: .drive)
        let otherSession = coordinator.startSession(agentID: agentB, mode: .guide)
        let obs = try #require(await coordinator.observe(sessionID: driveSession.id, app: "Notes", readConsentGranted: true).value)

        let driveTask = Task { @MainActor in
            await coordinator.perform(DesktopOperationRequest(
                sessionID: driveSession.id, target: obs.target, generation: obs.generation,
                operation: .press(ref: "e2"),
                expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Click canvas")
            )) { r in DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now) }
        }
        await driveGate.waitUntilEntered()
        #expect(coordinator.exclusiveDriveOwner == driveSession.id)

        // While Drive holds exclusive ownership, Teammate B cannot even observe!
        let blockedB = await coordinator.observe(sessionID: otherSession.id, app: "Notes", readConsentGranted: true)
        guard case .blocked(.denied) = blockedB else {
            Issue.record("Concurrent desktop work must be blocked while Drive owns the desktop, got \(blockedB)")
            return
        }

        fixture.setExecuteHook(nil)
        driveGate.release()
        _ = await driveTask.value
        #expect(coordinator.exclusiveDriveOwner == nil)
    }
}
