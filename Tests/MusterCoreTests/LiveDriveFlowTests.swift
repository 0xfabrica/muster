import Foundation
@testable import MusterCore
import Testing

/// Offline regression tests for the Live / Drive enhancements:
/// - Combined `EmergencyStopDetector` (`Esc ×2` and `⌘⇧.`)
/// - Ergonomic `DriveCursorSpeed`, `DriveQuietPeriod`, `DrivePreferences`
/// - Hybrid text steering (`submitLiveTextInstruction`) while listening or muted, never approving cards
/// - Queue removal/clearing (`removeQueuedLiveInstruction`, `clearQueuedLiveInstructions`)
/// - Explicit Drive pause/resume (`toggleLiveDrivePause`) and `isFullLiveScreenGlowActive` safety invariants
@MainActor
@Suite("Live and Drive flows", .serialized)
struct LiveDriveFlowTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    final class StubListener: LiveListening, @unchecked Sendable {
        func start(
            locale: Locale,
            endpointingPause: TimeInterval,
            onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
        ) async throws {}
        func setMuted(_ muted: Bool) {}
        func setOutputDucking(_ active: Bool) {}
        func stop() {}
    }

    struct StubLauncher: LiveAppLaunching {
        var frontApp: DesktopAppInstance? = DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 1234)
        func installedApps() -> [InstalledAppRecord] {
            [
                InstalledAppRecord(
                    bundleID: "com.apple.Safari",
                    displayName: "Safari",
                    localizedNames: ["Safari"],
                    bundleURL: URL(fileURLWithPath: "/Applications/Safari.app"),
                    isRunning: true,
                    processID: 1234
                ),
            ]
        }
        func frontmostApp() -> DesktopAppInstance? { frontApp }
        func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
            .opened(app: installedApps()[0], coldStart: false, confirmedFrontmost: true, dispatchMs: 5, confirmMs: 10)
        }
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 2.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: EmergencyStopDetector (Esc ×2 + ⌘⇧.)

    @Test func emergencyStopDetectorTriggersOnCommandShiftPeriodAndDoubleEscape() {
        var detector = EmergencyStopDetector(escapeWindow: 1.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // ⌘. without Shift must not trigger.
        #expect(detector.recordKeyDown(keyCode: EmergencyStopDetector.periodKeyCode, isRepeat: false, hasCommand: true, hasShift: false, at: t0) == nil)
        // ⌘⇧⌥. must not trigger.
        #expect(detector.recordKeyDown(keyCode: EmergencyStopDetector.periodKeyCode, isRepeat: false, hasCommand: true, hasShift: true, hasOption: true, at: t0) == nil)
        // Repeat ⌘⇧. must not trigger.
        #expect(detector.recordKeyDown(keyCode: EmergencyStopDetector.periodKeyCode, isRepeat: true, hasCommand: true, hasShift: true, at: t0) == nil)
        // Exact ⌘⇧. triggers immediately.
        #expect(detector.recordKeyDown(keyCode: EmergencyStopDetector.periodKeyCode, isRepeat: false, hasCommand: true, hasShift: true, at: t0) == .commandShiftPeriod)

        // Two Escapes within window trigger .doubleEscape.
        #expect(detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0) == nil)
        #expect(detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: true, at: t0.addingTimeInterval(0.1)) == nil)
        #expect(detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0.addingTimeInterval(0.3)) == .doubleEscape)

        // An intervening key resets the double-Escape pair.
        #expect(detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0.addingTimeInterval(2.0)) == nil)
        #expect(detector.recordKeyDown(keyCode: 0, isRepeat: false, at: t0.addingTimeInterval(2.1)) == nil)
        #expect(detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0.addingTimeInterval(2.2)) == nil)
    }

    // MARK: Drive cursor speed & preferences

    @Test func driveCursorSpeedMapsToExpectedInterpolation() {
        #expect(DriveCursorSpeed.gentle.moveSteps == 8)
        #expect(DriveCursorSpeed.gentle.smooth == true)
        #expect(DriveCursorSpeed.normal.moveSteps == 4)
        #expect(DriveCursorSpeed.normal.smooth == true)
        #expect(DriveCursorSpeed.fast.moveSteps == 1)
        #expect(DriveCursorSpeed.fast.smooth == false)

        let fastMoves = DriveMotionPlanner.interpolatedMoves(
            from: (0, 0),
            to: (400, 300),
            steps: DriveCursorSpeed.fast.moveSteps,
            smooth: DriveCursorSpeed.fast.smooth
        )
        #expect(fastMoves == [.mouseMove(x: 400, y: 300)])

        let gentleMoves = DriveMotionPlanner.interpolatedMoves(
            from: (0, 0),
            to: (400, 300),
            steps: DriveCursorSpeed.gentle.moveSteps,
            smooth: DriveCursorSpeed.gentle.smooth
        )
        #expect(gentleMoves.count == 8)
    }

    // MARK: Hybrid Live text steering, queue controls, Drive pause & screen glow

    @Test func hybridTextSteeringWorksWhileMutedAndManagesQueue() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = MusterLiveTests.GatedLiveProvider([
            .slowThen("Done checking Safari."),
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider }
        )
        model.setComputerUse(true)
        model.makeLiveListener = { StubListener() }
        model.liveAppLauncher = StubLauncher()
        let agentID = try #require(model.agents.first?.id)

        model.startLive(for: agentID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true))
        #expect(await waitUntil { model.liveSession?.micState == .listening })

        // Mute the mic — text steering still works cleanly in standard Live.
        model.toggleLiveMute()
        #expect(model.liveSession?.micState == .muted)

        model.submitLiveTextInstruction("Check the open Safari window")
        #expect(await waitUntil { model.liveSession?.workState.isBusy == true })

        // Queue two follow-up instructions via text while busy.
        model.submitLiveTextInstruction("Summarize the pricing table")
        model.submitLiveTextInstruction("Draft a short note")
        #expect(model.liveSession?.queuedInstructions == ["Summarize the pricing table", "Draft a short note"])

        let snapshot = try #require(model.liveSession)
        model.prioritizeLiveInstruction(at: 1, in: snapshot)
        #expect(model.liveSession?.queuedInstructions == ["Draft a short note", "Summarize the pricing table"])
        model.removeQueuedLiveInstruction(at: 0, in: snapshot)
        #expect(model.liveSession?.queuedInstructions.count == 2)
        let updated = try #require(model.liveSession)
        model.prioritizeLiveInstruction(at: 1, in: updated)

        // Remove the first queued item, then clear the rest without stopping active work.
        model.removeQueuedLiveInstruction(at: 0)
        #expect(model.liveSession?.queuedInstructions == ["Draft a short note"])
        for i in 1..<snapshot.budgets.maxQueuedInstructions {
            #expect(model.submitLiveTextInstruction("Research topic \(i)"))
        }
        #expect(!model.submitLiveTextInstruction("Keep this draft"))
        #expect(model.liveSession?.queuedInstructions.count == snapshot.budgets.maxQueuedInstructions)
        model.clearQueuedLiveInstructions()
        #expect(model.liveSession?.queuedInstructions.isEmpty == true)
        #expect(model.liveSession?.workState.isBusy == true)

        // Text "stop" halts the task and records lastStopReason without closing Live.
        model.submitLiveTextInstruction("stop")
        #expect(model.liveSession != nil)
        #expect(model.liveSession?.workState.isBusy == false)
        #expect(model.liveSession?.lastStopReason != nil)

        model.stopLive(reason: "Test done")
    }

    @Test func hybridTextSteeringNeverApprovesPendingCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false
        let provider = MusterLiveTests.GatedLiveProvider([
            .toolCall(name: "look_at_app", arguments: #"{"app":"Safari","reason":"Check page"}"#),
            .instant("Cancelled."),
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture,
            nativeDesktopExecutor: fixture
        )
        model.setComputerUse(true)
        model.makeLiveListener = { StubListener() }
        model.liveAppLauncher = StubLauncher()
        let agentID = try #require(model.agents.first?.id)

        model.startLive(for: agentID, desktopMode: .guide, permissions: LivePermissions(allowSessionSafeDesktop: false))
        #expect(await waitUntil { model.liveSession?.micState == .listening })

        model.submitLiveTextInstruction("Look at Safari")
        #expect(await waitUntil { model.pendingApproval(of: agentID) != nil })

        // Typed "allow" / "yes" in the steering field must NEVER approve the pending card.
        model.submitLiveTextInstruction("allow")
        model.submitLiveTextInstruction("yes")
        #expect(model.pendingApproval(of: agentID) != nil)

        model.stopLive(reason: "Test done")
    }

    @Test func drivePauseAndScreenGlowRespectSafetyInvariants() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let previousGlow = DrivePreferences.showScreenGlow
        defer { DrivePreferences.showScreenGlow = previousGlow }
        DrivePreferences.showScreenGlow = true

        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { StubListener() }
        model.liveAppLauncher = StubLauncher()
        let agentID = try #require(model.agents.first?.id)

        model.startLive(
            for: agentID,
            desktopMode: .drive,
            permissions: LivePermissions(allowLocalAppLaunch: true, allowFullLiveDrive: true)
        )
        #expect(await waitUntil { model.liveSession?.micState == .listening })

        // Idle listening: screen glow stays off until Drive is actively working or moving.
        #expect(model.isFullLiveScreenGlowActive == false)

        // Simulate active cursor movement -> screen glow turns ON.
        model.activeDriveCursor = DriveCursorIndicator(agentID: agentID, x: 200, y: 200, label: "Click")
        #expect(model.isFullLiveScreenGlowActive == true)

        // Explicit pause from capsule immediately hides screen glow and sets kill-switch flag.
        model.toggleLiveDrivePause()
        #expect(model.liveSession?.drivePausedByKillSwitch == true)
        #expect(model.isFullLiveScreenGlowActive == false)

        #expect(!model.submitLiveTextInstruction("Open Safari"))
        model.submitLiveUtterance("Scroll down")
        #expect(model.liveSession?.requiresDriveResume == true)
        #expect(model.liveSession?.isFullLiveDriveActive == false)
        #expect(model.liveSession?.activeTaskID == nil)

        // Resume from capsule re-enables Full Live Drive cleanly.
        model.toggleLiveDrivePause()
        #expect(model.liveSession?.drivePausedByKillSwitch == false)

        #expect(model.liveSession?.requiresDriveResume == false)

        // Respects user toggle to disable screen glow.
        model.activeDriveCursor = DriveCursorIndicator(agentID: agentID, x: 200, y: 200, label: "Click")
        #expect(model.isFullLiveScreenGlowActive == true)
        DrivePreferences.showScreenGlow = false
        #expect(model.isFullLiveScreenGlowActive == false)

        model.toggleLiveDrivePause()
        model.pauseLiveForHandOver()
        model.resumeLiveAfterHandOver()
        #expect(model.liveSession?.requiresDriveResume == false)
        #expect(model.liveSession?.drivePausedByKillSwitch == false)
        #expect(model.liveSession?.permissions.allowFullLiveDrive == false)

        model.stopLive(reason: "Test done")
    }
}

@Suite("Live setup choices")
struct LiveSetupChoiceTests {
    @Test func hiddenOptionsCannotGrantAccess() {
        var choices = LivePermissions(
            allowLocalAppLaunch: true, allowLocalURLOpen: true, allowSessionSafeDesktop: true,
            allowRemoteRealtimeAudio: true, allowLiveVisionFrames: true, allowFullLiveDrive: true,
            allowLiveCameraFrames: true, allowLiveTriggers: true, allowArmedExternalActions: true
        )
        let off = choices.forLiveSetup(mode: .drive, computerUse: false, spoken: true, realtime: false)
        #expect(off == LivePermissions(allowLocalAppLaunch: false, allowSpokenOutput: true))
        let chat = choices.forLiveSetup(mode: nil, computerUse: true, spoken: false, realtime: false)
        #expect(chat == LivePermissions(allowLocalAppLaunch: true, allowLocalURLOpen: true))
        let guide = choices.forLiveSetup(mode: .guide, computerUse: true, spoken: false, realtime: true)
        #expect(guide.allowRemoteRealtimeAudio)
        #expect(!guide.allowFullLiveDrive && !guide.allowLiveVisionFrames && !guide.allowLiveCameraFrames)
        #expect(!guide.allowLiveTriggers && !guide.allowArmedExternalActions)
        choices.allowLiveTriggers = false
        let drive = choices.forLiveSetup(mode: .drive, computerUse: true, spoken: false, realtime: true)
        #expect(drive.allowFullLiveDrive && drive.allowLiveCameraFrames)
        #expect(!drive.allowArmedExternalActions)
    }

    @Test func driveDoesNotEnableSensorsByItself() {
        let grants = LivePermissions(allowLocalAppLaunch: false, allowFullLiveDrive: true)
            .forLiveSetup(mode: .drive, computerUse: true, spoken: false, realtime: true)
        #expect(grants.allowLocalAppLaunch && grants.allowLocalURLOpen && grants.allowSessionSafeDesktop)
        #expect(!grants.allowRemoteRealtimeAudio && !grants.allowLiveCameraFrames && !grants.allowLiveVisionFrames)
        #expect(!grants.allowLiveTriggers && !grants.allowArmedExternalActions)
    }

    @Test func cameraWarningRequiresExplicitSelection() {
        let report = LiveReadinessReport(microphoneAuthorized: true, speechAuthorized: true,
            onDeviceSpeechAvailable: true, accessibilityTrusted: true, screenRecordingGranted: true,
            cameraAuthorized: false)
        #expect(report.missingForLive(drive: false, camera: true).isEmpty)
        #expect(report.missingForLive(drive: true, camera: false).isEmpty)
        #expect(report.missingForLive(drive: true, camera: true) == ["Camera"])
    }
}
