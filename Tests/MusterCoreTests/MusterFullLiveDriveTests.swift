import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import MusterCore

@MainActor
@Suite("Full Live / Drive, multimodal streaming, kill-switch and armed triggers", .serialized)
struct MusterFullLiveDriveTests {

    private func makeStore() -> (URL, StateStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muster-fulllive-\(UUID().uuidString)")
        return (dir, StateStore(fileURL: dir.appendingPathComponent("state.json")))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<2_000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Offline test doubles

    private final class SensitiveBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: String?
        var value: String? {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
    }

    private final class MockDriveSink: DriveInputSink, @unchecked Sendable {
        private let lock = NSLock()
        var trusted = true
        var foreground: DesktopTarget?
        var posted: [DriveInputEvent] = []
        var onPost: (@Sendable (DriveInputEvent, Int) -> Void)?

        func isAccessibilityTrusted() -> Bool { lock.withLock { trusted } }
        func currentForegroundTarget() -> DesktopTarget? { lock.withLock { foreground } }
        func post(_ event: DriveInputEvent) async throws {
            let (count, hook) = lock.withLock { () -> (Int, (@Sendable (DriveInputEvent, Int) -> Void)?) in
                posted.append(event)
                return (posted.count, onPost)
            }
            hook?(event, count)
        }
        func snapshotPosted() -> [DriveInputEvent] { lock.withLock { posted } }
    }

    private final class MockLiveListener: LiveListening, @unchecked Sendable {
        private let lock = NSLock()
        private var callback: (@Sendable (LiveAudioEvent) -> Void)?
        var startedCount = 0
        var stoppedCount = 0
        var receivedSoundDetector = false

        func start(locale: Locale, endpointingPause: TimeInterval, onEvent: @escaping @Sendable (LiveAudioEvent) -> Void) async throws {
            try await start(locale: locale, endpointingPause: endpointingPause, streamPCM16: false, soundTriggerDetector: nil, onEvent: onEvent)
        }

        func start(
            locale: Locale,
            endpointingPause: TimeInterval,
            streamPCM16: Bool,
            soundTriggerDetector: (any LiveSoundTriggerDetecting)?,
            onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
        ) async throws {
            lock.withLock {
                startedCount += 1
                receivedSoundDetector = (soundTriggerDetector != nil)
                callback = onEvent
            }
        }

        func emit(_ event: LiveAudioEvent) {
            let cb = lock.withLock { callback }
            cb?(event)
        }

        func setMuted(_ muted: Bool) {}
        func setOutputDucking(_ active: Bool) {}
        func stop() {
            lock.withLock {
                stoppedCount += 1
                callback = nil
            }
        }
    }

    private final class MockLauncher: LiveAppLaunching, @unchecked Sendable {
        private let lock = NSLock()
        var front: DesktopAppInstance?
        var openedApps: [String] = []
        var openedURLs: [String] = []

        init(front: DesktopAppInstance? = DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 101)) {
            self.front = front
        }

        func setFront(_ app: DesktopAppInstance?) { lock.withLock { front = app } }

        func installedApps() -> [InstalledAppRecord] {
            [
                InstalledAppRecord(bundleID: "com.apple.Safari", displayName: "Safari", localizedNames: ["Safari"], bundleURL: URL(fileURLWithPath: "/Applications/Safari.app"), isRunning: true, processID: 101),
                InstalledAppRecord(bundleID: "com.apple.mail", displayName: "Mail", localizedNames: ["Mail"], bundleURL: URL(fileURLWithPath: "/System/Applications/Mail.app"), isRunning: true, processID: 102),
            ]
        }

        func frontmostApp() -> DesktopAppInstance? { lock.withLock { front } }

        func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
            lock.withLock { openedApps.append(query) }
            let app = installedApps().first { $0.displayName.caseInsensitiveCompare(query) == .orderedSame } ?? installedApps()[0]
            lock.withLock { front = DesktopAppInstance(appName: app.displayName, bundleID: app.bundleID, processID: app.processID ?? 101) }
            return .opened(app: app, coldStart: false, confirmedFrontmost: true, dispatchMs: 5, confirmMs: 8)
        }

        func openURL(_ url: URL, browserQuery: String?, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
            lock.withLock { openedURLs.append(url.absoluteString) }
            return .opened(app: installedApps()[0], coldStart: false, confirmedFrontmost: true, dispatchMs: 4, confirmMs: 6)
        }
    }

    private final class MockRealtimeTransport: LiveRealtimeTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _connected = false
        private var onEvent: (@Sendable (LiveRealtimeEvent) -> Void)?
        var visionFrames: [Data] = []
        var cameraFrames: [Data] = []
        var toolResults: [(id: String, name: String, output: String)] = []
        var connectedFullLiveTools = false
        var connectedNativeAudio = false
        var disconnectCount = 0

        var isConnected: Bool { lock.withLock { _connected } }

        func connect(
            endpointHost: String, model: String, apiKey: String, instructions: String,
            enableAudioInput: Bool, enableVisionFrames: Bool,
            onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
        ) async throws {
            try await connect(
                endpointHost: endpointHost, model: model, apiKey: apiKey, instructions: instructions,
                enableAudioInput: enableAudioInput, enableVisionFrames: enableVisionFrames,
                enableFullLiveDriveTools: false, enableNativeAudioOutput: false, onEvent: onEvent
            )
        }

        func connect(
            endpointHost: String, model: String, apiKey: String, instructions: String,
            enableAudioInput: Bool, enableVisionFrames: Bool,
            enableFullLiveDriveTools: Bool, enableNativeAudioOutput: Bool,
            onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
        ) async throws {
            lock.withLock {
                self._connected = true
                self.onEvent = onEvent
                self.connectedFullLiveTools = enableFullLiveDriveTools
                self.connectedNativeAudio = enableNativeAudioOutput
            }
            onEvent(.connected)
        }

        func emit(_ event: LiveRealtimeEvent) {
            let cb = lock.withLock { onEvent }
            cb?(event)
        }

        func sendUserText(_ text: String) async throws {}
        func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {}
        func sendVisionFrameJPEG(_ jpegData: Data) async throws { lock.withLock { visionFrames.append(jpegData) } }
        func sendCameraFrameJPEG(_ jpegData: Data) async throws { lock.withLock { cameraFrames.append(jpegData) } }
        func sendToolResult(callID: String, name: String, output: String) async throws {
            lock.withLock { toolResults.append((callID, name, output)) }
        }
        func cancelActiveResponse() async {}
        func disconnect() {
            lock.withLock {
                _connected = false
                disconnectCount += 1
                onEvent = nil
            }
        }
    }

    private final class MockCameraCapturer: LiveCameraCapturing, @unchecked Sendable {
        private let lock = NSLock()
        private var _running = false
        private var callback: (@Sendable (LiveCameraEvent) -> Void)?
        var startCount = 0
        var stopCount = 0

        var isRunning: Bool { lock.withLock { _running } }

        func start(fps: Double, emitJPEGFrames: Bool, detectHandGestures: Bool, onEvent: @escaping @Sendable (LiveCameraEvent) -> Void) async throws {
            lock.withLock {
                _running = true
                startCount += 1
                callback = onEvent
            }
        }

        func emit(_ event: LiveCameraEvent) {
            let cb = lock.withLock { callback }
            cb?(event)
        }

        func stop() {
            lock.withLock {
                _running = false
                stopCount += 1
                callback = nil
            }
        }
    }

    private final class MockSoundDetector: LiveSoundTriggerDetecting, @unchecked Sendable {
        func start(format: AVAudioFormat, onDetection: @escaping @Sendable (LiveTriggerDetection) -> Void) throws {}
        func analyze(buffer: AVAudioPCMBuffer, at time: AVAudioTime) {}
        func stop() {}
    }

    private final class MockAudioPlayer: LiveAudioOutputPlaying, @unchecked Sendable {
        private let lock = NSLock()
        var receivedChunks: [Data] = []
        var stopCount = 0
        func enqueuePCM16(_ data: Data, sampleRate: Double) { lock.withLock { receivedChunks.append(data) } }
        func stopImmediately() { lock.withLock { stopCount += 1 } }
    }

    private final class MockScreenCapturer: LiveScreenFrameCapturing, @unchecked Sendable {
        let validJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        var isAvailable: Bool { true }
        func captureScreenFrame(maxDimension: Int, maxBytes: Int) async -> LiveCapturedFrame? {
            LiveCapturedFrame(jpegData: validJPEG, frameHash: "hash-\(UUID().uuidString)", width: 1024, height: 640)
        }
    }

    private final class SendCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [[String]] = []
        var count: Int { lock.withLock { sent.count } }
        func record(_ recipients: [String]) { lock.withLock { sent.append(recipients) } }
    }

    private static let validJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])

    // MARK: 1. Defaults, ADR 0060 preservation, and non-Full-Live fencing

    @MainActor
    @Test func standardLiveForcesAllFullLiveGrantsOffAndPreservesADR0060() async throws {
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        let listener = MockLiveListener()
        model.makeLiveListener = { listener }
        model.liveAppLauncher = MockLauncher()
        let leadID = try #require(model.agents.first?.id)

        // Even if a caller passes vision/camera/triggers/external flags WITHOUT
        // allowFullLiveDrive == true, standard Live forces all of them OFF.
        model.startLive(
            for: leadID,
            desktopMode: .guide,
            permissions: LivePermissions(
                allowLocalAppLaunch: true,
                allowLiveVisionFrames: true,
                allowFullLiveDrive: false,
                allowLiveCameraFrames: true,
                allowLiveTriggers: true,
                allowArmedExternalActions: true
            )
        )
        await waitUntil { model.liveSession?.micState == .listening }

        let perms = model.liveSession?.permissions
        #expect(perms?.allowFullLiveDrive == false)
        #expect(perms?.allowLiveVisionFrames == false)
        #expect(perms?.allowLiveCameraFrames == false)
        #expect(perms?.allowLiveTriggers == false)
        #expect(perms?.allowArmedExternalActions == false)
        #expect(model.liveSession?.isFullLiveDriveActive == false)
        #expect(!listener.receivedSoundDetector)

        model.stopLive()
    }

    // MARK: 2. Synthetic tagging, key combos, motion planner & sensitive app filter

    @Test func syntheticTagKeyCombosMotionPlannerAndSensitiveAppFilter() {
        #expect(DriveSyntheticEventTag.isSynthetic(userData: DriveSyntheticEventTag.musterMagic))
        #expect(!DriveSyntheticEventTag.isSynthetic(userData: 0))
        #expect(!DriveSyntheticEventTag.isSynthetic(userData: 42))

        let combo = DriveKeyCombo.events(for: "cmd+shift+n")
        #expect(combo == [
            .modifierDown(keyCode: 55),
            .modifierDown(keyCode: 56),
            .keyPress(keyCode: 45),
            .modifierUp(keyCode: 56),
            .modifierUp(keyCode: 55),
        ])
        #expect(DriveKeyCombo.events(for: "return") == [.keyPress(keyCode: 36)])
        #expect(DriveKeyCombo.events(for: "unknown+key") == nil)
        #expect(DriveKeyCombo.events(for: "") == nil)

        let moves = DriveMotionPlanner.interpolatedMoves(from: (0, 0), to: (200, 100), steps: 5, smooth: true)
        #expect(moves.count == 5)
        #expect(moves.last == .mouseMove(x: 200, y: 100))

        let instant = DriveMotionPlanner.interpolatedMoves(from: (0, 0), to: (200, 100), steps: 5, smooth: false)
        #expect(instant == [.mouseMove(x: 200, y: 100)])

        let drag = DriveMotionPlanner.dragSequence(from: (10, 20), to: (110, 120), steps: 4)
        #expect(drag.first == .mouseMove(x: 10, y: 20))
        #expect(drag[1] == .mouseDown(x: 10, y: 20))
        #expect(drag.last == .mouseUp(x: 110, y: 120))

        // Sensitive password / security apps MUST pause Full Live; normal apps pass.
        #expect(LiveSensitiveAppFilter.sensitiveAppName(bundleID: "com.apple.keychainaccess", appName: "Keychain Access") != nil)
        #expect(LiveSensitiveAppFilter.sensitiveAppName(bundleID: "com.apple.Passwords", appName: "Passwords") != nil)
        #expect(LiveSensitiveAppFilter.sensitiveAppName(bundleID: "com.1password.1password", appName: "1Password") != nil)
        #expect(LiveSensitiveAppFilter.sensitiveAppName(bundleID: nil, appName: "Acceso a Llaveros") != nil)
        #expect(LiveSensitiveAppFilter.sensitiveAppName(bundleID: nil, appName: "Contraseñas") != nil)
        #expect(LiveSensitiveAppFilter.sensitiveAppName(bundleID: "com.apple.Safari", appName: "Safari") == nil)
        #expect(LiveSensitiveAppFilter.sensitiveAppName(bundleID: "com.apple.mail", appName: "Mail") == nil)
    }

    // MARK: 3. DriveSessionGuard Full Live cleanup on sensitive app & kill-switch

    @MainActor
    @Test func fullLiveDriveGuardHaltsOnSensitiveAppAndReleasesHeldButtonsAndModifiers() async {
        let sink = MockDriveSink()
        let guarder = DriveSessionGuard(sink: sink)
        let sensitive = SensitiveBox()

        sink.onPost = { _, count in
            if count == 2 {
                // Simulate user switching into 1Password mid-drag while modifier + mouse button are held!
                sensitive.value = "1Password"
            }
        }

        let preconditions = DrivePreconditions(
            experimentalEnabled: true,
            perSessionOptIn: true,
            exclusiveDesktopOwnership: true,
            visibleStatusShown: true,
            stopControlsArmed: true
        )
        let events: [DriveInputEvent] = [
            .modifierDown(keyCode: 55),
            .mouseDown(x: 100, y: 100),
            .mouseDrag(x: 200, y: 200),
            .mouseUp(x: 200, y: 200),
            .modifierUp(keyCode: 55),
        ]

        let report = await guarder.runFullLiveSequence(
            events,
            preconditions: preconditions,
            sensitiveAppCheck: { sensitive.value }
        )

        if case let .handOverRequired(_, appName) = report.outcome {
            #expect(appName == "1Password")
        } else {
            Issue.record("Expected .handOverRequired on sensitive app, got \(report.outcome)")
        }
        #expect(report.interruptReason == .sensitiveAppActive)
        #expect(report.discardedQueuedCount == 3)
        // Both held mouse button AND held Command modifier MUST be released in cleanup!
        #expect(report.cleanupEvents == [.mouseUp(x: 100, y: 100), .modifierUp(keyCode: 55)])
        #expect(guarder.heldMousePoint == nil)
        #expect(guarder.heldModifiers.isEmpty)
    }

    // MARK: 4. Gemini & OpenAI Realtime wire framing for Full Live vs standard Live

    @Test func realtimeWireFramingSeparatesStandardAndFullLiveTools() {
        let stdGemini = GeminiLiveTransport.buildSetupPayload(model: "gemini-2.5-flash", instructions: "hi")
        let stdTools = ((stdGemini["setup"] as? [String: Any])?["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]] ?? []
        let stdNames = Set(stdTools.compactMap { $0["name"] as? String })
        #expect(stdNames == ["stop_task"])

        let fullGemini = GeminiLiveTransport.buildSetupPayload(
            model: "gemini-2.5-flash",
            instructions: "hi",
            enableFullLiveDriveTools: true,
            enableNativeAudioOutput: true
        )
        let setup = fullGemini["setup"] as? [String: Any]
        let genConfig = setup?["generationConfig"] as? [String: Any]
        #expect((genConfig?["responseModalities"] as? [String]) == ["AUDIO"])
        let fullTools = (setup?["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]] ?? []
        let fullNames = Set(fullTools.compactMap { $0["name"] as? String })
        #expect(fullNames.contains("open_app"))
        #expect(fullNames.contains("open_url"))
        #expect(fullNames.contains("drive_click"))
        #expect(fullNames.contains("drive_type"))
        #expect(fullNames.contains("drive_key"))
        #expect(fullNames.contains("arm_trigger_action"))

        let stdOpenAI = OpenAIRealtimeTransport.buildSessionUpdatePayload(instructions: "hi", enableAudioInput: true)
        let stdOAINames = Set((((stdOpenAI["session"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
        #expect(stdOAINames == ["stop_task"])

        let fullOpenAI = OpenAIRealtimeTransport.buildSessionUpdatePayload(instructions: "hi", enableAudioInput: true, enableFullLiveDriveTools: true)
        let fullOAINames = Set((((fullOpenAI["session"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
        #expect(fullOAINames.contains("open_app"))
        #expect(fullOAINames.contains("drive_click"))
        #expect(!fullOAINames.contains("capture_screen_frame"), "its tool results carry no pictures")
    }

    // MARK: 5. End-to-end Full Live Drive + Gemini multimodal + Kill-switch + Handover revocation

    @MainActor
    @Test func fullLiveDriveExecutesModelToolsStreamsVisionAndEnforcesKillSwitchAndHandover() async throws {
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)

        let gemini = try #require(model.providers.first { $0.baseURL.host()?.lowercased() == "generativelanguage.googleapis.com" })
        let leadID = try #require(model.agents.first?.id)
        var lead = try #require(model.agent(leadID))
        lead.providerID = gemini.id
        lead.model = gemini.defaultModel
        model.updateAgent(lead)

        let listener = MockLiveListener()
        let launcher = MockLauncher()
        let transport = MockRealtimeTransport()
        let driveSink = MockDriveSink()
        let camera = MockCameraCapturer()
        let audioPlayer = MockAudioPlayer()

        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.makeLiveRealtimeTransport = { _ in transport }
        model.liveDriveSink = driveSink
        model.makeLiveCameraCapturer = { camera }
        model.makeLiveSoundTriggerDetector = { MockSoundDetector() }
        model.liveAudioOutputPlayer = audioPlayer
        model.liveScreenCapturer = MockScreenCapturer()
        model.liveFullDriveVisionFPS = 3.0

        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(
                allowLocalAppLaunch: true,
                allowLocalURLOpen: true,
                allowSpokenOutput: true,
                allowRemoteRealtimeAudio: true,
                allowLiveVisionFrames: true,
                allowFullLiveDrive: true,
                allowLiveCameraFrames: true,
                allowLiveTriggers: true,
                allowArmedExternalActions: true
            )
        )
        await waitUntil {
            model.liveSession?.micState == .listening && transport.isConnected && camera.isRunning
        }

        #expect(model.liveSession?.isFullLiveDriveActive == true)
        #expect(model.liveSession?.desktopMode == .drive)
        #expect(transport.isConnected)
        #expect(transport.connectedFullLiveTools)
        #expect(transport.connectedNativeAudio)
        #expect(camera.isRunning)
        #expect(listener.receivedSoundDetector)

        await waitUntil { model.liveSeenFrame != nil }
        let sentBeforeMute = transport.visionFrames.count
        // The callback has queued this frame, but the main actor has not handled it yet.
        camera.emit(.frame(LiveCapturedFrame(jpegData: Self.validJPEG, frameHash: "old", width: 640, height: 480)))
        model.toggleLiveMute()
        model.toggleLiveMute()
        await waitUntil { transport.visionFrames.count > sentBeforeMute }
        #expect(model.liveSeenFrame != nil)
        #expect(transport.cameraFrames.isEmpty)
        #expect(model.liveLatestCameraFrame == nil)

        // Screen stream + camera stream deliver validated JPEG frames to Gemini Live.
        camera.emit(.frame(LiveCapturedFrame(jpegData: Self.validJPEG, frameHash: "cam-1", width: 640, height: 480)))
        await waitUntil { !transport.visionFrames.isEmpty && transport.cameraFrames.count == 1 }
        #expect(!transport.visionFrames.isEmpty)
        #expect(transport.cameraFrames.count == 1)

        // Native Gemini 24 kHz audio output plays and stops on barge-in interruption.
        transport.emit(.audioOutputPCM24kHz(Data(repeating: 0x11, count: 64)))
        await waitUntil { audioPlayer.receivedChunks.count == 1 }
        #expect(audioPlayer.receivedChunks.count == 1)
        transport.emit(.interrupted)
        await waitUntil { audioPlayer.stopCount >= 1 }
        #expect(audioPlayer.stopCount >= 1)

        // Full Live model calls open_app, open_url (rejecting file://), and drive_click.
        transport.emit(.toolCall(id: "c1", name: "open_app", argumentsJSON: #"{"app":"Mail"}"#))
        transport.emit(.toolCall(id: "c2", name: "open_url", argumentsJSON: #"{"url":"file:///etc/passwd"}"#))
        transport.emit(.toolCall(id: "c3", name: "open_url", argumentsJSON: #"{"url":"https://example.com"}"#))
        transport.emit(.toolCall(id: "c4", name: "drive_click", argumentsJSON: #"{"x":320,"y":240,"label":"Compose"}"#))
        await waitUntil { transport.toolResults.count >= 4 }

        #expect(launcher.openedApps == ["Mail"])
        #expect(launcher.openedURLs == ["https://example.com"])
        #expect(driveSink.snapshotPosted().contains(.mouseDown(x: 320, y: 240)))
        #expect(driveSink.snapshotPosted().contains(.mouseUp(x: 320, y: 240)))
        #expect(transport.toolResults.first(where: { $0.id == "c2" })?.output.contains("Refused") == true)

        // Human kill-switch pauses Drive immediately and refuses subsequent Drive tool calls!
        model.triggerDriveKillSwitch(reason: .humanPointerInput)
        #expect(model.liveSession?.drivePausedByKillSwitch == true)
        #expect(model.liveSession?.isFullLiveDriveActive == false)
        let beforeKillCount = driveSink.snapshotPosted().count
        transport.emit(.toolCall(id: "c5", name: "drive_click", argumentsJSON: #"{"x":50,"y":50}"#))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(driveSink.snapshotPosted().count == beforeKillCount)

        // Explicit resume re-enables Drive; handover permanently revokes ALL Full Live permissions & camera!
        model.resumeFullLiveDriveAfterKillSwitch()
        #expect(model.liveSession?.isFullLiveDriveActive == true)

        let hoSession = model.desktopCoordinator.startSession(agentID: leadID, mode: .drive)
        model.desktopCoordinator.controller.beginHandOver(sessionID: hoSession.id, reason: "Password field")
        model.pauseLiveForHandOver()
        try? await Task.sleep(for: .milliseconds(40))

        let perms = model.liveSession?.permissions
        #expect(perms?.allowFullLiveDrive == false)
        #expect(perms?.allowLiveVisionFrames == false)
        #expect(perms?.allowLiveCameraFrames == false)
        #expect(perms?.allowLiveTriggers == false)
        #expect(perms?.allowArmedExternalActions == false)
        #expect(!camera.isRunning)
        #expect(camera.stopCount >= 1)
        #expect(transport.disconnectCount >= 1)

        model.stopLive()
    }

    // MARK: 6. Hand-pose classifier & Sound/Gesture Armed Actions (single-shot, external opt-in, open-palm stop)

    @Test func handPoseClassifierDetectsThumbsUpAndOpenPalmStopDeterministically() {
        let openPalm = HandPoseSnapshot(
            wrist: CGPoint(x: 0.5, y: 0.1),
            thumbTip: CGPoint(x: 0.3, y: 0.45), thumbIP: CGPoint(x: 0.36, y: 0.38),
            indexTip: CGPoint(x: 0.42, y: 0.85), indexPIP: CGPoint(x: 0.42, y: 0.60),
            middleTip: CGPoint(x: 0.50, y: 0.90), middlePIP: CGPoint(x: 0.50, y: 0.62),
            ringTip: CGPoint(x: 0.58, y: 0.84), ringPIP: CGPoint(x: 0.58, y: 0.60),
            littleTip: CGPoint(x: 0.66, y: 0.76), littlePIP: CGPoint(x: 0.66, y: 0.56),
            confidence: 0.92
        )
        #expect(LiveHandGestureClassifier.classify(openPalm)?.kind == .openPalmStop)

        let thumbsUp = HandPoseSnapshot(
            wrist: CGPoint(x: 0.5, y: 0.2),
            thumbTip: CGPoint(x: 0.45, y: 0.75), thumbIP: CGPoint(x: 0.46, y: 0.55),
            indexTip: CGPoint(x: 0.55, y: 0.38), indexPIP: CGPoint(x: 0.55, y: 0.45),
            middleTip: CGPoint(x: 0.56, y: 0.34), middlePIP: CGPoint(x: 0.56, y: 0.42),
            ringTip: CGPoint(x: 0.57, y: 0.30), ringPIP: CGPoint(x: 0.57, y: 0.38),
            littleTip: CGPoint(x: 0.58, y: 0.26), littlePIP: CGPoint(x: 0.58, y: 0.34),
            confidence: 0.88
        )
        #expect(LiveHandGestureClassifier.classify(thumbsUp)?.kind == .thumbsUp)

        var lowConf = thumbsUp
        lowConf.confidence = 0.3
        #expect(LiveHandGestureClassifier.classify(lowConf) == nil)
    }

    @MainActor
    @Test func fingerSnapTriggerFiresArmedDraftOnceAndOpenPalmPausesDrive() async throws {
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sentBox = SendCounter()
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            sendMail: { _, _, recipients, _ in
                sentBox.record(recipients)
            }
        )
        _ = try model.saveMailAccount(
            MailAccount(address: "me@example.com", name: "Work", host: "smtp.example.com", port: 465, security: .ssl),
            password: "smtp-password"
        )
        model.setComputerUse(true)
        let leadID = try #require(model.agents.first?.id)
        let draftMsg = ChatMessage(
            role: .assistant,
            content: "",
            draft: Draft(kind: .email, to: ["carlos@example.com"], subject: "Hola", body: "Te confirmo la reunión.")
        )
        model.state.updateConversation(for: leadID) { $0.messages.append(draftMsg) }

        let listener = MockLiveListener()
        model.makeLiveListener = { listener }
        model.liveAppLauncher = MockLauncher()
        model.makeLiveSoundTriggerDetector = { MockSoundDetector() }

        // First: with allowArmedExternalActions == false, arming a sendDraft MUST be refused.
        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(
                allowFullLiveDrive: true,
                allowLiveTriggers: true,
                allowArmedExternalActions: false
            )
        )
        await waitUntil { model.liveSession?.micState == .listening }
        let refused = model.armLiveAction(
            trigger: .fingerSnap,
            title: "Send email to Carlos",
            payload: .sendDraft(draftMessageID: draftMsg.id, summary: "Email to Carlos")
        )
        #expect(refused == nil)

        // Second: with allowArmedExternalActions == true, arming succeeds and finger snap sends ONCE!
        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(
                allowFullLiveDrive: true,
                allowLiveTriggers: true,
                allowArmedExternalActions: true
            )
        )
        await waitUntil { model.liveSession?.micState == .listening }
        let armed = model.armLiveAction(
            trigger: .fingerSnap,
            title: "Send email to Carlos",
            payload: .sendDraft(draftMessageID: draftMsg.id, summary: "Email to Carlos")
        )
        #expect(armed != nil)
        #expect(model.liveSession?.armedAction?.id == armed?.id)

        // Mismatched trigger (.thumbsUp) MUST NOT fire a .fingerSnap armed action.
        model.handleLiveTriggerDetection(LiveTriggerDetection(kind: .thumbsUp, confidence: 0.95))
        try? await Task.sleep(for: .milliseconds(40))
        #expect(sentBox.count == 0)
        #expect(model.liveSession?.armedAction != nil)

        // Real finger snap fires ONCE, clears armedAction, and duplicate snap never double-sends!
        listener.emit(.triggerDetected(LiveTriggerDetection(kind: .fingerSnap, confidence: 0.91)))
        listener.emit(.triggerDetected(LiveTriggerDetection(kind: .fingerSnap, confidence: 0.93)))
        await waitUntil { sentBox.count == 1 }
        #expect(sentBox.count == 1)
        #expect(model.liveSession?.armedAction == nil)

        // Open palm gesture immediately triggers Drive pause!
        model.handleLiveTriggerDetection(LiveTriggerDetection(kind: .openPalmStop, confidence: 0.92))
        #expect(model.liveSession?.drivePausedByKillSwitch == true)

        model.stopLive()
    }

    // MARK: 7. Non-Gemini vision brain (Anthropic) receives ephemeral screen frame without persisting to state.json

    @MainActor
    @Test func nonGeminiVisionBrainReceivesEphemeralFullLiveFrameWithoutPersisting() async throws {
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        let leadID = try #require(model.agents.first?.id)
        let provider = try #require(model.providers.first { $0.seesPictures })

        model.makeLiveListener = { MockLiveListener() }
        model.liveAppLauncher = MockLauncher()
        model.liveScreenCapturer = MockScreenCapturer()

        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(
                allowLiveVisionFrames: true,
                allowFullLiveDrive: true
            )
        )
        await waitUntil { model.liveSession?.micState == .listening }

        let frames = await model.ephemeralFullLiveTurnImages(for: leadID, config: provider)
        try #require(frames.count == 1)
        #expect(frames[0].mediaType == "image/jpeg")
        #expect(GeminiLiveTransport.isValidJPEG(frames[0].data))
        // Zero image bytes persisted into conversation state!
        let persistedImages = model.messages(for: leadID).flatMap(\.pictures)
        #expect(persistedImages.isEmpty)

        model.stopLive()
    }

    // MARK: 8. Real-hardware bug regressions: recognizer transcript reset & hidden Cryptex Safari symlink

    @Test func segmenterAcceptsShorterFreshUtteranceAfterRecognizerResetWhileKeepingReplayDedup() {
        var seg = LiveSpeechSegmenter()
        let t0: UInt64 = 1_000_000_000

        // First command: "Abre Safari" committed by endpointing (task stays open).
        _ = seg.ingestRecognizerTranscript(fullText: "Abre Safari", isFinal: false, nowNanos: t0)
        let first = seg.checkEndpointing(nowNanos: t0 + 600_000_000, pauseSeconds: 0.45, currentFullText: "Abre Safari")
        if case let .final(_, text, _, _) = first {
            #expect(text == "Abre Safari")
        } else {
            Issue.record("Expected first command to commit")
        }

        // Exact replay of already-committed text MUST still be deduplicated.
        let replay = seg.ingestRecognizerTranscript(fullText: "Abre Safari", isFinal: false, nowNanos: t0 + 700_000_000)
        #expect(replay.isEmpty)

        // When macOS on-device recognizer resets `formattedString` to a SHORTER fresh utterance
        // ("Hola" or "Abre Mail") without firing `isFinal`, segmenter MUST accept it instead of stalling!
        let freshPartial = seg.ingestRecognizerTranscript(fullText: "Abre Mail", isFinal: false, nowNanos: t0 + 1_200_000_000)
        if case let .partial(_, text, _) = freshPartial.first {
            #expect(text == "Abre Mail")
        } else {
            Issue.record("Expected shorter reset utterance 'Abre Mail' to emit partial, got \(freshPartial)")
        }
        let second = seg.checkEndpointing(nowNanos: t0 + 1_800_000_000, pauseSeconds: 0.45, currentFullText: "Abre Mail")
        if case let .final(_, text, _, _) = second {
            #expect(text == "Abre Mail")
        } else {
            Issue.record("Expected second command 'Abre Mail' to commit")
        }
    }

    @Test func workspaceLauncherDiscoversHiddenFlaggedSymlinkAppsAndRealSafari() throws {
        // Reproduce macOS 14+ Cryptex `/Applications/Safari.app` symlink with `UF_HIDDEN` flag set.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muster-hidden-app-\(UUID().uuidString)")
        let realTarget = root.appendingPathComponent("CryptexTarget/HiddenDemo.app")
        let scanDir = root.appendingPathComponent("ScanApps")
        let symlinkURL = scanDir.appendingPathComponent("HiddenDemo.app")
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(at: realTarget.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scanDir, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>app.muster.test.HiddenDemo</string>
          <key>CFBundleName</key><string>HiddenDemo</string>
          <key>CFBundleDisplayName</key><string>HiddenDemo</string>
        </dict></plist>
        """
        try plist.write(to: realTarget.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: realTarget)
        var rv = URLResourceValues()
        rv.isHidden = true
        var mutableLink = symlinkURL
        try mutableLink.setResourceValues(rv)

        let launcher = WorkspaceAppLauncher(cacheTTL: 0, extraSearchDirectories: [scanDir])
        let apps = launcher.installedApps()

        let resolvedDemo = InstalledAppCatalog.resolve(query: "HiddenDemo", in: apps)
        if case let .unique(record) = resolvedDemo {
            #expect(record.bundleID == "app.muster.test.HiddenDemo")
        } else {
            Issue.record("Expected hidden symlinked .app to be discovered, got \(resolvedDemo)")
        }

        // Also verify real macOS Safari is found on this Mac!
        let resolvedSafari = InstalledAppCatalog.resolve(query: "safari", in: apps)
        if case let .unique(safari) = resolvedSafari {
            #expect(safari.bundleID.caseInsensitiveCompare("com.apple.Safari") == .orderedSame)
        } else {
            Issue.record("Expected real macOS Safari to be discovered, got \(resolvedSafari)")
        }
    }

    // MARK: 9. Retina coordinate mapping, in-RAM password masking, screen ring, and instant zero-model Drive commands

    @Test func coordinateMapperScalesRetinaScreenshotPixelsAndNormalizedGridToDisplayPoints() throws {
        let display = DesktopRect(x: 1_440, y: 0, width: 1_440, height: 900, displayID: 2, scale: 2.0)
        let frame = LiveCapturedFrame(
            jpegData: Self.validJPEG,
            frameHash: "geom-1",
            width: 1_024,
            height: 640,
            displayFrame: display
        )

        // Center of 1024x640 screenshot -> exact center of secondary 1440x900 display (1440 + 720, 450).
        let center = try #require(LiveScreenCoordinateMapper.mapToScreenPoints(x: 512, y: 320, space: .screenshotPixels, frame: frame))
        #expect(abs(center.x - 2_160) < 0.5)
        #expect(abs(center.y - 450) < 0.5)

        // Normalized 0...1000 grid maps cleanly to display bounds.
        let norm = try #require(LiveScreenCoordinateMapper.mapToScreenPoints(x: 250, y: 500, space: .normalized1000, frame: frame))
        #expect(abs(norm.x - (1_440 + 360)) < 0.5)
        #expect(abs(norm.y - 450) < 0.5)

        // Out-of-bounds coordinates clamp safely inside display bounds.
        let clamped = try #require(LiveScreenCoordinateMapper.mapToScreenPoints(x: 99_999, y: -50, space: .screenPoints, frame: frame))
        #expect(clamped.x == 1_440 + 1_439)
        #expect(clamped.y == 0)
    }

    @Test func screenMaskerBlacksOutProtectedRectanglesAndScreenRingCachesAndClears() throws {
        // Create a 100x100 solid white RGBA CGImage.
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let white = try #require(ctx.makeImage())

        let display = DesktopRect(x: 0, y: 0, width: 100, height: 100)
        let passwordField = DesktopRect(x: 20, y: 20, width: 30, height: 20)
        let masked = try #require(LiveScreenMasker.maskSensitiveRegions(in: white, displayFrame: display, maskedRects: [passwordField]))

        // Read back pixel inside masked box (30, 30 top-left -> black) vs outside (90, 90 -> white).
        let providerData = try #require(masked.dataProvider?.data)
        let bytes = CFDataGetBytePtr(providerData)!
        let bpr = masked.bytesPerRow
        let insideOffset = 30 * bpr + 30 * 4
        let outsideOffset = 90 * bpr + 90 * 4
        #expect(bytes[insideOffset] == 0 && bytes[insideOffset + 1] == 0 && bytes[insideOffset + 2] == 0)
        #expect(bytes[outsideOffset] == 255 && bytes[outsideOffset + 1] == 255 && bytes[outsideOffset + 2] == 255)

        // Screen ring deduplicates identical hash, serves fresh frame, and wipes on clear().
        let ring = LiveScreenRing()
        let t0 = Date(timeIntervalSince1970: 10_000)
        let f1 = LiveCapturedFrame(jpegData: Self.validJPEG, frameHash: "h1", width: 100, height: 100, displayFrame: display, capturedAt: t0)
        #expect(ring.ingest(f1) == true)
        #expect(ring.ingest(f1) == false)
        #expect(ring.latestFrame(maxAge: 4.0, now: t0.addingTimeInterval(2.0))?.frameHash == "h1")
        #expect(ring.latestFrame(maxAge: 4.0, now: t0.addingTimeInterval(10.0)) == nil)
        ring.clear()
        #expect(ring.latestGeometry() == nil)
    }

    @Test func instantFullLiveCommandsParseBilingualSafelyAndRunWithoutModel() async throws {
        let now = Date(timeIntervalSince1970: 5_000)
        #expect(LiveInstantDriveCommand.parse("Baja", now: now) == .scroll(deltaY: -6, label: "Scroll down"))
        #expect(LiveInstantDriveCommand.parse("siguiente pestaña", now: now) == .keyCombo(combo: "ctrl+tab", label: "Next tab"))
        #expect(LiveInstantDriveCommand.parse("nueva pestaña", now: now) == .keyCombo(combo: "cmd+t", label: "New tab"))
        #expect(LiveInstantDriveCommand.parse("pulsa cmd+l", now: now) == .keyCombo(combo: "cmd+l", label: "Press cmd+l"))
        #expect(LiveInstantDriveCommand.parse("pulsa cmd+q", now: now) == nil) // destructive quit blocked
        #expect(LiveInstantDriveCommand.parse("no bajes", now: now) == nil)
        #expect(LiveInstantDriveCommand.parse("escribe hola mundo", now: now) == .typeText("hola mundo"))
        #expect(LiveInstantDriveCommand.parse("escribe un correo a Juan", now: now) == nil)

        // Repeat scroll within 15 s works; after 15 s expires.
        let last = LiveInstantDriveCommand.LastScrollMemory(deltaY: -6, recordedAt: now)
        #expect(LiveInstantDriveCommand.parse("un poco más", lastScroll: last, now: now.addingTimeInterval(5)) == .scroll(deltaY: -3, label: "Scroll down a bit"))
        #expect(LiveInstantDriveCommand.parse("otra vez", lastScroll: last, now: now.addingTimeInterval(20)) == nil)

        // End-to-end execution through AppModel in Full Live Drive hits the injected DriveSink with 0 LLM turns.
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        let listener = MockLiveListener()
        let sink = MockDriveSink()
        model.makeLiveListener = { listener }
        model.liveAppLauncher = MockLauncher()
        model.liveDriveSink = sink
        let leadID = try #require(model.agents.first?.id)

        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(allowFullLiveDrive: true)
        )
        await waitUntil { model.liveSession?.micState == .listening }

        model.submitLiveUtterance("baja")
        await waitUntil { !sink.snapshotPosted().isEmpty }
        #expect(model.liveSession?.modelTurnCount == 0)
        #expect(sink.snapshotPosted().contains(where: {
            if case let .scroll(_, _, _, dy) = $0 { return dy == -6 }
            return false
        }))

        model.submitLiveUtterance("un poco más")
        await waitUntil { sink.snapshotPosted().count >= 2 }
        #expect(model.liveSession?.modelTurnCount == 0)
        #expect(sink.snapshotPosted().contains(where: {
            if case let .scroll(_, _, _, dy) = $0 { return dy == -3 }
            return false
        }))

        model.stopLive()
    }

    // MARK: 10. Full Live reads Chrome across consecutive turns without orange card spam, while sensitive apps & ordinary chat stay gated

    @MainActor
    @Test func fullLiveReadsChromeAcrossTurnsWithoutRepeatingApprovalWhileGatingSensitiveAppsAndChat() async throws {
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bridge = FakeAXSystemBridge()
        let chrome = DesktopAppInstance(appName: "Google Chrome", bundleID: "com.google.Chrome", processID: 5100)
        let onePassword = DesktopAppInstance(appName: "1Password", bundleID: "com.1password.1password", processID: 5200)
        bridge.apps = [chrome, onePassword]
        bridge.windowsByApp["google chrome"] = RawAXWindowSnapshot(
            app: chrome,
            window: DesktopWindowID(windowID: "ax:5100:x", title: "sam altman - Search / X"),
            root: RawAXNode(
                role: "AXWindow",
                title: "sam altman - Search / X",
                children: [
                    RawAXNode(role: "AXLink", title: "Clavicular tweet", actions: ["AXPress"]),
                ]
            )
        )
        bridge.windowsByApp["1password"] = RawAXWindowSnapshot(
            app: onePassword,
            window: DesktopWindowID(windowID: "ax:5200:vault", title: "1Password Vault"),
            root: RawAXNode(
                role: "AXWindow",
                title: "1Password Vault",
                children: [RawAXNode(role: "AXStaticText", value: "Secret vault")]
            )
        )
        let nativeObserver = NativeAXObserver(bridge: bridge)

        let provider = ScriptedProvider([
            // Turn 1 (Full Live): read Chrome
            [call("look_at_app", #"{"app":"Google Chrome"}"#)],
            [.text("I see Clavicular's tweet on Chrome.")],
            // Turn 2 (Full Live follow-up): read Chrome again — must NOT pop an orange card!
            [call("look_at_app", #"{"app":"Google Chrome"}"#)],
            [.text("Found Clavicular's tweet again.")],
            // Turn 3 (Full Live): trying to read 1Password MUST still ask for approval!
            [call("look_at_app", #"{"app":"1Password"}"#)],
            [.text("Skipped 1Password.")],
            // Turn 4 (Ordinary chat on same teammate): MUST still ask for approval!
            [call("look_at_app", #"{"app":"Google Chrome"}"#)],
            [.text("Denied in ordinary chat.")],
        ])

        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: nativeObserver
        ).offeringEveryTool()
        model.setComputerUse(true)
        model.makeLiveListener = { MockLiveListener() }
        let launcher = MockLauncher()
        launcher.front = chrome
        model.liveAppLauncher = launcher
        model.liveDriveSink = MockDriveSink()

        let leadID = try #require(model.agents.first?.id)
        // Even if caller only passes allowFullLiveDrive: true (without allowSessionSafeDesktop),
        // active Full Live grants non-sensitive `look_at_app` reads across turns.
        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(allowFullLiveDrive: true)
        )
        await waitUntil { model.liveSession?.micState == .listening }

        // Turn 1: no approval card required.
        model.submitLiveUtterance("Busca a Sam Altman en Chrome")
        await waitUntil { provider.received.count >= 2 && model.liveSession?.workState == .idle }
        #expect(model.pendingApproval(of: leadID) == nil)
        #expect(provider.received[1].turns.last?.content?.contains("Clavicular tweet") == true)

        // Turn 2: consecutive spoken request ALSO reads Chrome with zero orange approval card!
        model.submitLiveUtterance("Pincha en el tuit de Clavicular")
        await waitUntil { provider.received.count >= 4 && model.liveSession?.workState == .idle }
        #expect(model.pendingApproval(of: leadID) == nil)
        #expect(provider.received[3].turns.last?.content?.contains("Clavicular tweet") == true)

        // Turn 3: reading a password manager (1Password) is NEVER auto-granted even in Full Live!
        model.submitLiveUtterance("Mira 1Password")
        await waitUntil { model.pendingApproval(of: leadID) != nil }
        let sensitiveCard = try #require(model.pendingApproval(of: leadID))
        #expect(sensitiveCard.activity.app == "1Password")
        model.resolveApproval(sensitiveCard.id, approve: false)
        await waitUntil { provider.received.count >= 6 && model.liveSession?.workState == .idle }

        // Turn 4: ordinary chat on the same teammate NEVER inherits Full Live read grants!
        model.send("Read Chrome in normal chat", to: leadID)
        await waitUntil { model.pendingApproval(of: leadID) != nil }
        let chatCard = try #require(model.pendingApproval(of: leadID))
        model.resolveApproval(chatCard.id, approve: false)
        await model.waitForReply(leadID)
        #expect(provider.received.count >= 8)

        model.stopLive()

        // Standard Live (allowFullLiveDrive: false, allowSessionSafeDesktop: false) STILL asks!
        let stdProvider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Google Chrome"}"#)],
            [.text("Asked in standard Live.")],
        ])
        let (dir2, store2) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir2) }
        let stdModel = AppModel.offline(
            store: store2,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in stdProvider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: nativeObserver
        ).offeringEveryTool()
        stdModel.setComputerUse(true)
        stdModel.makeLiveListener = { MockLiveListener() }
        stdModel.liveAppLauncher = launcher
        let stdLeadID = try #require(stdModel.agents.first?.id)
        stdModel.startLive(
            for: stdLeadID,
            desktopMode: .guide,
            permissions: LivePermissions(allowSessionSafeDesktop: false, allowFullLiveDrive: false)
        )
        await waitUntil { stdModel.liveSession?.micState == .listening }
        stdModel.submitLiveUtterance("Mira Chrome")
        await waitUntil { stdModel.pendingApproval(of: stdLeadID) != nil }
        let stdCard = try #require(stdModel.pendingApproval(of: stdLeadID))
        stdModel.resolveApproval(stdCard.id, approve: false)
        await waitUntil { stdProvider.received.count >= 2 && stdModel.liveSession?.workState == .idle }
        stdModel.stopLive()
    }

    @MainActor
    @Test func fullLiveClickInAppRoutesThroughGuardedDriveUsingAXBoundsWhileBlockingPasswordsAndTerminals() async throws {
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bridge = FakeAXSystemBridge()
        let chrome = DesktopAppInstance(appName: "Google Chrome", bundleID: "com.google.Chrome", processID: 6100)
        let terminal = DesktopAppInstance(appName: "Terminal", bundleID: "com.apple.Terminal", processID: 6200)
        bridge.apps = [chrome, terminal]
        bridge.windowsByApp["google chrome"] = RawAXWindowSnapshot(
            app: chrome,
            window: DesktopWindowID(windowID: "ax:6100:x", title: "Sam Altman - Search / X"),
            root: RawAXNode(
                role: "AXWindow",
                title: "Sam Altman - Search / X",
                bounds: DesktopRect(x: 0, y: 0, width: 1_200, height: 800),
                children: [
                    RawAXNode(
                        role: "AXLink",
                        title: "Sam Altman flying cars",
                        bounds: DesktopRect(x: 400, y: 260, width: 320, height: 48),
                        actions: ["AXPress"]
                    ),
                    RawAXNode(
                        role: "AXTextField",
                        subrole: "AXSecureTextField",
                        title: "Password",
                        bounds: DesktopRect(x: 400, y: 360, width: 200, height: 32),
                        isValueSettable: true
                    ),
                ]
            )
        )
        bridge.windowsByApp["terminal"] = RawAXWindowSnapshot(
            app: terminal,
            window: DesktopWindowID(windowID: "ax:6200:t", title: "zsh"),
            root: RawAXNode(
                role: "AXWindow",
                title: "zsh",
                bounds: DesktopRect(x: 0, y: 0, width: 800, height: 500),
                children: [
                    RawAXNode(
                        role: "AXButton",
                        title: "Run",
                        bounds: DesktopRect(x: 100, y: 100, width: 80, height: 30),
                        actions: ["AXPress"]
                    ),
                ]
            )
        )
        let nativeObserver = NativeAXObserver(bridge: bridge)

        let provider = ScriptedProvider([
            // Utterance 1: look at Chrome, click tweet link [e1], then attempt password [e2] -> refused!
            [call("look_at_app", #"{"app":"Google Chrome"}"#)],
            [call("click_in_app", #"{"app":"Google Chrome","ref":"e1"}"#)],
            [call("look_at_app", #"{"app":"Google Chrome"}"#)],
            [call("click_in_app", #"{"app":"Google Chrome","ref":"e2"}"#)],
            [.text("Opened the first tweet.")],
            // Utterance 2: look at Terminal and attempt to click [e1] without fullAccess -> MUST refuse!
            [call("look_at_app", #"{"app":"Terminal"}"#)],
            [call("click_in_app", #"{"app":"Terminal","ref":"e1"}"#)],
            [.text("Cannot click inside Terminal.")],
        ])

        let sink = MockDriveSink()
        let launcher = MockLauncher()
        launcher.front = chrome
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: nativeObserver
        ).offeringEveryTool()
        model.setComputerUse(true)
        model.makeLiveListener = { MockLiveListener() }
        model.liveAppLauncher = launcher
        model.liveDriveSink = sink

        let leadID = try #require(model.agents.first?.id)
        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(allowFullLiveDrive: true)
        )
        await waitUntil { model.liveSession?.micState == .listening }

        model.submitLiveUtterance("Pincha en el primer tuit")
        await waitUntil { provider.received.count >= 5 && model.liveSession?.workState == .idle }

        // 1. Tweet link [e1] clicked at exact AX center (560, 284) via guarded physical Drive!
        let posted = sink.snapshotPosted()
        #expect(posted.contains(.mouseDown(x: 560, y: 284)))
        #expect(posted.contains(.mouseUp(x: 560, y: 284)))
        let clickOutcome = provider.received[2].turns.last(where: { $0.role == .tool })?.content ?? ""
        #expect(clickOutcome.contains("Completed Drive action:"))

        // 2. Password field [e2] was refused and never clicked!
        let pwOutcome = provider.received[4].turns.last(where: { $0.role == .tool })?.content ?? ""
        #expect(pwOutcome.contains("hand_over"))
        #expect(!posted.contains(.mouseDown(x: 500, y: 376)))

        // 3. Terminal button [e1] was refused without fullAccess and never clicked!
        launcher.front = terminal
        model.submitLiveUtterance("Pulsa Run en Terminal")
        await waitUntil { provider.received.count >= 8 && model.liveSession?.workState == .idle }
        let termOutcome = provider.received[7].turns.last(where: { $0.role == .tool })?.content ?? ""
        #expect(termOutcome.contains("run_command"))
        #expect(!sink.snapshotPosted().contains(.mouseDown(x: 140, y: 115)))

        model.stopLive()
    }

    @MainActor
    @Test func fullLiveAutoObservesAfterClickCompactsOldOutlinesAndDodgesOccludingCapsule() async throws {
        let (dir, store) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bridge = FakeAXSystemBridge()
        let chrome = DesktopAppInstance(appName: "Google Chrome", bundleID: "com.google.Chrome", processID: 6300)
        bridge.apps = [chrome]
        // Large first snapshot (>240 chars so compaction triggers on newer snapshots).
        let fillerButtons = (1...12).map { i in
            RawAXNode(
                role: "AXButton",
                title: "Navigation option number \(i) on Airbnb",
                bounds: DesktopRect(x: 40, y: Double(40 * i), width: 140, height: 28),
                actions: ["AXPress"]
            )
        }
        bridge.windowsByApp["google chrome"] = RawAXWindowSnapshot(
            app: chrome,
            window: DesktopWindowID(windowID: "ax:6300:airbnb", title: "Airbnb"),
            root: RawAXNode(
                role: "AXWindow",
                title: "Airbnb",
                bounds: DesktopRect(x: 0, y: 0, width: 1_200, height: 800),
                children: fillerButtons + [
                    RawAXNode(
                        role: "AXButton",
                        title: "Buscar",
                        bounds: DesktopRect(x: 560, y: 60, width: 80, height: 40),
                        actions: ["AXPress"]
                    ),
                ]
            )
        )
        let nativeObserver = NativeAXObserver(bridge: bridge)

        // Notice: ONLY ONE look_at_app, then TWO consecutive click_in_app calls!
        // The first click_in_app auto-returns fresh refs so the second click_in_app succeeds
        // with ZERO extra look_at_app round-trip!
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Google Chrome"}"#)],
            [call("click_in_app", #"{"app":"Google Chrome","ref":"e1"}"#)],
            [call("click_in_app", #"{"app":"Google Chrome","ref":"e13"}"#)],
            [.text("Clicked Search on Airbnb.")],
        ])

        let sink = MockDriveSink()
        let launcher = MockLauncher()
        launcher.front = chrome
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: nativeObserver
        ).offeringEveryTool()
        model.setComputerUse(true)
        model.makeLiveListener = { MockLiveListener() }
        model.liveAppLauncher = launcher
        model.liveDriveSink = sink

        // Simulate the floating Live capsule occluding the "Buscar" button at (600, 80) until dodged!
        var capsuleOccluding = true
        var dodgeCalls: [(Double, Double)] = []
        model.isOwnWindow = { x, y in
            capsuleOccluding && x >= 550 && x <= 650 && y >= 50 && y <= 110
        }
        model.dodgeLiveCapsuleIfOccluding = { x, y in
            dodgeCalls.append((x, y))
            if capsuleOccluding && x >= 550 && x <= 650 && y >= 50 && y <= 110 {
                capsuleOccluding = false
                return true
            }
            return false
        }

        let leadID = try #require(model.agents.first?.id)
        model.startLive(
            for: leadID,
            desktopMode: .drive,
            permissions: LivePermissions(allowFullLiveDrive: true)
        )
        await waitUntil { model.liveSession?.micState == .listening }

        model.submitLiveUtterance("Busca en Airbnb")
        await waitUntil { provider.received.count >= 4 && model.liveSession?.workState == .idle }

        // 1. Capsule dodged out of the way of "Buscar" (600, 80), so click succeeded!
        #expect(!capsuleOccluding)
        #expect(dodgeCalls.contains { abs($0.0 - 600) < 1 && abs($0.1 - 80) < 1 })
        #expect(sink.snapshotPosted().contains(.mouseDown(x: 600, y: 80)))

        // 2. First click_in_app returned an auto-observed fresh view AND superseded the old look_at_app!
        let finalRequestTurns = provider.received[3].turns.filter { $0.role == .tool }
        #expect(finalRequestTurns.count == 3)
        #expect(finalRequestTurns[0].content?.contains("Superseded by newer window observation") == true)
        #expect(finalRequestTurns[1].content?.contains("Older window view superseded") == true)
        #expect(finalRequestTurns[2].content?.contains("Updated view of Google Chrome") == true)
        #expect(finalRequestTurns[2].content?.contains("button “Buscar” [e13]") == true)

        model.stopLive()
    }
}
