import Foundation

/// Muster Full Live / Drive orchestration on `AppModel` (Spec 0006, ADR 0061):
/// - Privacy-gated continuous screen streaming (1–3 fps JPEG, in-memory only) for Gemini Live
///   and fast on-turn ephemeral `TurnImage` attachment for Anthropic/other vision-capable brains.
/// - Optional ephemeral `AVCaptureSession` camera streaming + local on-device `Vision` hand-pose
///   gesture triggers (never saved to disk; hardware stops immediately on close/handover/lock).
/// - Physical `CGEvent` Drive execution (`DriveSessionGuard` + synthetic-event tagging) with
///   instant human kill-switch on mouse move, click, key press, or `Esc ×2`.
/// - Model-accessible `open_app`, `open_url`, `drive_*`, `capture_screen_frame`, and
///   `arm_trigger_action`/`disarm_trigger_action` tools exposed and dispatched EXCLUSIVELY while
///   Full Live / Drive is explicitly enabled for the active Live-owned session.
extension AppModel {
    // MARK: Full Live tool specifications (offered ONLY in active Full Live / Drive sessions)

    static let fullLiveToolNames: Set<String> = [
        "open_app",
        "open_url",
        "drive_move",
        "drive_click",
        "drive_drag",
        "drive_scroll",
        "drive_type",
        "drive_key",
        "capture_screen_frame",
        "arm_trigger_action",
        "disarm_trigger_action",
    ]

    static let fullLiveTools: [ToolSpec] = [
        ToolSpec(
            name: "open_app",
            description: "Open or focus a verified installed macOS application by name (e.g. Safari, Mail, Notes). Available only in Full Live / Drive.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string"), "description": .string("Installed macOS app name.")]),
                ]),
                "required": .array([.string("app")]),
            ])
        ),
        ToolSpec(
            name: "open_url",
            description: "Open a public https:// website in a verified macOS browser. Rejects non-HTTPS, loopback, and credentialed URLs. Available only in Full Live / Drive.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object(["type": .string("string"), "description": .string("Public https:// URL.")]),
                    "browser": .object(["type": .string("string"), "description": .string("Optional browser name, e.g. Safari.")]),
                ]),
                "required": .array([.string("url")]),
            ])
        ),
        ToolSpec(
            name: "drive_move",
            description: "Move the physical mouse cursor smoothly to (x, y), in pixels of the latest screen frame (screen points if you have none). Halts immediately if the person moves the mouse or presses keys.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("number")]),
                    "y": .object(["type": .string("number")]),
                ]),
                "required": .array([.string("x"), .string("y")]),
            ])
        ),
        ToolSpec(
            name: "drive_click",
            description: "Move the physical cursor to (x, y) and click (left or right, 1 or 2 clicks). Coordinates are in pixels of the latest screen frame (screen points if you have none). Blocked automatically in password/Keychain apps.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("number")]),
                    "y": .object(["type": .string("number")]),
                    "button": .object(["type": .string("string"), "description": .string("left or right")]),
                    "clicks": .object(["type": .string("integer"), "description": .string("1 or 2")]),
                    "label": .object(["type": .string("string"), "description": .string("Short label of the target control.")]),
                ]),
                "required": .array([.string("x"), .string("y")]),
            ])
        ),
        ToolSpec(
            name: "drive_drag",
            description: "Drag the physical pointer from (from_x, from_y) to (to_x, to_y), in pixels of the latest screen frame (screen points if you have none).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "from_x": .object(["type": .string("number")]),
                    "from_y": .object(["type": .string("number")]),
                    "to_x": .object(["type": .string("number")]),
                    "to_y": .object(["type": .string("number")]),
                ]),
                "required": .array([.string("from_x"), .string("from_y"), .string("to_x"), .string("to_y")]),
            ])
        ),
        ToolSpec(
            name: "drive_scroll",
            description: "Scroll by delta_x and delta_y lines at (x, y), in pixels of the latest screen frame (screen points if you have none).",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "x": .object(["type": .string("number")]),
                    "y": .object(["type": .string("number")]),
                    "delta_x": .object(["type": .string("integer")]),
                    "delta_y": .object(["type": .string("integer")]),
                ]),
                "required": .array([.string("x"), .string("y"), .string("delta_y")]),
            ])
        ),
        ToolSpec(
            name: "drive_type",
            description: "Type Unicode text into the currently focused non-password field in Full Live / Drive.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("text")]),
            ])
        ),
        ToolSpec(
            name: "drive_key",
            description: "Press a key or keyboard shortcut (e.g. 'return', 'cmd+l', 'cmd+shift+n') in Full Live / Drive.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "combo": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("combo")]),
            ])
        ),
        ToolSpec(
            name: "capture_screen_frame",
            description: "Capture one fresh privacy-gated ephemeral screen snapshot (blocked over password/Keychain apps, never persisted) during Full Live / Drive.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
            ])
        ),
        ToolSpec(
            name: "arm_trigger_action",
            description: "Arm one explicit single-shot action (click, key, open_app, open_url, or send_draft) to execute when the person makes a local trigger (finger_snap or thumbs_up). Clicks, shortcuts and sending wait until the person presses Arm in the Live capsule.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "trigger": .object(["type": .string("string"), "description": .string("finger_snap or thumbs_up")]),
                    "title": .object(["type": .string("string"), "description": .string("Short visible description for the Live HUD.")]),
                    "action": .object(["type": .string("string"), "description": .string("click, key, open_app, open_url, or send_draft")]),
                    "x": .object(["type": .string("number")]),
                    "y": .object(["type": .string("number")]),
                    "combo": .object(["type": .string("string")]),
                    "app": .object(["type": .string("string")]),
                    "url": .object(["type": .string("string")]),
                    "ttl_seconds": .object(["type": .string("number")]),
                ]),
                "required": .array([.string("trigger"), .string("title"), .string("action")]),
            ])
        ),
        ToolSpec(
            name: "disarm_trigger_action",
            description: "Cancel any currently armed trigger action.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([:]),
            ])
        ),
    ]

    // MARK: Authorization & scoping checks

    /// True ONLY when `agentID` is executing a Live-owned turn inside an active, unmuted,
    /// non-handover, non-kill-switched Full Live / Drive session (ADR 0061).
    /// Ordinary chat, Guide/Preview, routines, and handoffs ALWAYS return false.
    func isFullLiveDriveAuthorizedForActiveRun(agentID: UUID, scope: AnswerScope) -> Bool {
        guard rest.computerUse,
              !desktopCoordinator.controller.isHandOverSuspended,
              let session = liveSession,
              session.agentID == agentID,
              session.isFullLiveDriveActive,
              session.micState == .listening,
              let ownedRun = liveOwnedRunID,
              activeRunIDs[agentID] == ownedRun,
              liveSessionTakeoverEpoch == desktopCoordinator.controller.takeoverEpoch else {
            return false
        }
        if let mode = scope.mode, !mode.allowsMutation {
            return false
        }
        if activeRoutineRun[agentID] != nil {
            return false
        }
        return true
    }

    /// What must pause Full Live right now: a frontmost password/Keychain/security app, or a
    /// password field with the keyboard in any other app. `nil` when neither.
    public func currentSensitiveFrontmostAppName() -> String? {
        let front = liveAppLauncher.frontmostApp()
        if let name = LiveSensitiveAppFilter.sensitiveAppName(for: front) { return name }
        guard liveAppLauncher.isSecureFieldFocused() else { return nil }
        return front.map { "password field in \($0.appName)" } ?? "password field"
    }

    /// Stops the running Drive step and every one still waiting.
    func interruptDrive(reason: DriveInterruptReason) {
        liveDriveGuard?.interrupt(reason: reason)
        desktopCoordinator.cancelWaitingDriveLeases()
        activeDriveCursor = nil
    }

    /// Drops every frame kept in memory, and any capture still in flight with them.
    func forgetLiveFrames() {
        liveScreenRing.clear()
        liveVisionStreamer.forgetLastFrame()
        liveSeenFrame = nil
        liveLatestCameraFrame = nil
    }

    // MARK: Subsystems lifecycle (screen stream, camera capture, sensitive app guard)

    func startFullLiveSubsystems(
        sessionID: UUID,
        generation: UInt64,
        realtimeKind: LiveRealtimeKind?
    ) {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              let session = liveSession,
              session.permissions.allowFullLiveDrive,
              rest.computerUse,
              !desktopCoordinator.controller.isHandOverSuspended else { return }

        liveDriveGuard = DriveSessionGuard(sink: liveDriveSink, clock: clock)

        // 1. Sensitive-app privacy monitor (400 ms poll, zero content read, metadata only).
        liveSensitiveAppPollTask?.cancel()
        liveSensitiveAppPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self,
                      self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                      var current = self.liveSession else { return }
                let sensitive = self.currentSensitiveFrontmostAppName()
                if current.pausedSensitiveAppName != sensitive {
                    current.pausedSensitiveAppName = sensitive
                    if let sensitive {
                        self.interruptDrive(reason: .sensitiveAppActive)
                        self.forgetLiveFrames()
                        if current.armedAction != nil {
                            current.armedAction = nil
                            self.liveArmedExpiryTask?.cancel()
                            self.liveArmedExpiryTask = nil
                        }
                        current.statusLine = "Paused for privacy (\(sensitive))"
                    } else if current.micState == .listening && !current.drivePausedByKillSwitch {
                        current.statusLine = "Listening"
                    }
                    self.liveSession = current
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }

        // 2. Continuous change-gated screen stream & ring (1–3 fps JPEG, privacy-gated before & after capture).
        // Streams directly to Gemini Live AND keeps `liveScreenRing` hot in RAM so non-Gemini
        // brains (Claude, GPT-4o, Ollama) get a 0 ms latest frame with exact Retina display geometry.
        if session.permissions.allowLiveVisionFrames {
            let clampedFPS = max(1.0, min(liveFullDriveVisionFPS, 3.0))
            liveVisionStreamer = LiveVisionStreamer(minIntervalSeconds: 1.0 / clampedFPS)
            liveSession?.screenStreamActive = true
            let sendToRealtime = (realtimeKind == .geminiLive)
            liveVisionStreamer.start(
                canCapture: { [weak self] in
                    guard let self else { return false }
                    return self.canStreamFullLiveScreen(sessionID: sessionID, generation: generation)
                },
                captureToken: { [weak self] in
                    guard let self, let s = self.liveSession else { return "" }
                    return "\(s.id.uuidString):\(s.generation):\(self.desktopCoordinator.controller.takeoverEpoch):\(s.pausedSensitiveAppName ?? ""):\(s.drivePausedByKillSwitch)"
                },
                captureFrame: { [weak self] in
                    guard let frame = await self?.captureLiveScreenFrame(sessionID: sessionID, generation: generation) else { return nil }
                    return (frame.jpegData, frame.frameHash)
                },
                sendFrame: { [weak self] jpeg in
                    guard sendToRealtime,
                          let self,
                          self.canStreamFullLiveScreen(sessionID: sessionID, generation: generation),
                          let transport = self.liveRealtimeTransport,
                          transport.isConnected else { return }
                    if let frame = self.liveScreenRing.latestGeometry(), frame.jpegData == jpeg { self.liveSeenFrame = frame }
                    try? await transport.sendVisionFrameJPEG(jpeg)
                }
            )
        }

        // 3. Optional ephemeral camera capture (in-memory only, feeds Gemini video and/or Vision hand gestures).
        let wantsCameraFrames = session.permissions.allowLiveCameraFrames
        let wantsHandGestures = session.permissions.allowLiveTriggers
        if wantsCameraFrames || (wantsHandGestures && session.permissions.allowLiveCameraFrames) {
            startLiveCameraCapture(
                sessionID: sessionID,
                generation: generation,
                emitJPEG: wantsCameraFrames,
                detectGestures: wantsHandGestures
            )
        }
        if session.permissions.allowLiveTriggers {
            liveSession?.triggersActive = true
        }
    }

    private func startLiveCameraCapture(
        sessionID: UUID,
        generation: UInt64,
        emitJPEG: Bool,
        detectGestures: Bool
    ) {
        stopLiveCameraCapture()
        let capturer = makeLiveCameraCapturer()
        liveCameraCapturer = capturer
        let ring = liveScreenRing
        liveCameraTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await capturer.start(
                    fps: 1.5,
                    emitJPEGFrames: emitJPEG,
                    detectHandGestures: detectGestures
                ) { [weak self] event in
                    // A mute followed by a resume can happen before the main actor receives the frame.
                    let epoch = ring.generation
                    Task { @MainActor [weak self] in
                        guard epoch == ring.generation else { return }
                        await self?.handleLiveCameraEvent(event, sessionID: sessionID, generation: generation)
                    }
                }
                guard !Task.isCancelled,
                      self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                      self.liveSession?.permissions.allowLiveCameraFrames == true,
                      !self.desktopCoordinator.controller.isHandOverSuspended else {
                    capturer.stop()
                    return
                }
                self.liveSession?.cameraStreamActive = true
            } catch {
                capturer.stop()
                guard self.isLiveSessionCurrent(sessionID: sessionID, generation: generation) else { return }
                self.liveSession?.cameraStreamActive = false
            }
        }
    }

    private func stopLiveCameraCapture() {
        liveCameraTask?.cancel()
        liveCameraTask = nil
        liveCameraCapturer?.stop()
        liveCameraCapturer = nil
        liveLatestCameraFrame = nil
        liveSession?.cameraStreamActive = false
    }

    func teardownFullLiveSubsystems() {
        liveSensitiveAppPollTask?.cancel()
        liveSensitiveAppPollTask = nil
        liveArmedExpiryTask?.cancel()
        liveArmedExpiryTask = nil
        liveVisionStreamer.stop()
        forgetLiveFrames()
        liveLastInstantScroll = nil
        stopLiveCameraCapture()
        interruptDrive(reason: .sessionClosed)
        liveDriveGuard = nil
        liveLastDrivePoint = nil
        liveDrivenRunID = nil
        liveRealtimeDriveUntil = nil
        liveAudioOutputPlayer.stopImmediately()
        if var current = liveSession {
            current.screenStreamActive = false
            current.cameraStreamActive = false
            current.triggersActive = false
            current.armedAction = nil
            liveSession = current
        }
    }

    private func canStreamFullLiveScreen(sessionID: UUID, generation: UInt64) -> Bool {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              liveControlVisible,
              rest.computerUse,
              !desktopCoordinator.controller.isHandOverSuspended,
              let session = liveSession,
              session.permissions.allowFullLiveDrive,
              session.permissions.allowLiveVisionFrames,
              session.micState == .listening,
              !session.drivePausedByKillSwitch,
              session.pausedSensitiveAppName == nil,
              currentSensitiveFrontmostAppName() == nil else {
            return false
        }
        return true
    }

    /// The only way a screen frame enters Full Live, for streaming, turns and tools alike.
    /// Checks that the screen may be read before and after the capture, masks known protected
    /// fields, and drops the frame if anything paused, cleared or handed over the session meanwhile.
    private func captureLiveScreenFrame(sessionID: UUID, generation: UInt64) async -> LiveCapturedFrame? {
        guard canStreamFullLiveScreen(sessionID: sessionID, generation: generation) else { return nil }
        let ringGeneration = liveScreenRing.generation
        let takeoverEpoch = desktopCoordinator.controller.takeoverEpoch
        let captured: LiveCapturedFrame?
        if let custom = captureLiveVisionFrame {
            captured = await custom().map {
                LiveCapturedFrame(jpegData: $0.jpegData, frameHash: $0.frameHash, width: 1_024, height: 640, capturedAt: clock())
            }
        } else {
            captured = await liveScreenCapturer.captureScreenFrame(
                maxDimension: 1_024,
                maxBytes: GeminiLiveTransport.maxVisionFrameBytes,
                maskedRects: currentProtectedMaskRects()
            )
        }
        guard let captured,
              GeminiLiveTransport.isValidJPEG(captured.jpegData),
              canStreamFullLiveScreen(sessionID: sessionID, generation: generation),
              desktopCoordinator.controller.takeoverEpoch == takeoverEpoch,
              liveScreenRing.ingest(captured, capturedIn: ringGeneration) else { return nil }
        return captured
    }

    private func handleLiveCameraEvent(_ event: LiveCameraEvent, sessionID: UUID, generation: UInt64) async {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              liveControlVisible,
              let session = liveSession,
              !desktopCoordinator.controller.isHandOverSuspended,
              session.pausedSensitiveAppName == nil else { return }

        switch event {
        case let .frame(frame):
            guard session.permissions.allowFullLiveDrive,
                  session.permissions.allowLiveCameraFrames,
                  session.micState == .listening,
                  !session.drivePausedByKillSwitch,
                  currentSensitiveFrontmostAppName() == nil,
                  GeminiLiveTransport.isValidJPEG(frame.jpegData) else { return }
            liveLatestCameraFrame = frame
            if let transport = liveRealtimeTransport, transport.isConnected {
                try? await transport.sendCameraFrameJPEG(frame.jpegData)
            }
        case let .gesture(detection):
            guard session.permissions.allowLiveTriggers else { return }
            handleLiveTriggerDetection(detection, sessionID: sessionID, generation: generation)
        case let .permissionDenied(reason), let .error(reason):
            stopLiveCameraCapture()
            liveSession?.statusLine = reason
        }
    }

    // MARK: Instant physical human kill-switch (mouse move, click, key press, Esc ×2)

    /// Immediately halts physical Drive, releases held mouse buttons & modifier keys, discards
    /// queued events, disarms armed actions, stops spoken/native audio, and cancels the active
    /// Live turn so Muster never fights the person for the cursor (ADR 0061).
    public func triggerDriveKillSwitch(
        reason: DriveInterruptReason,
        notice: String? = nil
    ) {
        guard var session = liveSession else { return }
        interruptDrive(reason: reason)
        forgetLiveFrames()
        liveAudioOutputPlayer.stopImmediately()
        liveArmedExpiryTask?.cancel()
        liveArmedExpiryTask = nil

        let label: String = notice ?? {
            switch reason {
            case .humanPointerInput, .humanKeyboardInput:
                return "Paused — you took control"
            case .sensitiveAppActive:
                return "Paused for privacy"
            case .emergencyStop:
                return "Drive stopped (Esc ×2)"
            default:
                return "Drive paused (\(reason.rawValue))"
            }
        }()

        liveDrivePausedAtNanos = liveMonotonicNanos()
        session.drivePausedByKillSwitch = true
        session.armedAction = nil
        liveDrivenRunID = nil
        liveRealtimeDriveUntil = nil
        liveSession = session

        stopLiveTask(reason: label)
        if var updated = liveSession {
            updated.drivePausedByKillSwitch = true
            updated.armedAction = nil
            updated.statusLine = label
            liveSession = updated
        }
    }

    /// Explicitly resumes Full Live Drive after the person paused it via the human kill-switch.
    /// Never called automatically: it takes a click on Resume, or a new spoken request.
    public func resumeFullLiveDriveAfterKillSwitch() {
        guard var session = liveSession,
              session.permissions.allowFullLiveDrive,
              rest.computerUse,
              !desktopCoordinator.controller.isHandOverSuspended else { return }
        guard currentSensitiveFrontmostAppName() == nil else {
            session.statusLine = "Leave the password app or field before resuming Drive."
            liveSession = session
            return
        }
        if session.requiresDriveResume {
            // Drop callbacks stamped while paused, even if they reach the main actor after Resume.
            invalidateLiveAudioQueue()
            liveEventGate.bumpCommandEpoch()
            session.partialTranscript = ""
        }
        liveDriveGuard?.clearInterrupt()
        session.drivePausedByKillSwitch = false
        session.requiresDriveResume = false
        session.statusLine = "Drive resumed · " + session.micState.label
        liveSession = session
    }

    // MARK: Armed actions & real-time local triggers (SoundAnalysis + Vision hand pose)

    /// Arms a single-shot action bound strictly to the current Live session, generation, and
    /// takeoverEpoch, with a visible HUD countdown and automatic expiry (ADR 0061).
    @discardableResult
    public func armLiveAction(
        trigger: LiveTriggerKind,
        title: String,
        payload: LiveArmedActionPayload,
        ttlSeconds: TimeInterval = 120,
        isConfirmed: Bool = true
    ) -> LiveArmedAction? {
        guard var session = liveSession,
              session.permissions.allowFullLiveDrive,
              session.permissions.allowLiveTriggers,
              session.micState == .listening,
              !session.drivePausedByKillSwitch,
              session.pausedSensitiveAppName == nil,
              !desktopCoordinator.controller.isHandOverSuspended else {
            return nil
        }
        if payload.isExternalAction && !session.permissions.allowArmedExternalActions {
            return nil
        }
        guard Self.canArm(trigger, in: session),
              let target = armedTarget(of: payload, agentID: session.agentID) else { return nil }

        let armed = LiveArmedAction(
            trigger: trigger,
            title: title,
            target: target,
            isConfirmed: isConfirmed,
            payload: payload,
            armedAt: clock(),
            ttlSeconds: ttlSeconds,
            sessionID: session.id,
            sessionGeneration: session.generation,
            takeoverEpoch: desktopCoordinator.controller.takeoverEpoch
        )
        session.armedAction = armed
        session.statusLine = isConfirmed ? "Armed (\(trigger.displayName)): \(target)" : "Waiting for you to arm: \(target)"
        liveSession = session
        scheduleArmedExpiry(of: armed)
        return armed
    }

    /// The person's own yes to a click, shortcut or send the teammate asked to arm. Nothing else
    /// calls this: Drive cannot press Muster's buttons and speech never approves.
    public func confirmArmedAction() {
        guard var session = liveSession, var armed = session.armedAction, !armed.isConfirmed else { return }
        let now = clock()
        // The draft may have changed while the request waited; what they confirm is what it is now.
        guard !armed.isExpired(at: now), session.micState == .listening, session.isFullLiveDriveActive,
              let target = armedTarget(of: armed.payload, agentID: session.agentID) else {
            disarmLiveAction(reason: "That action is no longer available")
            return
        }
        guard target == armed.target else {
            armed.target = target
            session.armedAction = armed
            session.statusLine = "It changed, check it again: \(target)"
            liveSession = session
            return
        }
        let lifetime = armed.expiresAt.timeIntervalSince(armed.armedAt)
        armed.isConfirmed = true
        armed.armedAt = now
        armed.expiresAt = now.addingTimeInterval(lifetime)
        session.armedAction = armed
        session.statusLine = "Armed (\(armed.trigger.displayName)): \(target)"
        liveSession = session
        scheduleArmedExpiry(of: armed)
    }

    /// An open palm always stops Drive, and a gesture needs the camera to be seen at all.
    private static func canArm(_ trigger: LiveTriggerKind, in session: LiveSession) -> Bool {
        trigger != .openPalmStop && (!trigger.requiresCamera || session.permissions.allowLiveCameraFrames)
    }

    private func scheduleArmedExpiry(of armed: LiveArmedAction) {
        liveArmedExpiryTask?.cancel()
        let armedID = armed.id
        let deadline = armed.expiresAt
        let waitUntil = desktopWaitUntil
        liveArmedExpiryTask = Task { @MainActor [weak self] in
            await waitUntil(deadline)
            guard !Task.isCancelled, let self,
                  self.liveSession?.armedAction?.id == armedID else { return }
            self.disarmLiveAction(reason: "Armed action expired")
        }
    }

    /// What an armed action really does, in Muster's words: the teammate's own title could say
    /// anything. `nil` when there is nothing to do, such as a draft already sent or discarded.
    private func armedTarget(of payload: LiveArmedActionPayload, agentID: UUID) -> String? {
        switch payload {
        case let .openApp(query): return "Open \(query)"
        case let .openURL(urlString, browser): return "Open \(urlString)" + (browser.map { " in \($0)" } ?? "")
        case let .driveSequence(events, _): return DriveKeyCombo.describe(events)
        case let .teammateInstruction(instruction): return "Ask: \(instruction)"
        case let .sendDraft(id, _):
            guard let draft = message(id, in: agentID)?.draft, draft.kind == .email, draft.status == .ready else { return nil }
            let people = (draft.to + draft.cc).joined(separator: ", ")
            return "Send email to \(people.isEmpty ? "nobody yet" : people)" + (draft.subject.isEmpty ? "" : " (“\(draft.subject)”)")
        }
    }

    /// Explicitly disarms any pending armed action.
    public func disarmLiveAction(reason: String = "Armed action cancelled") {
        liveArmedExpiryTask?.cancel()
        liveArmedExpiryTask = nil
        guard var session = liveSession, session.armedAction != nil else { return }
        session.armedAction = nil
        session.statusLine = reason
        liveSession = session
    }

    /// Handles a local on-device trigger detection (`SoundAnalysis` finger snap or `Vision` hand pose).
    /// Also callable directly in offline tests to verify trigger gating and single-shot semantics.
    public func handleLiveTriggerDetection(
        _ detection: LiveTriggerDetection,
        sessionID: UUID? = nil,
        generation: UInt64? = nil
    ) {
        guard var session = liveSession else { return }
        let expectedID = sessionID ?? session.id
        let expectedGen = generation ?? session.generation
        guard isLiveSessionCurrent(sessionID: expectedID, generation: expectedGen),
              session.permissions.allowFullLiveDrive,
              session.permissions.allowLiveTriggers,
              session.micState == .listening,
              !desktopCoordinator.controller.isHandOverSuspended,
              session.pausedSensitiveAppName == nil,
              currentSensitiveFrontmostAppName() == nil else {
            return
        }

        // Open palm held up acts as an immediate visual Stop / take-control gesture.
        if detection.kind == .openPalmStop {
            session.lastTriggerNotice = "Open palm detected"
            liveSession = session
            triggerDriveKillSwitch(reason: .emergencyStop, notice: "Paused by open-palm gesture")
            return
        }

        guard !session.drivePausedByKillSwitch,
              let armed = session.armedAction,
              armed.isConfirmed,
              armed.trigger == detection.kind,
              armed.sessionID == session.id,
              armed.sessionGeneration == session.generation,
              armed.takeoverEpoch == desktopCoordinator.controller.takeoverEpoch else {
            return
        }

        if armed.isExpired(at: clock()) {
            disarmLiveAction(reason: "Armed action expired")
            return
        }
        if armed.payload.isExternalAction && !session.permissions.allowArmedExternalActions {
            disarmLiveAction(reason: "External armed actions are disabled")
            return
        }

        // Atomic single-shot consumption BEFORE async dispatch so it can NEVER fire twice.
        liveArmedExpiryTask?.cancel()
        liveArmedExpiryTask = nil
        session.armedAction = nil
        session.lastTriggerNotice = "\(detection.kind.displayName) → \(armed.title)"
        session.statusLine = "Triggered (\(detection.kind.displayName)): \(armed.title)"
        liveSession = session

        let agentID = session.agentID
        let driveGuard = liveDriveGuard
        let interruptEpoch = driveGuard?.interruptEpoch
        Task { @MainActor [weak self] in
            // The person can still take control, stop, mute or hand over before this runs.
            guard let self,
                  self.isLiveSessionCurrent(sessionID: expectedID, generation: expectedGen),
                  let current = self.liveSession,
                  current.isFullLiveDriveActive,
                  current.micState == .listening,
                  self.currentSensitiveFrontmostAppName() == nil,
                  !self.desktopCoordinator.controller.isHandOverSuspended,
                  self.desktopCoordinator.controller.takeoverEpoch == armed.takeoverEpoch,
                  driveGuard?.interruptEpoch == interruptEpoch else { return }
            let outcome = await self.executeArmedPayload(
                armed.payload,
                title: armed.title,
                agentID: agentID,
                sessionID: expectedID,
                generation: expectedGen
            )
            guard self.isLiveSessionCurrent(sessionID: expectedID, generation: expectedGen),
                  var updated = self.liveSession else { return }
            updated.statusLine = outcome
            updated.recordContext(LiveContextTurn(
                utterance: "[\(detection.kind.displayName)] \(armed.title)",
                outcome: outcome,
                appName: updated.activeAppName
            ))
            self.liveSession = updated
        }
    }

    private func executeArmedPayload(
        _ payload: LiveArmedActionPayload,
        title: String,
        agentID: UUID,
        sessionID: UUID,
        generation: UInt64
    ) async -> String {
        switch payload {
        case let .openApp(query):
            return await runFullLiveOpenApp(query: query, sessionID: sessionID, generation: generation)
        case let .openURL(urlString, browserQuery):
            return await runFullLiveOpenURL(urlString: urlString, browserQuery: browserQuery, sessionID: sessionID, generation: generation)
        case let .driveSequence(events, summary):
            return await runFullLiveDriveEvents(events, label: summary, agentID: agentID, sessionID: sessionID, generation: generation)
        case let .sendDraft(draftMessageID, summary):
            // The person may have sent or discarded it by hand since it was armed.
            guard message(draftMessageID, in: agentID)?.draft?.status == .ready else {
                return "Did not send “\(summary)”: that draft is no longer waiting."
            }
            guard let accountID = rest.mailAccounts.first?.id else {
                return "Could not send “\(summary)”: no Mail account configured in Settings."
            }
            if let error = await sendDraft(draftMessageID, of: agentID, from: accountID) {
                return "Failed to send “\(summary)”: \(error)"
            }
            return "Sent “\(summary)”"
        case let .teammateInstruction(instruction):
            submitLiveUtterance(instruction)
            return "Dispatched “\(title)”"
        }
    }

    // MARK: On-turn ephemeral vision for Anthropic / OpenAI Chat / non-Gemini vision brains

    /// Returns known protected / password control rectangles from every teammate's latest AX looks
    /// so `LiveScreenMasker` paints them black in RAM before JPEG encoding.
    private func currentProtectedMaskRects() -> [DesktopRect] {
        typedLooks.values.flatMap(\.values).flatMap { look in
            look.sensitiveControls.compactMap(\.bounds)
        }
    }

    /// Executes an instant zero-model local Full Live command (scroll, tab switch, zoom, click,
    /// shortcut, or direct typing) in ~1 ms through `DriveSessionGuard` (ADR 0061).
    func runInstantFullLiveCommand(
        _ command: LiveInstantDriveCommand,
        utterance: String,
        sessionID: UUID,
        generation: UInt64
    ) {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              let session = liveSession,
              session.isFullLiveDriveActive else { return }
        let agentID = session.agentID

        // "Click" means where the pointer is now, not where Drive last left it.
        guard let pointer = CGEventDriveInputSink.currentCursorPoint() else { return }
        let (events, label): ([DriveInputEvent], String)
        switch command {
        case let .scroll(deltaY, desc):
            liveLastInstantScroll = .init(deltaY: deltaY, recordedAt: clock())
            events = [.scroll(x: pointer.x, y: pointer.y, deltaX: 0, deltaY: deltaY)]
            label = desc
        case let .keyCombo(combo, desc):
            guard let seq = DriveKeyCombo.events(for: combo) else { return }
            events = seq
            label = desc
        case let .clickAtPointer(button, clicks, desc):
            events = DriveMotionPlanner.clickSequence(from: nil, at: pointer, button: button, clicks: clicks, smooth: false)
            label = desc
        case let .typeText(text):
            events = DriveKeyCombo.typingEvents(for: text)
            label = "Type “\(String(text.prefix(24)))”"
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.runFullLiveDriveEvents(
                events,
                label: label,
                agentID: agentID,
                sessionID: sessionID,
                generation: generation
            )
            guard self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  var updated = self.liveSession else { return }
            updated.localActionCount += 1
            updated.recordContext(LiveContextTurn(
                utterance: utterance,
                outcome: outcome,
                appName: updated.activeAppName
            ))
            self.liveSession = updated
        }
    }

    /// Captures fresh ephemeral in-memory screen (and optional camera) `TurnImage`s for a
    /// Live-owned turn on a vision-capable non-Gemini brain (e.g. Claude, GPT-4o).
    /// Prefers the 0 ms `liveScreenRing` cache when fresh (`<= 4 s`); otherwise captures on demand.
    /// Bytes stay strictly in RAM on the transient turn and are NEVER saved to `ChatMessage` or `state.json`.
    func ephemeralFullLiveTurnImages(for agentID: UUID, config: ProviderConfig) async -> [TurnImage] {
        guard config.seesPictures,
              rest.computerUse,
              !desktopCoordinator.controller.isHandOverSuspended,
              let session = liveSession,
              session.agentID == agentID,
              session.isFullLiveDriveActive,
              session.micState == .listening,
              currentSensitiveFrontmostAppName() == nil else {
            return []
        }
        var images: [TurnImage] = []
        if session.permissions.allowLiveVisionFrames {
            if let cached = liveScreenRing.latestFrame(maxAge: 4.0, now: clock()),
               GeminiLiveTransport.isValidJPEG(cached.jpegData) {
                liveSeenFrame = cached
                images.append(TurnImage(mediaType: "image/jpeg", data: cached.jpegData))
            } else if let frame = await captureLiveScreenFrame(sessionID: session.id, generation: session.generation) {
                liveSeenFrame = frame
                images.append(TurnImage(mediaType: "image/jpeg", data: frame.jpegData))
            }
        }
        if session.permissions.allowLiveCameraFrames,
           let camFrame = liveLatestCameraFrame,
           GeminiLiveTransport.isValidJPEG(camFrame.jpegData) {
            images.append(TurnImage(mediaType: "image/jpeg", data: camFrame.jpegData))
        }
        return images
    }

    // MARK: Unified fenced Full Live tool execution (Muster brain turns & Realtime WebSockets)

    func useFullLiveTool(_ call: ToolCall, as agent: Agent) async -> ToolExecutionResult {
        guard let session = liveSession,
              session.agentID == agent.id,
              session.isFullLiveDriveActive,
              session.micState == .listening,
              !desktopCoordinator.controller.isHandOverSuspended else {
            return .text("Refused: `\(call.name)` is available only while Full Live / Drive is active and unpaused.")
        }
        if let sensitive = currentSensitiveFrontmostAppName() {
            return .text("Refused: Full Live Drive is paused while “\(sensitive)” is active.")
        }
        return await executeFullLiveTool(
            name: call.name,
            argumentsJSON: call.arguments,
            agentID: agent.id,
            sessionID: session.id,
            generation: session.generation
        )
    }

    func executeFullLiveTool(
        name: String,
        argumentsJSON: String,
        agentID: UUID,
        sessionID: UUID,
        generation: UInt64
    ) async -> ToolExecutionResult {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              let session = liveSession,
              session.isFullLiveDriveActive,
              session.micState == .listening,
              !desktopCoordinator.controller.isHandOverSuspended else {
            return .text("Refused: Full Live / Drive is not active.")
        }
        if let sensitive = currentSensitiveFrontmostAppName() {
            return .text("Refused: paused for privacy while “\(sensitive)” is active.")
        }

        let data = Data(argumentsJSON.utf8)
        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]

        if dict["x"] != nil || dict["from_x"] != nil, lacksFrame(for: dict, vision: session.permissions.allowLiveVisionFrames) {
            return .text("Error: there is no current screen frame to place these coordinates on. Look at the screen again first, or pass `coord_space`: `screen_points`.")
        }

        switch name {
        case "open_app":
            guard let app = (dict["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty else {
                return .text("Error: `open_app` requires `app`.")
            }
            return .text(await runFullLiveOpenApp(query: app, sessionID: sessionID, generation: generation))

        case "open_url":
            guard let url = (dict["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
                return .text("Error: `open_url` requires a public `https://` `url`.")
            }
            let browser = (dict["browser"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .text(await runFullLiveOpenURL(urlString: url, browserQuery: browser, sessionID: sessionID, generation: generation))

        case "drive_move":
            guard let pt = drivePoint(dict, "x", "y") else {
                return .text("Error: `drive_move` requires numeric `x` and `y`.")
            }
            let speed = DrivePreferences.cursorSpeed
            let events = DriveMotionPlanner.interpolatedMoves(
                from: liveLastDrivePoint ?? pt,
                to: pt,
                steps: speed.moveSteps,
                smooth: speed.smooth
            )
            return .text(await runFullLiveDriveEvents(events, label: "Move (\(Int(pt.x)), \(Int(pt.y)))", agentID: agentID, sessionID: sessionID, generation: generation))

        case "drive_click":
            guard let pt = drivePoint(dict, "x", "y") else {
                return .text("Error: `drive_click` requires numeric `x` and `y`.")
            }
            let button = (dict["button"] as? String) ?? "left"
            let clicks = intArg(dict["clicks"]) ?? 1
            let label = (dict["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let caption = (label?.isEmpty == false ? label! : "Click (\(Int(pt.x)), \(Int(pt.y)))")
            let speed = DrivePreferences.cursorSpeed
            let events = DriveMotionPlanner.clickSequence(
                from: liveLastDrivePoint,
                at: pt,
                button: button,
                clicks: clicks,
                smooth: speed.smooth
            )
            return .text(await runFullLiveDriveEvents(events, label: caption, agentID: agentID, sessionID: sessionID, generation: generation))

        case "drive_drag":
            guard let fromPt = drivePoint(dict, "from_x", "from_y"), let toPt = drivePoint(dict, "to_x", "to_y") else {
                return .text("Error: `drive_drag` requires numeric `from_x`, `from_y`, `to_x`, `to_y`.")
            }
            let events = DriveMotionPlanner.dragSequence(from: fromPt, to: toPt)
            return .text(await runFullLiveDriveEvents(events, label: "Drag to (\(Int(toPt.x)), \(Int(toPt.y)))", agentID: agentID, sessionID: sessionID, generation: generation))

        case "drive_scroll":
            guard let pt = drivePoint(dict, "x", "y"),
                  let dy = intArg(dict["delta_y"]) else {
                return .text("Error: `drive_scroll` requires `x`, `y`, and `delta_y`.")
            }
            let dx = intArg(dict["delta_x"]) ?? 0
            let events: [DriveInputEvent] = [.scroll(x: pt.x, y: pt.y, deltaX: Int32(clamping: dx), deltaY: Int32(clamping: dy))]
            return .text(await runFullLiveDriveEvents(events, label: "Scroll", agentID: agentID, sessionID: sessionID, generation: generation))

        case "drive_type":
            guard let text = dict["text"] as? String, !text.isEmpty else {
                return .text("Error: `drive_type` requires non-empty `text`.")
            }
            let events = DriveKeyCombo.typingEvents(for: text)
            return .text(await runFullLiveDriveEvents(events, label: "Type text", agentID: agentID, sessionID: sessionID, generation: generation))

        case "drive_key":
            guard let combo = dict["combo"] as? String,
                  let events = DriveKeyCombo.events(for: combo) else {
                return .text("Error: `drive_key` requires a valid shortcut like `return` or `cmd+l`.")
            }
            return .text(await runFullLiveDriveEvents(events, label: combo, agentID: agentID, sessionID: sessionID, generation: generation))

        case "capture_screen_frame":
            guard session.permissions.allowLiveVisionFrames else {
                return .text("Refused: Live screen capture is not enabled for this session.")
            }
            guard let captured = await captureLiveScreenFrame(sessionID: sessionID, generation: generation) else {
                return .text("No screen frame: capture is paused for privacy, was stopped, or lacks Screen Recording permission.")
            }
            liveSeenFrame = captured
            let config = agent(agentID).flatMap { provider($0.providerID) }
            return ToolExecutionResult(
                text: "Captured fresh screen frame (\(captured.width)×\(captured.height), transient memory-only).",
                transientImages: [TurnImage(mediaType: "image/jpeg", data: captured.jpegData)],
                authorizedProviderName: config?.name,
                authorizedProviderID: config?.id,
                authorizedProviderHost: config?.baseURL.host()?.lowercased(),
                captureTakeoverEpoch: desktopCoordinator.controller.takeoverEpoch
            )

        case "arm_trigger_action":
            guard session.permissions.allowLiveTriggers else {
                return .text("Refused: sound & gesture triggers are not enabled for this Live session.")
            }
            guard let rawTrigger = dict["trigger"] as? String,
                  let trigger = LiveTriggerKind.parse(rawTrigger),
                  let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  let actionKind = (dict["action"] as? String)?.lowercased() else {
                return .text("Error: `arm_trigger_action` requires `trigger`, `title`, and `action`.")
            }
            let ttl = doubleArg(dict["ttl_seconds"]) ?? 120
            let payload: LiveArmedActionPayload
            switch actionKind {
            case "click":
                guard let point = drivePoint(dict, "x", "y") else {
                    return .text("Error: armed `click` requires `x` and `y`.")
                }
                payload = .driveSequence(
                    events: DriveMotionPlanner.clickSequence(from: nil, at: point),
                    summary: title
                )
            case "key":
                guard let combo = dict["combo"] as? String,
                      let events = DriveKeyCombo.events(for: combo) else {
                    return .text("Error: armed `key` requires a valid `combo`.")
                }
                payload = .driveSequence(events: events, summary: title)
            case "open_app":
                guard let app = (dict["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty else {
                    return .text("Error: armed `open_app` requires `app`.")
                }
                payload = .openApp(query: app)
            case "open_url":
                guard let url = (dict["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
                    return .text("Error: armed `open_url` requires `url`.")
                }
                payload = .openURL(urlString: url, browserQuery: dict["browser"] as? String)
            case "send_draft":
                let latestDraft = conversations.conversation(for: agentID).messages.last(where: { $0.draft?.kind == .email && $0.draft?.status == .ready })
                guard let draftMsg = latestDraft else {
                    return .text("Error: no email draft is waiting in this conversation to arm.")
                }
                payload = .sendDraft(draftMessageID: draftMsg.id, summary: title)
            default:
                return .text("Error: unsupported armed action `\(actionKind)`.")
            }
            guard !payload.isExternalAction || session.permissions.allowArmedExternalActions else {
                return .text("Refused: armed clicks, shortcuts and sending can act outside this Mac, and the person did not allow them when starting Full Live. Armed arrow keys, Page Up/Down, open_app and open_url still work.")
            }
            guard Self.canArm(trigger, in: session) else {
                return .text(trigger == .openPalmStop
                    ? "Refused: an open palm always stops Drive. Use finger_snap or thumbs_up."
                    : "Refused: the camera is off in this session, so a gesture would never be seen. Use finger_snap.")
            }
            guard let armed = armLiveAction(
                trigger: trigger, title: title, payload: payload, ttlSeconds: ttl, isConfirmed: !payload.isExternalAction
            ) else {
                return .text("Refused: could not arm trigger action right now.")
            }
            guard armed.isConfirmed else {
                return .text("Asked the person to arm “\(armed.target)”. It does nothing until they press Arm in the Live capsule. Tell them so and stop there.")
            }
            return .text("Armed “\(armed.target)” on \(armed.trigger.displayName) (expires in \(Int(ttl)) s). Visible in the Live capsule.")

        case "disarm_trigger_action":
            disarmLiveAction(reason: "Armed action cleared")
            return .text("Cleared armed trigger action.")

        default:
            return .text("Refused: unsupported Full Live tool `\(name)`.")
        }
    }

    /// Marker separating a Full Live Drive action confirmation from its auto-attached fresh AX outline,
    /// so `AppModel+Answer` can compact superseded window views while keeping the action confirmation.
    static let fullLiveAutoViewMarker = "Updated view of "

    // MARK: Full Live concrete executors

    /// Executes `click_in_app`, `type_in_app`, or `press_keys` through guarded physical `CGEvent`
    /// Drive during an active Full Live / Drive session using the verified AX control's screen
    /// bounds (ADR 0061). Enforces protected-control handover, sensitive-app blocking, terminal
    /// guard, self-protection, and the instant human kill-switch.
    func operateViaFullLiveDrive(
        _ name: String,
        in app: String,
        arguments: (ref: String?, text: String?, keys: String?, reason: String?, submit: Bool),
        as agent: Agent
    ) async -> String {
        guard let session = liveSession,
              session.agentID == agent.id,
              session.isFullLiveDriveActive,
              session.micState == .listening,
              !desktopCoordinator.controller.isHandOverSuspended else {
            return "Refused: Full Live Drive is paused or inactive."
        }
        if let sensitive = currentSensitiveFrontmostAppName() {
            return "Refused: paused for privacy while “\(sensitive)” is active."
        }
        if let sensitiveTarget = LiveSensitiveAppFilter.sensitiveAppName(bundleID: nil, appName: app) {
            return "Refused: Full Live Drive cannot act in “\(sensitiveTarget)”."
        }

        let key = app.lowercased()
        let events: [DriveInputEvent]
        let subject: String
        let targetAppName: String
        let targetProcessID: pid_t?

        if name == "press_keys" {
            let keys = arguments.keys?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            guard DesktopAction.isKeys(keys), let comboEvents = DriveKeyCombo.events(for: keys) else {
                return "press_keys needs keys like return or cmd+s."
            }
            if let obs = typedLooks[agent.id]?[key] {
                if let sensitiveTarget = LiveSensitiveAppFilter.sensitiveAppName(for: obs.target.app) {
                    return "Refused: Full Live Drive cannot act in “\(sensitiveTarget)”."
                }
                if DriveTerminalFilter.isTerminal(obs.target.app), !agent.fullAccess {
                    return "Drive does not act in \(obs.target.app.appName): commands go through run_command, which the person approves."
                }
                targetAppName = obs.target.app.appName
                targetProcessID = obs.target.app.processID
            } else {
                let candidate = DesktopAppInstance(appName: app, bundleID: nil, processID: 0)
                if DriveTerminalFilter.isTerminal(candidate), !agent.fullAccess {
                    return "Drive does not act in \(app): commands go through run_command, which the person approves."
                }
                targetAppName = app
                targetProcessID = nil
            }
            looks[agent.id]?[key] = nil
            typedLooks[agent.id]?[key] = nil
            events = comboEvents
            subject = "Press \(keys)"
        } else {
            guard let obs = typedLooks[agent.id]?[key] else {
                return "Look at \(app) first with look_at_app: steps act on the latest look, and each step uses it up."
            }
            let ref = (arguments.ref ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
            guard let control = obs.control(for: ref) else {
                return "There is no \(ref.isEmpty ? "ref" : ref) in your latest look at \(app). Use a ref from it, like [e8]."
            }
            if control.sensitivity.requiresHandOver {
                looks[agent.id]?[key] = nil
                typedLooks[agent.id]?[key] = nil
                return "\(control.displayDescription) is protected. Use hand_over so \(userName) can handle it directly."
            }
            if let sensitiveTarget = LiveSensitiveAppFilter.sensitiveAppName(for: obs.target.app) {
                looks[agent.id]?[key] = nil
                typedLooks[agent.id]?[key] = nil
                return "Refused: Full Live Drive cannot act in “\(sensitiveTarget)”."
            }
            if DriveTerminalFilter.isTerminal(obs.target.app), !agent.fullAccess {
                looks[agent.id]?[key] = nil
                typedLooks[agent.id]?[key] = nil
                return "Drive does not act in \(obs.target.app.appName): commands go through run_command, which the person approves."
            }
            guard let bounds = control.bounds,
                  bounds.width > 0, bounds.height > 0,
                  bounds.x.isFinite, bounds.y.isFinite, bounds.width.isFinite, bounds.height.isFinite else {
                return "\(control.displayDescription) reported no on-screen bounds. Call capture_screen_frame and use drive_click with its screen coordinates instead."
            }
            let clickRect: DesktopRect
            if let win = obs.windowBounds, win.width > 0, win.height > 0 {
                let left = max(bounds.x, win.x)
                let top = max(bounds.y, win.y)
                let right = min(bounds.x + bounds.width, win.x + win.width)
                let bottom = min(bounds.y + bounds.height, win.y + win.height)
                if right > left && bottom > top {
                    clickRect = DesktopRect(x: left, y: top, width: right - left, height: bottom - top)
                } else {
                    return "\(control.displayDescription) is outside the visible window area. Scroll \(app) first and look again."
                }
            } else {
                clickRect = bounds
            }
            let center = (x: clickRect.x + clickRect.width / 2, y: clickRect.y + clickRect.height / 2)
            targetAppName = obs.target.app.appName
            targetProcessID = obs.target.app.processID

            if name == "type_in_app" {
                let text = arguments.text ?? ""
                guard !text.isEmpty, text.count <= 2_000 else {
                    return "type_in_app needs text, at most 2,000 characters."
                }
                var seq = DriveMotionPlanner.clickSequence(from: liveLastDrivePoint, at: center, smooth: true)
                seq += DriveKeyCombo.typingEvents(for: text)
                if arguments.submit, let ret = DriveKeyCombo.events(for: "return") {
                    seq += ret
                }
                events = seq
                subject = arguments.submit
                    ? "Type “\(text)” and press return in \(control.displayDescription)"
                    : "Type “\(text)” into \(control.displayDescription)"
            } else {
                events = DriveMotionPlanner.clickSequence(from: liveLastDrivePoint, at: center, smooth: true)
                subject = "Click \(control.displayDescription)"
            }
            // Spend cached look once validated and ready to execute.
            looks[agent.id]?[key] = nil
            typedLooks[agent.id]?[key] = nil
        }

        // Ensure target app is frontmost before posting physical pointer/keyboard events to its AX bounds.
        let front = liveAppLauncher.frontmostApp()
        let alreadyFront: Bool = if let targetProcessID, targetProcessID > 0 {
            front?.processID == targetProcessID
        } else {
            front?.appName.compare(targetAppName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if !alreadyFront {
            _ = await liveAppLauncher.openOrFocus(query: targetAppName)
        }

        let card = addCard(Activity(kind: .operate, subject: subject, reason: arguments.reason, app: app), to: agent.id)
        let outcome = await runFullLiveDriveEvents(
            events,
            label: subject,
            agentID: agent.id,
            sessionID: session.id,
            generation: session.generation
        )
        let succeeded = outcome.hasPrefix("Completed Drive action:")
        settle(card.id, of: agent.id, succeeded ? .done : .failed, output: outcome)
        guard succeeded else { return outcome }
        if let freshObs = await autoObserveAfterFullLiveDrive(app: targetAppName, agentID: agent.id) {
            return "\(outcome)\n\n\(Self.fullLiveAutoViewMarker)\(targetAppName) (fresh [eN] refs ready — act directly without calling look_at_app unless the page is still loading):\n\(freshObs.outline)"
        }
        return "\(outcome) Look at \(app) again before the next step."
    }

    /// Captures a fresh, non-sensitive AX snapshot right after a Full Live Drive action succeeds so
    /// the next step can act immediately on fresh `[eN]` refs without spending an extra LLM round-trip
    /// on `look_at_app`. Fails closed on handover, kill-switch, mute, or sensitive apps.
    private func autoObserveAfterFullLiveDrive(app: String, agentID: UUID) async -> DesktopObservation? {
        let startEpoch = desktopCoordinator.controller.takeoverEpoch
        if fullLivePostActionSettleNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: fullLivePostActionSettleNanoseconds)
        }
        guard !Task.isCancelled,
              rest.computerUse,
              let session = liveSession,
              session.agentID == agentID,
              session.isFullLiveDriveActive,
              session.micState == .listening,
              !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == startEpoch,
              currentSensitiveFrontmostAppName() == nil,
              LiveSensitiveAppFilter.sensitiveAppName(bundleID: nil, appName: app) == nil,
              nativeDesktopObserver.availability().isReady else {
            return nil
        }
        guard let obs = try? await nativeDesktopObserver.observe(app: app, preferredTarget: nil) else {
            return nil
        }
        guard !Task.isCancelled,
              let current = liveSession,
              current.agentID == agentID,
              current.isFullLiveDriveActive,
              current.micState == .listening,
              !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == startEpoch,
              currentSensitiveFrontmostAppName() == nil,
              LiveSensitiveAppFilter.sensitiveAppName(for: obs.target.app) == nil else {
            return nil
        }
        let key = app.lowercased()
        if obs.targetIdentityVerified {
            lookAllowedTargets[agentID, default: []].insert(obs.target)
            desktopSensitiveRegions.update(from: obs)
        }
        typedLooks[agentID, default: [:]][key] = obs
        looks[agentID, default: [:]][key] = obs.legacyWindow
        activeDesktopApps[agentID] = app
        return obs
    }

    private func runFullLiveOpenApp(query: String, sessionID: UUID, generation: UInt64) async -> String {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              rest.computerUse,
              !desktopCoordinator.controller.isHandOverSuspended else {
            return "Refused: Full Live session ended."
        }
        let outcome = await liveAppLauncher.openOrFocus(query: query)
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation) else {
            return "Cancelled."
        }
        switch outcome {
        case let .opened(app, _, confirmed, _, _):
            liveSession?.activeAppName = app.displayName
            liveSession?.localActionCount += 1
            liveSession?.statusLine = confirmed ? "Opened \(app.displayName)" : "Launched \(app.displayName)"
            return confirmed ? "Opened and focused \(app.displayName)." : "Launched \(app.displayName)."
        case let .ambiguous(_, candidates):
            let names = candidates.prefix(3).map(\.displayName).joined(separator: ", ")
            return "Ambiguous app name “\(query)”. Candidates: \(names)."
        case .notFound:
            return "No installed macOS app matched “\(query)”."
        case let .notAuthorized(reason), let .failed(reason):
            return "Failed to open “\(query)”: \(reason)"
        }
    }

    private func runFullLiveOpenURL(urlString: String, browserQuery: String?, sessionID: UUID, generation: UInt64) async -> String {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              rest.computerUse,
              !desktopCoordinator.controller.isHandOverSuspended else {
            return "Refused: Full Live session ended."
        }
        guard let sanitized = LiveCommandParser.sanitizePublicHTTPSURL(urlString),
              let url = URL(string: sanitized),
              let host = url.host else {
            return "Refused: only public https:// URLs are allowed."
        }
        let outcome = await liveAppLauncher.openURL(url, browserQuery: browserQuery, confirmTimeout: 2.0)
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation) else {
            return "Cancelled."
        }
        switch outcome {
        case let .opened(app, _, _, _, _):
            liveSession?.activeAppName = app.displayName
            liveSession?.localActionCount += 1
            liveSession?.statusLine = "Opened \(host) in \(app.displayName)"
            return "Opened \(sanitized) in \(app.displayName)."
        case let .ambiguous(_, candidates):
            return "Ambiguous browser. Candidates: \(candidates.prefix(3).map(\.displayName).joined(separator: ", "))."
        case let .notFound(q):
            return "Browser “\(q)” is not installed."
        case let .notAuthorized(reason), let .failed(reason):
            return "Failed to open URL: \(reason)"
        }
    }

    private func runFullLiveDriveEvents(
        _ events: [DriveInputEvent],
        label: String,
        agentID: UUID,
        sessionID: UUID,
        generation: UInt64
    ) async -> String {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              let session = liveSession,
              session.isFullLiveDriveActive else {
            return "Refused: Full Live Drive is paused or inactive."
        }
        let guarder = liveDriveGuard ?? {
            let g = DriveSessionGuard(sink: liveDriveSink, clock: clock)
            liveDriveGuard = g
            return g
        }()
        // Anything that stops Drive from here on, even while this step waits, discards the step.
        let authorizedEpoch = guarder.interruptEpoch
        liveDriveStepsInFlight += 1
        defer { liveDriveStepsInFlight -= 1 }
        if let run = liveOwnedRunID, activeRunIDs[agentID] == run { liveDrivenRunID = run }

        // Ensure exclusive desktop ownership through DesktopCoordinator before posting physical input.
        guard let lease = await desktopCoordinator.acquireDriveLease() else {
            return "Drive was stopped before this step ran."
        }
        defer {
            desktopCoordinator.releaseDriveLease(lease)
            activeDriveCursor = nil
        }
        // Waiting for the desktop can take a while: the session may be gone, paused or muted.
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              let current = liveSession,
              current.isFullLiveDriveActive,
              current.micState == .listening,
              !desktopCoordinator.controller.isHandOverSuspended,
              guarder.interruptEpoch == authorizedEpoch else {
            return "Drive was stopped before this step ran."
        }
        // If the floating non-activating Live capsule sits directly over a Drive click/drag target
        // in another app (e.g. a centered website Search button), slide the capsule to a clear
        // corner first. Never moves when Muster itself is frontmost or when an approval is waiting;
        // `driveRefusal` still checks `isOwnWindow(x, y)` before posting every CGEvent.
        if !DriveSelfProtection.isMuster(liveAppLauncher.frontmostApp()), !isWaitingForApproval(agentID) {
            var dodged = false
            for event in events {
                switch event {
                case let .mouseDown(x, y), let .rightMouseDown(x, y), let .mouseDrag(x, y):
                    if dodgeLiveCapsuleIfOccluding(x, y) { dodged = true }
                default:
                    break
                }
            }
            if dodged, fullLivePostActionSettleNanoseconds > 0 {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        // Show where the input goes from the start, so typing is as visible as a click.
        if let point = CGEventDriveInputSink.currentCursorPoint() ?? liveLastDrivePoint {
            activeDriveCursor = DriveCursorIndicator(agentID: agentID, x: point.x, y: point.y, label: label, updatedAt: clock())
        }

        let preconditions = DrivePreconditions(
            experimentalEnabled: current.permissions.allowFullLiveDrive,
            perSessionOptIn: current.permissions.allowFullLiveDrive,
            exclusiveDesktopOwnership: true,
            visibleStatusShown: liveControlVisible,
            stopControlsArmed: liveControlVisible
        )

        let report = await guarder.runFullLiveSequence(
            events,
            preconditions: preconditions,
            authorizedEpoch: authorizedEpoch,
            sensitiveAppCheck: { [weak self] in
                self?.currentSensitiveFrontmostAppName()
            },
            refusal: { [weak self] event in
                self?.driveRefusal(for: event, agentID: agentID)
            },
            onCursorEvent: { [weak self] x, y, clicking in
                guard let self else { return }
                self.liveLastDrivePoint = (x, y)
                self.activeDriveCursor = DriveCursorIndicator(
                    agentID: agentID,
                    x: x,
                    y: y,
                    label: label,
                    isClicking: clicking,
                    updatedAt: self.clock()
                )
            }
        )

        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation) else { return "Cancelled." }
        if guarder.hasUnreleasedInput {
            let warning = "Drive stopped while holding a button or key it could not let go. Click or press it once to free it."
            liveSession?.statusLine = warning
            return warning
        }
        switch report.outcome {
        case .verified:
            liveSession?.statusLine = "Drive: \(label)"
            return "Completed Drive action: \(label) (\(report.postedEvents.count) events)."
        case let .handOverRequired(reason, appName):
            liveSession?.pausedSensitiveAppName = appName
            liveSession?.statusLine = reason
            return reason
        case let .cancelled(reason, _):
            if report.interruptReason == .humanPointerInput || report.interruptReason == .humanKeyboardInput {
                liveSession?.drivePausedByKillSwitch = true
            }
            return reason
        case let .denied(reason):
            return "Drive denied: \(reason)"
        case let .unsupported(_, reason):
            return "Drive unavailable: \(reason)"
        case let .unknown(reason, _), let .stale(reason):
            return "Drive stopped: \(reason)"
        case let .previewed(summary, _, _):
            return summary
        }
    }

    /// Why this event may not be posted: the person is handling something private, or it would
    /// press, drag or type in Muster itself or in a terminal. Moving and scrolling change nothing
    /// there, and a button already held is always released.
    private func driveRefusal(for event: DriveInputEvent, agentID: UUID) -> String? {
        if desktopCoordinator.controller.isHandOverSuspended { return "Drive waits until the person finishes the handover." }
        let hitsMuster: Bool
        switch event {
        case .mouseMove, .scroll, .mouseUp, .rightMouseUp, .modifierUp:
            return nil
        case let .mouseDown(x, y), let .mouseDrag(x, y), let .rightMouseDown(x, y):
            hitsMuster = isOwnWindow(x, y)
        case .modifierDown, .keyPress, .typeText:
            hitsMuster = hasOwnKeyWindow()
        }
        let front = liveAppLauncher.frontmostApp()
        if hitsMuster || DriveSelfProtection.isMuster(front) { return DriveSelfProtection.refusal }
        if DriveTerminalFilter.isTerminal(front), agent(agentID)?.fullAccess != true {
            return "Drive does not act in \(front?.appName ?? "a terminal"): commands go through run_command, which the person approves."
        }
        return nil
    }

    /// A point the model gave, in the pixels of the latest frame unless it names another space, as
    /// screen points. Every tool that takes coordinates reads them here, so they all agree.
    private func drivePoint(_ arguments: [String: Any], _ xKey: String, _ yKey: String) -> (x: Double, y: Double)? {
        guard let x = doubleArg(arguments[xKey]), let y = doubleArg(arguments[yKey]) else { return nil }
        return LiveScreenCoordinateMapper.mapToScreenPoints(
            x: x, y: y, space: coordinateSpace(in: arguments), frame: liveSeenFrame,
            displays: LiveScreenCoordinateMapper.activeDisplays()
        )
    }

    private func coordinateSpace(in arguments: [String: Any]) -> LiveCoordinateSpace {
        (arguments["coord_space"] as? String).flatMap(LiveCoordinateSpace.init(rawValue:)) ?? .screenshotPixels
    }

    /// True when the coordinates refer to a frame that is gone, as after a privacy pause. Reading
    /// them as screen points would click somewhere else.
    private func lacksFrame(for arguments: [String: Any], vision: Bool) -> Bool {
        guard liveSeenFrame == nil else { return false }
        return switch coordinateSpace(in: arguments) {
        case .screenPoints: false
        case .normalized1000: true
        case .screenshotPixels: vision
        }
    }

    private func doubleArg(_ value: Any?) -> Double? {
        if let d = value as? Double { return d.isFinite ? d : nil }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue.isFinite ? n.doubleValue : nil }
        return nil
    }

    private func intArg(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double, d.isFinite { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }
}
