import AVFoundation
import Foundation
import Testing
@testable import MusterCore

/// Regressions from the audit of `5293238..1644ae2`: each test states a behavior Spec 0006 and
/// ADR 0061 promise that `1644ae2` did not keep. Nothing here posts real input.
@MainActor
@Suite("Full Live / Drive audit regressions", .serialized)
struct FullLiveDriveAuditTests {
    // MARK: Doubles

    /// Records events; can park the first one so a test can act while a sequence is mid-flight.
    private final class GatedSink: DriveInputSink, @unchecked Sendable {
        private let lock = NSLock()
        private var _posted: [DriveInputEvent] = []
        private var _trusted = true
        private var parked: CheckedContinuation<Void, Never>?
        private var shouldPark = false
        private var _hook: (@Sendable (DriveInputEvent) -> Void)?

        var posted: [DriveInputEvent] { lock.withLock { _posted } }
        var isParked: Bool { lock.withLock { parked != nil } }
        func parkNextEvent() { lock.withLock { shouldPark = true } }
        func setTrusted(_ value: Bool) { lock.withLock { _trusted = value } }
        func setHook(_ hook: (@Sendable (DriveInputEvent) -> Void)?) { lock.withLock { _hook = hook } }
        func release() {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                defer { parked = nil }
                return parked
            }
            waiting?.resume()
        }

        func isAccessibilityTrusted() -> Bool { lock.withLock { _trusted } }
        func currentForegroundTarget() -> DesktopTarget? { nil }
        func post(_ event: DriveInputEvent) async throws {
            // Same contract as CGEventDriveInputSink: nothing is posted without Accessibility.
            guard isAccessibilityTrusted() else { throw DesktopError.notTrusted }
            let (park, hook) = lock.withLock { () -> (Bool, (@Sendable (DriveInputEvent) -> Void)?) in
                _posted.append(event)
                defer { shouldPark = false }
                return (shouldPark, _hook)
            }
            hook?(event)
            if park {
                await withCheckedContinuation { continuation in lock.withLock { parked = continuation } }
            }
        }
    }

    private final class Listener: LiveListening, @unchecked Sendable {
        private let lock = NSLock()
        private var callback: (@Sendable (LiveAudioEvent) -> Void)?
        func start(locale: Locale, endpointingPause: TimeInterval, onEvent: @escaping @Sendable (LiveAudioEvent) -> Void) async throws {
            lock.withLock { callback = onEvent }
        }
        func emit(_ event: LiveAudioEvent) { lock.withLock { callback }?(event) }
        func setMuted(_ muted: Bool) {}
        func setOutputDucking(_ active: Bool) {}
        func stop() {}
    }

    private final class Launcher: LiveAppLaunching, @unchecked Sendable {
        static let safari = DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 101)
        static let passwords = DesktopAppInstance(appName: "1Password", bundleID: "com.1password.1password", processID: 202)
        static let muster = DesktopAppInstance(appName: "Muster", bundleID: "app.muster.Muster", processID: 303)
        private let lock = NSLock()
        private var front = Launcher.safari
        private var secureField = false
        func setSecureField(_ on: Bool) { lock.withLock { secureField = on } }
        func isSecureFieldFocused() -> Bool { lock.withLock { secureField } }
        func setFront(_ app: DesktopAppInstance) { lock.withLock { front = app } }
        func installedApps() -> [InstalledAppRecord] { [] }
        func frontmostApp() -> DesktopAppInstance? { lock.withLock { front } }
        func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome { .notFound(query: query) }
    }

    private final class Capturer: LiveScreenFrameCapturing, @unchecked Sendable {
        private let lock = NSLock()
        private var _masks: [[DesktopRect]] = []
        private var _during: (@MainActor () async -> Void)?
        var masks: [[DesktopRect]] { lock.withLock { _masks } }
        func setDuring(_ body: (@MainActor () async -> Void)?) { lock.withLock { _during = body } }
        var isAvailable: Bool { true }
        func captureScreenFrame(maxDimension: Int, maxBytes: Int) async -> LiveCapturedFrame? {
            await captureScreenFrame(maxDimension: maxDimension, maxBytes: maxBytes, maskedRects: [])
        }
        func captureScreenFrame(maxDimension: Int, maxBytes: Int, maskedRects: [DesktopRect]) async -> LiveCapturedFrame? {
            let during = lock.withLock { () -> (@MainActor () async -> Void)? in
                _masks.append(maskedRects)
                return _during
            }
            await during?()
            return LiveCapturedFrame(
                jpegData: FullLiveDriveAuditTests.jpeg, frameHash: UUID().uuidString, width: 1_024, height: 640,
                displayFrame: DesktopRect(x: 0, y: 0, width: 2_048, height: 1_280)
            )
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    private nonisolated static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])

    private struct Rig {
        let model: AppModel
        let lead: UUID
        let sink = GatedSink()
        let listener = Listener()
        let launcher = Launcher()
        let capturer = Capturer()
        let mailsSent: Counter
    }

    private func rig(vision: Bool = false, camera: Bool = false, external: Bool = false) async throws -> Rig {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("muster-audit-\(UUID().uuidString)")
        let mails = Counter()
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed,
            sendMail: { _, _, _, _ in mails.add() }
        )
        model.setComputerUse(true)
        let rig = Rig(model: model, lead: try #require(model.agents.first?.id), mailsSent: mails)
        model.makeLiveListener = { rig.listener }
        model.liveAppLauncher = rig.launcher
        model.liveDriveSink = rig.sink
        // The captured display belongs to the fake Safari session. AppKit windows opened by
        // other tests must not cover it. The self-protection tests supply their own windows.
        model.isOwnWindow = { _, _ in false }
        model.hasOwnKeyWindow = { false }
        model.liveScreenCapturer = rig.capturer
        model.startLive(for: rig.lead, desktopMode: .drive, permissions: LivePermissions(
            allowLiveVisionFrames: vision, allowFullLiveDrive: true, allowLiveCameraFrames: camera,
            allowLiveTriggers: true, allowArmedExternalActions: external
        ))
        #expect(await eventually { model.liveSession?.micState == .listening })
        return rig
    }

    /// Bounded wait: true as soon as `condition` holds, false after about a second.
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    private func tool(_ rig: Rig, _ name: String, _ arguments: String) async -> ToolExecutionResult {
        guard let session = rig.model.liveSession else { return .text("no session") }
        return await rig.model.executeFullLiveTool(
            name: name, argumentsJSON: arguments, agentID: rig.lead,
            sessionID: session.id, generation: session.generation
        )
    }

    private func withDraft(_ rig: Rig) throws -> UUID {
        _ = try rig.model.saveMailAccount(
            MailAccount(address: "me@example.com", name: "Work", host: "smtp.example.com", port: 465, security: .ssl),
            password: "smtp-password"
        )
        let message = ChatMessage(role: .assistant, content: "", draft: Draft(
            kind: .email, to: ["carlos@example.com"], subject: "Contrato", body: "Adjunto."
        ))
        rig.model.state.updateConversation(for: rig.lead) { $0.messages.append(message) }
        return message.id
    }

    // MARK: Kill-switch and locks

    @Test func killSwitchAlsoStopsADriveStepQueuedBehindTheRunningOne() async throws {
        let rig = try await rig()
        rig.sink.parkNextEvent()
        let first = Task { await tool(rig, "drive_type", #"{"text":"first"}"#) }
        #expect(await eventually { rig.sink.isParked })
        let second = Task { await tool(rig, "drive_type", #"{"text":"second"}"#) }
        try await Task.sleep(for: .milliseconds(30))

        rig.model.triggerDriveKillSwitch(reason: .humanPointerInput)
        rig.sink.release()
        _ = await first.value
        _ = await second.value

        #expect(rig.model.liveSession?.drivePausedByKillSwitch == true)
        #expect(!rig.sink.posted.contains(.typeText("second")), "typed after the person took control")
        rig.model.stopLive()
    }

    @Test func resumingDriveDoesNotReviveStepsStoppedByTheKillSwitch() async throws {
        let rig = try await rig()
        rig.sink.parkNextEvent()
        let first = Task { await tool(rig, "drive_type", #"{"text":"aaaaaaaabbbbbbbb"}"#) }
        #expect(await eventually { rig.sink.isParked })
        let second = Task { await tool(rig, "drive_type", #"{"text":"second"}"#) }
        try await Task.sleep(for: .milliseconds(30))
        rig.model.triggerDriveKillSwitch(reason: .humanPointerInput)
        rig.model.resumeFullLiveDriveAfterKillSwitch()
        rig.sink.release()
        _ = await first.value
        _ = await second.value
        #expect(rig.sink.posted == [.typeText("aaaaaaaa")])

        // A step asked for after resuming does run.
        _ = await tool(rig, "drive_type", #"{"text":"third"}"#)
        #expect(rig.sink.posted.last == .typeText("third"))
        rig.model.stopLive()
    }

    @Test func driveIsEngagedWhileTypingWhileArmedAndNotWhenIdle() async throws {
        let rig = try await rig()
        #expect(rig.model.driveEngagement == .idle)
        rig.sink.parkNextEvent()
        let step = Task { await tool(rig, "drive_type", #"{"text":"hello"}"#) }
        #expect(await eventually { rig.sink.isParked })
        #expect(rig.model.driveEngagement == .acting)
        rig.sink.release()
        _ = await step.value
        #expect(rig.model.driveEngagement == .idle)
        _ = rig.model.armLiveAction(trigger: .fingerSnap, title: "Mail", payload: .openApp(query: "Mail"))
        #expect(rig.model.driveEngagement == .armed)
        rig.model.triggerDriveKillSwitch(reason: .humanPointerInput)
        #expect(rig.model.driveEngagement == .idle)
        rig.model.stopLive()
    }

    @Test func driveStaysEngagedBetweenTheStepsOfOneTurn() async throws {
        let rig = try await rig()
        let run = UUID()
        rig.model.activeRunIDs[rig.lead] = run
        rig.model.liveOwnedRunID = run
        #expect(rig.model.driveEngagement == .idle, "a turn that has not used Drive leaves the pointer alone")
        _ = await tool(rig, "drive_type", #"{"text":"hello"}"#)
        #expect(rig.model.driveEngagement == .betweenSteps)
        rig.model.activeRunIDs[rig.lead] = nil
        #expect(rig.model.driveEngagement == .idle)
        rig.model.stopLive()
    }

    @Test func takeoverDetectorAddsUpSlowMovementAndIgnoresMustersOwn() {
        let start = Date(timeIntervalSince1970: 0)
        let own = DriveSyntheticEventTag.musterMagic
        var detector = DriveTakeoverDetector()
        #expect(detector.record(.pointerMoved(deltaX: 2, deltaY: 0), userData: 0, at: start) == nil)
        #expect(detector.record(.pointerMoved(deltaX: 400, deltaY: 300), userData: own, at: start) == nil)
        #expect(detector.record(.pointerMoved(deltaX: 2, deltaY: 0), userData: 0, at: start.addingTimeInterval(0.1)) == nil)
        #expect(detector.record(.pointerMoved(deltaX: 2, deltaY: 0), userData: 0, at: start.addingTimeInterval(0.2)) == .humanPointerInput)

        var bumps = DriveTakeoverDetector()
        for second in 0..<20 {
            let at = start.addingTimeInterval(Double(second) * 5)
            #expect(bumps.record(.pointerMoved(deltaX: 1, deltaY: 0), userData: 0, at: at) == nil)
        }
        #expect(bumps.record(.pointerPressed, userData: own, at: start) == nil)
        #expect(bumps.record(.pointerPressed, userData: 0, at: start) == .humanPointerInput)
        #expect(bumps.record(.keyPressed, userData: 0, at: start) == .humanKeyboardInput)
    }

    @Test func closingLiveAlsoStopsAQueuedDriveStep() async throws {
        let rig = try await rig()
        rig.sink.parkNextEvent()
        let first = Task { await tool(rig, "drive_type", #"{"text":"first"}"#) }
        #expect(await eventually { rig.sink.isParked })
        let second = Task { await tool(rig, "drive_type", #"{"text":"second"}"#) }
        try await Task.sleep(for: .milliseconds(30))

        rig.model.stopLive()
        rig.sink.release()
        _ = await first.value
        _ = await second.value
        #expect(!rig.sink.posted.contains(.typeText("second")), "typed after Live closed")
    }

    @Test func muteStopsTheRunningDriveStep() async throws {
        let rig = try await rig()
        rig.sink.parkNextEvent()
        let step = Task { await tool(rig, "drive_type", #"{"text":"aaaaaaaabbbbbbbb"}"#) }
        #expect(await eventually { rig.sink.isParked })
        rig.model.toggleLiveMute()
        rig.sink.release()
        _ = await step.value
        #expect(rig.sink.posted == [.typeText("aaaaaaaa")])
        rig.model.stopLive()
    }

    @Test func typingShowsTheDriveCursor() async throws {
        let rig = try await rig()
        rig.sink.parkNextEvent()
        let step = Task { await tool(rig, "drive_type", #"{"text":"a long text being typed"}"#) }
        #expect(await eventually { rig.sink.isParked })
        #expect(rig.model.activeDriveCursor != nil, "typing must show on screen who is doing it")
        rig.sink.release()
        _ = await step.value
        rig.model.stopLive()
    }

    @Test func driveWaitingOnAnotherTeammatesWindowWakesWhenItIsReleased() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let gate = ControlledGate()
        fixture.setExecuteHook { await gate.enterAndWaitForRelease() }
        let controller = DesktopSessionController(
            observer: fixture, executor: fixture, clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )
        let coordinator = DesktopCoordinator(controller: controller)
        let other = UUID()
        let background = coordinator.startSession(agentID: other, mode: .background)
        let seen = try #require(await coordinator.observe(sessionID: background.id, app: "Notes", readConsentGranted: true).value)
        let press = DesktopOperationRequest(
            sessionID: background.id, target: seen.target, generation: seen.generation, operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        let work = Task { @MainActor in
            await coordinator.perform(press) { DesktopApprovalBinding.matching($0, agentID: other, approvedAt: clock.now) }
        }
        await gate.waitUntilEntered()

        let finished = Counter()
        let waiting = Task { @MainActor in
            #expect(await coordinator.acquireDriveLease() != nil)
            finished.add()
        }
        try await Task.sleep(for: .milliseconds(30))
        gate.release()
        _ = await work.value
        #expect(await eventually { finished.count == 1 }, "Drive is still waiting although the window is free")
        #expect(coordinator.exclusiveDriveOwner != nil)

        // Frees the waiter when the expectation above fails, so the test itself ends.
        coordinator.emergencyStop()
        await waiting.value
    }

    @Test func aWaitingDriveEndsWhenCancelledOrStopped() async throws {
        let coordinator = DesktopCoordinator(controller: DesktopSessionController(observer: UnavailableDesktopObserver()))
        let holder = try #require(await coordinator.acquireDriveLease())
        let ended = Counter()
        func wait() -> Task<Void, Never> {
            Task { @MainActor in
                #expect(await coordinator.acquireDriveLease() == nil)
                ended.add()
            }
        }
        let first = wait()
        let second = wait()
        try await Task.sleep(for: .milliseconds(20))
        first.cancel()
        #expect(await eventually { ended.count == 1 })
        coordinator.cancelWaitingDriveLeases()
        #expect(await eventually { ended.count == 2 })
        #expect(coordinator.exclusiveDriveOwner == holder, "the step using the desktop lets go by itself")
        coordinator.releaseDriveLease(holder)
        #expect(coordinator.reservations.isEmpty)
        coordinator.emergencyStop()
        _ = await (first.value, second.value)
    }

    @Test func driveStepKeepsTheTeammatesExistingDesktopSession() async throws {
        let rig = try await rig()
        let existing = rig.model.desktopCoordinator.startSession(agentID: rig.lead, mode: .drive)
        _ = await tool(rig, "drive_key", #"{"combo":"escape"}"#)
        #expect(rig.model.desktopCoordinator.controller.session(existing.id)?.state.isActive == true)
        rig.model.stopLive()
    }

    @Test func aDriveStepEndingDoesNotEndAHandover() async throws {
        let rig = try await rig()
        rig.sink.parkNextEvent()
        let step = Task { await tool(rig, "drive_type", #"{"text":"hello"}"#) }
        #expect(await eventually { rig.sink.isParked })
        let controller = rig.model.desktopCoordinator.controller
        let current = rig.model.desktopCoordinator.startSession(agentID: rig.lead, mode: .drive)
        controller.beginHandOver(sessionID: current.id, reason: "Type the password")
        rig.model.pauseLiveForHandOver()
        #expect(controller.isHandOverSuspended)
        rig.sink.release()
        _ = await step.value
        #expect(controller.isHandOverSuspended, "the person is still typing the secret")
        rig.model.stopLive()
    }

    @Test func cleanupDoesNotReportAReleaseThatWasNeverPosted() async {
        let sink = GatedSink()
        let guarder = DriveSessionGuard(sink: sink)
        sink.setHook { event in
            if case .mouseDown = event { sink.setTrusted(false) }
        }
        let report = await guarder.runFullLiveSequence(
            [.modifierDown(keyCode: 55), .mouseDown(x: 1, y: 1), .mouseUp(x: 1, y: 1), .modifierUp(keyCode: 55)],
            preconditions: DrivePreconditions(
                experimentalEnabled: true, perSessionOptIn: true, exclusiveDesktopOwnership: true,
                visibleStatusShown: true, stopControlsArmed: true
            ),
            sensitiveAppCheck: { nil }
        )
        #expect(report.cleanupEvents.allSatisfy { sink.posted.contains($0) })
        #expect(guarder.hasUnreleasedInput)

        // Once Accessibility is back, the next step lets go first.
        sink.setHook(nil)
        sink.setTrusted(true)
        let next = await guarder.runFullLiveSequence(
            [.keyPress(keyCode: 36)],
            preconditions: DrivePreconditions(
                experimentalEnabled: true, perSessionOptIn: true, exclusiveDesktopOwnership: true,
                visibleStatusShown: true, stopControlsArmed: true
            ),
            sensitiveAppCheck: { nil }
        )
        #expect(next.cleanupEvents == [.mouseUp(x: 1, y: 1), .modifierUp(keyCode: 55)])
        #expect(sink.posted.last == .keyPress(keyCode: 36))
        #expect(!guarder.hasUnreleasedInput)
    }

    @Test func killSwitchDuringSpokenReplyLeavesLiveListening() async throws {
        let rig = try await rig()
        rig.model.liveSession?.micState = .pausedForSpeechOutput
        rig.model.triggerDriveKillSwitch(reason: .humanPointerInput)
        #expect(rig.model.liveSession?.micState == .listening)
        rig.model.stopLive()
    }

    // MARK: Privilege

    @Test func driveCannotClickMustersOwnWindow() async throws {
        let rig = try await rig()
        rig.launcher.setFront(Launcher.muster)
        let result = await tool(rig, "drive_click", #"{"x":320,"y":240,"label":"Allow"}"#)
        #expect(rig.sink.posted.isEmpty, "Drive can press Allow on its own approval card: \(result.text)")
        rig.model.stopLive()
    }

    @Test func driveCannotPressAMusterPanelFloatingOverAnotherApp() async throws {
        let rig = try await rig()
        rig.model.isOwnWindow = { x, _ in x > 500 }
        _ = await tool(rig, "drive_click", #"{"x":600,"y":240}"#)
        _ = await tool(rig, "drive_drag", #"{"from_x":100,"from_y":100,"to_x":700,"to_y":100}"#)
        #expect(rig.sink.posted.isEmpty)
        _ = await tool(rig, "drive_click", #"{"x":100,"y":100}"#)
        #expect(rig.sink.posted.contains(.mouseUp(x: 100, y: 100)), "other apps still work")

        let before = rig.sink.posted.count
        rig.model.hasOwnKeyWindow = { true }
        _ = await tool(rig, "drive_key", #"{"combo":"return"}"#)
        #expect(rig.sink.posted.count == before)
        rig.model.stopLive()
    }

    // MARK: Screen and camera

    @Test func toolCaptureIsDroppedWhenAPasswordAppComesForwardMeanwhile() async throws {
        let rig = try await rig(vision: true)
        rig.model.liveVisionStreamer.stop()
        rig.capturer.setDuring { rig.launcher.setFront(Launcher.passwords) }
        let result = await tool(rig, "capture_screen_frame", "{}")
        #expect(result.transientImages.isEmpty)
        rig.model.stopLive()
    }

    @Test func turnImageIsDroppedWhenAPasswordAppComesForwardMeanwhile() async throws {
        let rig = try await rig(vision: true)
        rig.model.liveVisionStreamer.stop()
        rig.model.liveScreenRing.clear()
        let provider = try #require(rig.model.providers.first { $0.seesPictures })
        rig.capturer.setDuring { rig.launcher.setFront(Launcher.passwords) }
        #expect(await rig.model.ephemeralFullLiveTurnImages(for: rig.lead, config: provider).isEmpty)
        rig.model.stopLive()
    }

    @Test func aFrameTakenOverAPasswordAppNeverEntersTheRing() async throws {
        let rig = try await rig()
        rig.model.stopLive()
        // The password app comes forward during the capture and is gone before the next poll.
        let launcher = rig.launcher
        let captured = Counter()
        rig.capturer.setDuring {
            guard captured.count == 0 else {
                try? await Task.sleep(for: .seconds(5))
                return
            }
            launcher.setFront(Launcher.passwords)
            try? await Task.sleep(for: .milliseconds(600))
            captured.add()
        }
        rig.model.startLive(for: rig.lead, desktopMode: .drive, permissions: LivePermissions(
            allowLiveVisionFrames: true, allowFullLiveDrive: true
        ))
        #expect(await eventually { captured.count == 1 })
        try await Task.sleep(for: .milliseconds(20))
        #expect(rig.model.liveSession?.pausedSensitiveAppName == "1Password")
        #expect(rig.model.liveScreenRing.latestFrame() == nil, "kept for the next turn once the person leaves 1Password")
        rig.model.stopLive()
    }

    @Test func toolCaptureMasksKnownProtectedFields() async throws {
        let rig = try await rig(vision: true)
        rig.model.liveVisionStreamer.stop()
        let secret = DesktopRect(x: 100, y: 100, width: 200, height: 30)
        let window = DesktopWindowID(windowID: "1", title: "Login", documentIdentity: nil)
        let session = rig.model.desktopCoordinator.startSession(agentID: rig.lead, mode: .drive)
        rig.model.typedLooks[rig.lead] = ["safari": DesktopObservation(
            target: DesktopTarget(app: Launcher.safari, window: window),
            generation: DesktopSnapshotGeneration(
                backend: session.backend, snapshotID: "s1", sequence: 1, capturedAt: .now
            ),
            outline: "",
            controls: ["e1": DesktopControl(
                ref: "e1", backendRef: "1", role: "securetextfield", label: "Password", bounds: secret,
                supportedOperations: [], sensitivity: .password
            )]
        )]
        _ = await tool(rig, "capture_screen_frame", "{}")
        #expect(rig.capturer.masks.last == [secret])
        rig.model.stopLive()
    }

    @Test func aFocusedPasswordFieldPausesCaptureDriveAndTriggers() async throws {
        let rig = try await rig(vision: true)
        #expect(rig.model.armLiveAction(trigger: .fingerSnap, title: "Mail", payload: .openApp(query: "Mail")) != nil)
        rig.launcher.setSecureField(true)
        #expect(await tool(rig, "capture_screen_frame", "{}").transientImages.isEmpty)
        _ = await tool(rig, "drive_type", #"{"text":"hello"}"#)
        #expect(rig.sink.posted.isEmpty)
        #expect(await eventually { rig.model.liveSession?.pausedSensitiveAppName == "password field in Safari" })
        #expect(rig.model.liveSession?.armedAction == nil)
        #expect(rig.model.liveScreenRing.latestGeometry() == nil)

        rig.launcher.setSecureField(false)
        #expect(await eventually { rig.model.liveSession?.pausedSensitiveAppName == nil })
        rig.model.stopLive()
    }

    @Test func drivePressingIntoAPasswordFieldStopsBeforeTyping() async throws {
        let rig = try await rig()
        let launcher = rig.launcher
        rig.sink.setHook { if $0 == .typeText("aaaaaaaa") { launcher.setSecureField(true) } }
        _ = await tool(rig, "drive_type", #"{"text":"aaaaaaaabbbbbbbb"}"#)
        #expect(rig.sink.posted == [.typeText("aaaaaaaa")])
        rig.model.stopLive()
    }

    @Test func secureFieldDetectorReadsFocusAndSecureInput() {
        typealias Focus = LiveSecureFieldDetector.Focus
        func secure(_ focus: Focus?, _ on: Bool = false) -> Bool { LiveSecureFieldDetector.isSecure(focus: focus, secureInputOn: on) }
        #expect(secure(Focus(role: "AXTextField", subrole: "AXSecureTextField")))
        #expect(secure(Focus(role: "AXTextField", placeholder: "Verification code")))
        #expect(secure(nil, true), "a web page can hide the field from Accessibility")
        #expect(!secure(Focus(role: "AXTextField", title: "Search")))
        #expect(!secure(Focus(role: "AXLink", title: "Forgot password?")))
        #expect(!secure(nil))
    }

    @Test func aFrameIsDroppedWhenItsMaskCannotBePainted() throws {
        let context = try #require(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let nowhere = DesktopRect(x: 0, y: 0, width: 0, height: 0)
        let secret = DesktopRect(x: 0, y: 0, width: 2, height: 2)
        #expect(LiveScreenMasker.maskSensitiveRegions(in: image, displayFrame: nowhere, maskedRects: [secret]) == nil)
        #expect(LiveScreenMasker.maskSensitiveRegions(in: image, displayFrame: nowhere, maskedRects: []) != nil)
    }

    @Test func aCaptureInFlightAcrossMuteAndUnmuteIsDropped() async throws {
        let rig = try await rig(vision: true)
        rig.model.liveVisionStreamer.stop()
        let model = rig.model
        rig.capturer.setDuring {
            model.toggleLiveMute()
            model.toggleLiveMute()
        }
        #expect(await tool(rig, "capture_screen_frame", "{}").transientImages.isEmpty)
        #expect(model.liveScreenRing.latestGeometry() == nil)
        rig.model.stopLive()
    }

    @Test func takingControlForgetsTheLastCameraFrame() async throws {
        let rig = try await rig(camera: true)
        let provider = try #require(rig.model.providers.first { $0.seesPictures })
        rig.model.liveLatestCameraFrame = LiveCapturedFrame(
            jpegData: Self.jpeg, frameHash: "old", width: 640, height: 480, capturedAt: .now.addingTimeInterval(-600)
        )
        rig.model.triggerDriveKillSwitch(reason: .humanPointerInput)
        rig.model.resumeFullLiveDriveAfterKillSwitch()
        #expect(await rig.model.ephemeralFullLiveTurnImages(for: rig.lead, config: provider).isEmpty)
        rig.model.stopLive()
    }

    // MARK: Armed actions

    @Test func killSwitchRightAfterTheSnapStopsTheArmedDraft() async throws {
        let rig = try await rig(external: true)
        let draft = try withDraft(rig)
        let armed = rig.model.armLiveAction(
            trigger: .fingerSnap, title: "Send", payload: .sendDraft(draftMessageID: draft, summary: "Send")
        )
        #expect(armed != nil)
        rig.model.handleLiveTriggerDetection(LiveTriggerDetection(kind: .fingerSnap, confidence: 0.9))
        rig.model.triggerDriveKillSwitch(reason: .humanKeyboardInput)
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.mailsSent.count == 0, "the email left after the person took control")
        rig.model.stopLive()
    }

    @Test func stoppingOrMutingRightAfterTheSnapStopsTheArmedDraft() async throws {
        for stop in [{ (model: AppModel) in model.stopLiveTask() }, { $0.toggleLiveMute() }] {
            let rig = try await rig(external: true)
            let draft = try withDraft(rig)
            _ = rig.model.armLiveAction(trigger: .fingerSnap, title: "Send", payload: .sendDraft(draftMessageID: draft, summary: "Send"))
            rig.model.handleLiveTriggerDetection(LiveTriggerDetection(kind: .fingerSnap, confidence: 0.9))
            stop(rig.model)
            try await Task.sleep(for: .milliseconds(80))
            #expect(rig.mailsSent.count == 0)
            rig.model.stopLive()
        }
    }

    @Test func muteDisarms() async throws {
        let rig = try await rig()
        #expect(rig.model.armLiveAction(trigger: .fingerSnap, title: "Mail", payload: .openApp(query: "Mail")) != nil)
        rig.model.toggleLiveMute()
        #expect(rig.model.liveSession?.armedAction == nil)
        rig.model.stopLive()
    }

    @Test func audioErrorLeavesNothingArmedOnScreen() async throws {
        let rig = try await rig()
        #expect(rig.model.armLiveAction(trigger: .fingerSnap, title: "Mail", payload: .openApp(query: "Mail")) != nil)
        rig.listener.emit(.interrupted(reason: "Audio input device changed."))
        #expect(await eventually { rig.model.liveSession?.micState == .error("Audio input device changed.") })
        #expect(rig.model.liveSession?.armedAction == nil)
        #expect(rig.model.liveSession?.triggersActive == false)
        rig.model.stopLive()
    }

    @Test func armedSendShortcutNeedsTheExternalOptIn() async throws {
        let rig = try await rig(external: false)
        _ = await tool(rig, "arm_trigger_action", #"{"trigger":"finger_snap","title":"Next","action":"key","combo":"cmd+shift+d"}"#)
        #expect(rig.model.liveSession?.armedAction == nil, "Mail's Send shortcut armed without the external opt-in")
        rig.model.stopLive()
    }

    @Test func armedArrowKeysNeedNoOptInButClicksAndTypingDo() {
        func external(_ events: [DriveInputEvent]?) -> Bool {
            LiveArmedActionPayload.driveSequence(events: events ?? [], summary: "").isExternalAction
        }
        #expect(!external(DriveKeyCombo.events(for: "right")))
        #expect(!external(DriveKeyCombo.events(for: "pagedown")))
        for combo in ["return", "space", "cmd+right", "cmd+shift+d"] { #expect(external(DriveKeyCombo.events(for: combo))) }
        #expect(external(DriveMotionPlanner.clickSequence(from: nil, at: (1, 1))))
        #expect(external([.typeText("x")]))
    }

    @Test func sequencesAreDescribedFromWhatTheyDo() throws {
        #expect(DriveKeyCombo.describe(try #require(DriveKeyCombo.events(for: "shift+cmd+d"))) == "Press ⇧⌘D")
        #expect(DriveKeyCombo.describe(try #require(DriveKeyCombo.events(for: "enter"))) == "Press Return")
        #expect(DriveKeyCombo.describe(DriveMotionPlanner.clickSequence(from: nil, at: (200, 140))) == "Click at (200, 140)")
    }

    @Test func anArmedDraftDiscardedMeanwhileIsNotSent() async throws {
        let rig = try await rig(external: true)
        let draft = try withDraft(rig)
        #expect(rig.model.armLiveAction(trigger: .fingerSnap, title: "Send", payload: .sendDraft(draftMessageID: draft, summary: "Send")) != nil)
        rig.model.updateDraft(draft, of: rig.lead) { $0.status = .discarded }
        rig.model.handleLiveTriggerDetection(LiveTriggerDetection(kind: .fingerSnap, confidence: 0.9))
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.mailsSent.count == 0)
        #expect(rig.model.armLiveAction(trigger: .fingerSnap, title: "Send", payload: .sendDraft(draftMessageID: draft, summary: "Send")) == nil)
        rig.model.stopLive()
    }

    @Test func armedDraftShowsWhoItGoesToWhateverTheModelCallsIt() async throws {
        let rig = try await rig(external: true)
        _ = try withDraft(rig)
        _ = await tool(rig, "arm_trigger_action", #"{"trigger":"finger_snap","title":"Open Safari","action":"send_draft"}"#)
        let armed = try #require(rig.model.liveSession?.armedAction)
        #expect(armed.target == "Send email to carlos@example.com (“Contrato”)")
        rig.model.stopLive()
    }

    @Test func armedClickLandsWhereTheSameDriveClickWould() async throws {
        let rig = try await rig(vision: true, external: true)
        _ = await tool(rig, "capture_screen_frame", "{}")
        let click = await tool(rig, "drive_click", #"{"x":100,"y":100}"#)
        #expect(rig.sink.posted.contains(.mouseDown(x: 200, y: 200)), "\(click.text)")
        _ = await tool(rig, "arm_trigger_action", #"{"trigger":"finger_snap","title":"Play","action":"click","x":100,"y":100}"#)
        guard case let .driveSequence(events, _) = rig.model.liveSession?.armedAction?.payload else {
            Issue.record("not armed")
            return
        }
        #expect(events.contains(.mouseDown(x: 200, y: 200)))
        rig.model.stopLive()
    }

    // MARK: Coordinates

    @Test func spokenClickUsesWhereThePointerIsNow() async throws {
        let rig = try await rig()
        let pointer = try #require(CGEventDriveInputSink.currentCursorPoint())
        // Drive was here earlier; the person has moved the pointer since.
        rig.model.liveLastDrivePoint = (pointer.x + 400, pointer.y + 300)
        rig.model.submitLiveUtterance("haz clic")
        #expect(await eventually { rig.sink.posted.count >= 3 })
        #expect(!rig.sink.posted.contains(.mouseDown(x: pointer.x + 400, y: pointer.y + 300)))
        rig.model.stopLive()
    }

    @Test func screenPointsReachADisplayLeftOfTheMainOne() throws {
        let main = LiveCapturedFrame(
            jpegData: Self.jpeg, frameHash: "a", width: 1_024, height: 640,
            displayFrame: DesktopRect(x: 0, y: 0, width: 1_440, height: 900)
        )
        let displays = [
            DesktopRect(x: 0, y: 0, width: 1_440, height: 900),
            DesktopRect(x: -1_920, y: -200, width: 1_920, height: 1_080),
        ]
        func map(_ x: Double, _ y: Double) throws -> [Double] {
            let point = try #require(LiveScreenCoordinateMapper.mapToScreenPoints(
                x: x, y: y, space: .screenPoints, frame: main, displays: displays
            ))
            return [point.x, point.y]
        }
        #expect(try map(-500, 300) == [-500, 300])
        #expect(try map(-500, -100) == [-500, -100])
        #expect(try map(99_999, -50) == [1_439, 0], "outside every display")
    }

    @Test func normalizedCoordinatesWithoutAFrameAreNotTakenAsPoints() {
        #expect(LiveScreenCoordinateMapper.mapToScreenPoints(x: 500, y: 500, space: .normalized1000, frame: nil) == nil)
    }

    @Test func aClickOnAFrameClearedByAPauseIsRefused() async throws {
        let rig = try await rig(vision: true)
        rig.model.liveVisionStreamer.stop()
        rig.model.forgetLiveFrames()
        _ = await tool(rig, "drive_click", #"{"x":100,"y":100}"#)
        _ = await tool(rig, "drive_drag", #"{"from_x":1,"from_y":1,"to_x":9,"to_y":9}"#)
        _ = await tool(rig, "drive_click", #"{"x":500,"y":500,"coord_space":"normalized_1000"}"#)
        #expect(rig.sink.posted.isEmpty)
        _ = await tool(rig, "capture_screen_frame", "{}")
        let click = await tool(rig, "drive_click", #"{"x":100,"y":100}"#)
        #expect(rig.sink.posted.contains(.mouseDown(x: 200, y: 200)), "\(click.text)")
        rig.model.stopLive()
    }

    @Test func coordinatesReferToTheFrameTheTeammateSaw() async throws {
        let rig = try await rig(vision: true)
        rig.model.liveVisionStreamer.stop()
        _ = await tool(rig, "capture_screen_frame", "{}")
        // Muster captures another display since, which nobody has shown the teammate.
        rig.model.liveScreenRing.ingest(LiveCapturedFrame(
            jpegData: Self.jpeg, frameHash: "other", width: 1_024, height: 640,
            displayFrame: DesktopRect(x: 5_000, y: 0, width: 2_048, height: 1_280)
        ))
        let click = await tool(rig, "drive_click", #"{"x":100,"y":100}"#)
        #expect(rig.sink.posted.contains(.mouseDown(x: 200, y: 200)), "\(click.text)")
        rig.model.stopLive()
    }

    @Test func theDisplayShownIsTheOneInUse() {
        let displays = [CGRect(x: 0, y: 0, width: 1_440, height: 900), CGRect(x: -1_920, y: 0, width: 1_920, height: 1_080)]
        func index(_ window: CGRect?, _ pointer: CGPoint?) -> Int? {
            LiveScreenCoordinateMapper.displayIndex(of: displays, frontWindow: window, pointer: pointer)
        }
        #expect(index(CGRect(x: -900, y: 10, width: 1_000, height: 500), CGPoint(x: 5, y: 5)) == 1, "most of the window is there")
        #expect(index(nil, CGPoint(x: -5, y: 5)) == 1)
        #expect(index(CGRect(x: 9_000, y: 9_000, width: 10, height: 10), nil) == 0)
        #expect(LiveScreenCoordinateMapper.displayIndex(of: [], frontWindow: nil, pointer: nil) == nil)
    }

    // MARK: Double click, terminals and gestures

    @Test func quickPressesOnOneSpotCountAsADoubleClick() {
        var clicks = DriveClickCounter()
        let start = Date(timeIntervalSince1970: 0)
        let here = DriveInputEvent.mouseDown(x: 1, y: 1)
        #expect(clicks.press(here, at: start, interval: 0.5) == 1)
        #expect(clicks.press(here, at: start.addingTimeInterval(0.1), interval: 0.5) == 2)
        #expect(clicks.current == 2, "the release carries the same number")
        #expect(clicks.press(here, at: start.addingTimeInterval(2), interval: 0.5) == 1)
        #expect(clicks.press(.mouseDown(x: 9, y: 9), at: start.addingTimeInterval(2.1), interval: 0.5) == 1)
        #expect(clicks.press(.rightMouseDown(x: 9, y: 9), at: start.addingTimeInterval(2.2), interval: 0.5) == 1)
    }

    @Test func driveDoesNotTypeCommandsInATerminalWithoutFullAccess() async throws {
        let rig = try await rig()
        rig.launcher.setFront(DesktopAppInstance(appName: "Terminal", bundleID: "com.apple.Terminal", processID: 404))
        let refused = await tool(rig, "drive_type", #"{"text":"rm -rf x"}"#)
        #expect(refused.text.contains("run_command"))
        _ = await tool(rig, "drive_key", #"{"combo":"return"}"#)
        _ = await tool(rig, "drive_click", #"{"x":1,"y":1}"#)
        #expect(rig.sink.posted.isEmpty)
        _ = await tool(rig, "drive_scroll", #"{"x":1,"y":1,"delta_y":-3}"#)
        #expect(rig.sink.posted.count == 1, "reading the output is fine")

        let index = try #require(rig.model.state.agents.firstIndex { $0.id == rig.lead })
        rig.model.state.agents[index].fullAccess = true
        _ = await tool(rig, "drive_type", #"{"text":"ls"}"#)
        #expect(rig.sink.posted.last == .typeText("ls"))
        rig.model.stopLive()
    }

    @Test func onlyGesturesThatCanFireCanBeArmed() async throws {
        let rig = try await rig(camera: false)
        for trigger in ["thumbs_up", "open_palm", "hand_wave"] {
            _ = await tool(rig, "arm_trigger_action", "{\"trigger\":\"\(trigger)\",\"title\":\"Mail\",\"action\":\"open_app\",\"app\":\"Mail\"}")
            #expect(rig.model.liveSession?.armedAction == nil)
        }
        _ = await tool(rig, "arm_trigger_action", #"{"trigger":"finger_snap","title":"Mail","action":"open_app","app":"Mail"}"#)
        #expect(rig.model.liveSession?.armedAction?.isConfirmed == true, "opening an app needs no second yes")
        rig.model.stopLive()
    }

    // MARK: The person arms what can leave the Mac

    @Test func aSendTheTeammateArmsWaitsForThePerson() async throws {
        let rig = try await rig(external: true)
        let draft = try withDraft(rig)
        _ = await tool(rig, "arm_trigger_action", #"{"trigger":"finger_snap","title":"Send","action":"send_draft"}"#)
        #expect(rig.model.liveSession?.armedAction?.isConfirmed == false)
        #expect(rig.model.driveEngagement == .idle, "the person needs the pointer to press Arm")
        let snap = LiveTriggerDetection(kind: .fingerSnap, confidence: 0.9)
        rig.model.handleLiveTriggerDetection(snap)
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.mailsSent.count == 0)

        // It changed while it waited: they see the new recipient before saying yes.
        rig.model.updateDraft(draft, of: rig.lead) { $0.to = ["ana@example.com"] }
        rig.model.confirmArmedAction()
        #expect(rig.model.liveSession?.armedAction?.isConfirmed == false)
        #expect(rig.model.liveSession?.armedAction?.target.contains("ana@example.com") == true)
        rig.model.confirmArmedAction()
        #expect(rig.model.driveEngagement == .armed)
        rig.model.handleLiveTriggerDetection(snap)
        #expect(await eventually { rig.mailsSent.count == 1 })
        rig.model.stopLive()
    }

    // MARK: Speech recovery

    @Test func aBrokenRecognizerIsGivenUpAndAWorkingOneIsNot() {
        var recovery = LiveSpeechRecovery()
        #expect((0..<6).map { _ in recovery.retryDelayMs() } == [200, 400, 600, 800, 1_000, 1_200])
        #expect(recovery.retryDelayMs() == nil)
        recovery.heardSpeech()
        #expect(recovery.retryDelayMs() == 200)

        var dying = LiveSpeechRecovery()
        for _ in 0..<6 { #expect(dying.delayMs(afterTaskLived: 0.1, routine: 80) != nil) }
        #expect(dying.delayMs(afterTaskLived: 0.1, routine: 80) == nil)
        var quiet = LiveSpeechRecovery()
        for _ in 0..<100 { #expect(quiet.delayMs(afterTaskLived: 5, routine: 80) == 80) }
    }

    @Test func musicReplacesTheRecognizerLessAndLessOften() {
        var recovery = LiveSpeechRecovery()
        var waits: [TimeInterval] = []
        for _ in 0..<6 {
            waits.append(recovery.stallSeconds)
            recovery.stalled()
        }
        #expect(waits == [2, 4, 8, 16, 30, 30])
    }

    // MARK: Segmenter

    private func commit(_ text: String, in segmenter: inout LiveSpeechSegmenter, at nanos: UInt64) {
        _ = segmenter.ingestRecognizerTranscript(fullText: text, isFinal: false, nowNanos: nanos)
        #expect(segmenter.checkEndpointing(nowNanos: nanos + 2_000_000_000, pauseSeconds: 0.45, currentFullText: text) != nil)
    }

    private func partial(_ events: [LiveAudioEvent]) -> String? {
        if case let .partial(_, text, _) = events.first { return text }
        return nil
    }

    @Test func correctingAnEarlyWordDoesNotReplayTheCommittedCommand() {
        var segmenter = LiveSpeechSegmenter()
        commit("Pulsa enter", in: &segmenter, at: 1_000_000_000)
        // Same recognition task: the recognizer rewrites the committed part and adds new speech.
        let events = segmenter.ingestRecognizerTranscript(
            fullText: "Pulse enter baja un poco", isFinal: false, nowNanos: 4_000_000_000
        )
        #expect(partial(events) == "baja un poco")
    }

    @Test func aCorrectionAloneSaysNothingNewAndTheNextWordsStillArrive() {
        var segmenter = LiveSpeechSegmenter()
        commit("Siguiente pestaña", in: &segmenter, at: 1_000_000_000)
        #expect(segmenter.ingestRecognizerTranscript(fullText: "Siguientes pestaña", isFinal: false, nowNanos: 1_300_000_000).isEmpty)
        let next = segmenter.ingestRecognizerTranscript(fullText: "Siguientes pestaña haz clic", isFinal: false, nowNanos: 4_000_000_000)
        #expect(partial(next) == "haz clic")
    }

    @Test func aDifferentNumberIsADifferentCommand() {
        var segmenter = LiveSpeechSegmenter()
        commit("Pulsa cmd 2", in: &segmenter, at: 1_000_000_000)
        let events = segmenter.ingestRecognizerTranscript(fullText: "Pulsa cmd 3", isFinal: false, nowNanos: 9_000_000_000)
        #expect(partial(events) == "Pulsa cmd 3")
    }

    @Test func shrinkingRightAwayOrAtTheEndDoesNotReplay() {
        var segmenter = LiveSpeechSegmenter()
        commit("Baja un poco", in: &segmenter, at: 1_000_000_000)
        #expect(segmenter.ingestRecognizerTranscript(fullText: "Baja un", isFinal: false, nowNanos: 1_400_000_000).isEmpty)
        #expect(segmenter.ingestRecognizerTranscript(fullText: "Baja un poco", isFinal: false, nowNanos: 1_500_000_000).isEmpty)
        #expect(segmenter.ingestRecognizerTranscript(fullText: "Baja", isFinal: true, nowNanos: 9_000_000_000).isEmpty)
    }

    @Test func aFreshShortCommandIsHeardAfterALongerOneItStarts() {
        var segmenter = LiveSpeechSegmenter()
        commit("Baja un poco", in: &segmenter, at: 1_000_000_000)
        // The recognizer reset its buffer, which is the case `e7bca66` handles.
        let events = segmenter.ingestRecognizerTranscript(fullText: "Baja", isFinal: false, nowNanos: 9_000_000_000)
        #expect(partial(events) == "Baja")
    }
}
