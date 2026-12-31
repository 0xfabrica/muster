import Foundation

/// Muster Live orchestration on `AppModel` (Spec 0005, ADR 0060):
/// - Ephemeral, teammate-isolated Live session with separated `micState` and `workState`.
/// - Single microphone owner arbitration across `Call`, `PushToTalk` and `Live`.
/// - Deterministic instant local lane (0 network calls) for `para`/`stop`, `deja de escuchar`/
///   `cierra live`, `silencia`/`mute`, and verified `NSWorkspace` app open/focus/switch.
/// - Full-duplex voice interruption & plan replacement wired into `AnswerScope`, `takeoverEpoch`,
///   `DesktopCoordinator` and `DesktopSessionController` without disturbing other teammates.
/// - Zero persistence of audio, partial captions, frames or secrets; fail-closed on close,
///   sleep, lock, permission denial, handover, double-Escape, or disappearing control UI.
extension AppModel {
    // MARK: Live capability & status accessors

    /// Evaluates honest Realtime vs local-first capability for `agentID`.
    public func liveRealtimeCapability(for agentID: UUID) -> LiveRealtimeCapability {
        guard let agent = agent(agentID) else {
            return .unsupported(reason: "Teammate not found.", localFallbackSummary: "Local app switching is unavailable.")
        }
        let config = provider(agent.providerID)
        let hasKey = config.map { !apiKey(for: $0.id).isEmpty } ?? false
        let signedInChatGPT = rest.chatGPT?.isSignedIn == true
        return LiveRealtimeCapability.evaluate(
            provider: config,
            hasAPIKey: hasKey,
            isSignedInChatGPT: signedInChatGPT,
            offersMusterTools: offersTools(to: agent)
        )
    }

    /// True whenever a Live session is active (even if muted or paused for handover).
    public var isLiveActive: Bool { liveSession != nil }

    // MARK: Lifecycle: start, mute, stop task, close

    /// Starts an ephemeral Muster Live session for `agentID` after an explicit user action.
    /// Ends any existing Call or Push-to-Talk session so only one feature owns the microphone.
    public func startLive(
        for agentID: UUID,
        desktopMode: DesktopMode? = .guide,
        permissions: LivePermissions = LivePermissions(),
        budgets: LiveBudgets = .default,
        locale: Locale = .current
    ) {
        guard let agent = agent(agentID) else { return }
        guard agent.destination.isLocal else {
            append(ChatMessage(role: .assistant, content: Self.screenAway(agent), isError: true), to: agentID)
            save()
            return
        }

        if rest.computerUse, desktopMode != nil || permissions.allowFullLiveDrive,
           let issue = desktopBrainIssue(for: agent) {
            append(ChatMessage(role: .assistant, content: issue, isError: true), to: agentID)
            save()
            return
        }

        // Enforce single microphone owner across Call, PushToTalk, and Live.
        endCall()
        cancelPushToTalk()
        stopLive(reason: nil, keepControlVisible: true)

        liveGeneration &+= 1
        let gen = liveGeneration
        let startedDuringHandOver = desktopCoordinator.controller.isHandOverSuspended
        var effectivePermissions = permissions
        if !rest.computerUse || startedDuringHandOver {
            effectivePermissions.allowLocalAppLaunch = false
            effectivePermissions.allowLocalURLOpen = false
            effectivePermissions.allowSessionSafeDesktop = false
            effectivePermissions.allowFullLiveDrive = false
            effectivePermissions.allowLiveVisionFrames = false
            effectivePermissions.allowLiveCameraFrames = false
            effectivePermissions.allowLiveTriggers = false
            effectivePermissions.allowArmedExternalActions = false
        }
        if startedDuringHandOver {
            effectivePermissions.allowRemoteRealtimeAudio = false
        }
        // Standard Live (allowFullLiveDrive == false) preserves every ADR 0060 invariant:
        // continuous vision, camera, triggers, and physical Drive stay disabled unless explicitly
        // opted into Full Live / Drive (ADR 0061).
        if !effectivePermissions.allowFullLiveDrive {
            effectivePermissions.allowLiveVisionFrames = false
            effectivePermissions.allowLiveCameraFrames = false
            effectivePermissions.allowLiveTriggers = false
            effectivePermissions.allowArmedExternalActions = false
        }
        let effectiveMode: DesktopMode? = {
            guard rest.computerUse else { return nil }
            if effectivePermissions.allowFullLiveDrive {
                return .drive
            }
            return desktopMode
        }()
        if effectiveMode == nil {
            effectivePermissions.allowSessionSafeDesktop = false
        }

        let capability = liveRealtimeCapability(for: agentID)
        let initialRealtime: LiveRealtimeStatus
        var resolvedRealtimeKind: LiveRealtimeKind?
        if startedDuringHandOver {
            initialRealtime = .localOnly(reason: "Started during handover — restart Live after handover to authorize sensitive permissions.")
        } else {
            switch capability {
            case let .supported(providerName, endpointHost, model, kind, _):
                if effectivePermissions.allowRemoteRealtimeAudio {
                    initialRealtime = .ready(providerName: providerName, endpointHost: endpointHost, model: model)
                    resolvedRealtimeKind = kind
                } else {
                    initialRealtime = .localOnly(reason: "Local voice active. Enable remote audio opt-in to connect \(kind.displayName).")
                }
            case let .unsupported(reason, _):
                initialRealtime = .localOnly(reason: reason)
            }
        }

        let liveFront: String? = {
            guard let app = liveAppLauncher.frontmostApp() else { return nil }
            if let ownID = Bundle.main.bundleIdentifier,
               app.bundleID?.caseInsensitiveCompare(ownID) == .orderedSame {
                return nil
            }
            if app.appName.caseInsensitiveCompare("Muster") == .orderedSame {
                return nil
            }
            return app.appName
        }()
        var session = LiveSession(
            agentID: agentID,
            generation: gen,
            localeIdentifier: locale.identifier,
            desktopMode: effectiveMode,
            permissions: effectivePermissions,
            budgets: budgets,
            realtimeStatus: initialRealtime,
            activeAppName: liveFront,
            startedAt: clock()
        )
        if startedDuringHandOver {
            session.micState = .pausedForHandOver
            session.statusLine = "Paused during handover"
        } else {
            session.micState = .starting
            session.statusLine = "Starting Live for \(agent.name)…"
        }

        liveSessionTakeoverEpoch = desktopCoordinator.controller.takeoverEpoch
        liveSeenRealtimeToolCallIDs.removeAll()
        liveOwnedRunID = nil
        liveActiveDesktopGeneration = nil
        liveWasMutedBeforeHandOver = false
        liveEventGate.reset(sessionID: session.id, sessionGeneration: gen)
        invalidateLiveAudioQueue()
        liveSession = session
        liveSegmenter = LiveSpeechSegmenter()
        liveControlVisible = true
        microphoneOwner = .live(sessionID: session.id, agentID: agentID)

        // Start persistent continuous microphone listener off the UI turn.
        // Wait for microphone authorization & startup to succeed BEFORE connecting any
        // optional remote Realtime transport so a permission denial never leaves a socket open.
        let listener = makeLiveListener()
        liveListener = listener
        let sessionID = session.id
        let gate = liveEventGate
        let wantsPCM16 = (resolvedRealtimeKind != nil) && effectivePermissions.allowRemoteRealtimeAudio
        let soundDetector: (any LiveSoundTriggerDetecting)? = (effectivePermissions.allowFullLiveDrive && effectivePermissions.allowLiveTriggers)
            ? makeLiveSoundTriggerDetector()
            : nil
        let realtimePlan: (providerName: String, endpointHost: String, model: String, kind: LiveRealtimeKind, apiKey: String, instructions: String)? = {
            guard case let .ready(providerName, endpointHost, model) = initialRealtime,
                  let kind = resolvedRealtimeKind,
                  effectivePermissions.allowRemoteRealtimeAudio,
                  let config = provider(agent.providerID) else { return nil }
            let key = apiKey(for: config.id)
            guard !key.isEmpty else { return nil }
            let instructions: String
            if effectivePermissions.allowFullLiveDrive {
                let sees = kind == .geminiLive && effectivePermissions.allowLiveVisionFrames
                instructions = "You are \(agent.name), a concise Full Live teammate in Muster on macOS. \(sees ? "You can see the live screen" : "You cannot see the screen, so prefer open_app, open_url, drive_key and drive_type over coordinates"). You can open verified Mac apps (open_app/open_url), drive the cursor/keyboard (drive_click/drive_type/drive_key/drive_scroll/drive_drag), and arm finger-snap or hand-gesture trigger actions (arm_trigger_action). Stop immediately if the user takes control."
            } else {
                instructions = "You are \(agent.name), a concise voice teammate in Muster Live. Answer briefly and use tools only when asked."
            }
            return (providerName, endpointHost, model, kind, key, instructions)
        }()

        liveListenTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await listener.start(
                    locale: locale,
                    endpointingPause: budgets.endpointingPause,
                    streamPCM16: wantsPCM16,
                    soundTriggerDetector: soundDetector
                ) { [weak self] event in
                    // Stamp synchronously at callback origin BEFORE hopping to MainActor so
                    // mute, handover, stopTask, error, or close invalidate in-flight callbacks.
                    guard let stamp = gate.stampAtOrigin(sessionID: sessionID, sessionGeneration: gen, for: event) else {
                        return
                    }
                    Task { @MainActor [weak self] in
                        self?.handleLiveAudioEvent(event, stamp: stamp)
                    }
                }
                guard !Task.isCancelled,
                      self.isLiveSessionCurrent(sessionID: sessionID, generation: gen) else {
                    listener.stop()
                    return
                }
                if self.desktopCoordinator.controller.isHandOverSuspended {
                    self.liveEventGate.invalidateAll(accepting: false)
                    listener.setMuted(true)
                    if var current = self.liveSession {
                        Self.revokeAllSensitivePermissions(on: &current)
                        current.micState = .pausedForHandOver
                        current.statusLine = "Paused during handover"
                        self.liveSession = current
                    }
                    return
                }
                self.liveEventGate.setAccepting(audio: true, commands: true)
                self.liveSession?.micState = .listening
                self.liveSession?.statusLine = "Listening"

                // Start Full Live subsystems (screen stream, optional camera, sensitive app guard).
                if effectivePermissions.allowFullLiveDrive {
                    self.startFullLiveSubsystems(
                        sessionID: sessionID,
                        generation: gen,
                        realtimeKind: resolvedRealtimeKind
                    )
                }

                // Connect optional Realtime transport ONLY after mic authorization succeeded
                // and only while remote audio permission is still active.
                if let plan = realtimePlan,
                   self.liveSession?.permissions.allowRemoteRealtimeAudio == true {
                    self.startLiveRealtimeConnection(
                        sessionID: sessionID,
                        generation: gen,
                        providerName: plan.providerName,
                        endpointHost: plan.endpointHost,
                        model: plan.model,
                        kind: plan.kind,
                        apiKey: plan.apiKey,
                        instructions: plan.instructions
                    )
                }
            } catch is CancellationError {
                listener.stop()
            } catch {
                listener.stop()
                guard self.isLiveSessionCurrent(sessionID: sessionID, generation: gen) else { return }
                let message = error.localizedDescription
                self.teardownLiveIO(sessionID: sessionID)
                if let callErr = error as? CallError, case .notAllowed = callErr {
                    self.liveSession?.micState = .permissionDenied(message)
                    self.liveSession?.statusLine = message
                } else {
                    self.liveSession?.micState = .error(message)
                    self.liveSession?.statusLine = message
                }
            }
        }
    }

    private static func revokeAllSensitivePermissions(on session: inout LiveSession) {
        session.permissions.allowSessionSafeDesktop = false
        session.permissions.allowLocalAppLaunch = false
        session.permissions.allowLocalURLOpen = false
        session.permissions.allowRemoteRealtimeAudio = false
        session.permissions.allowLiveVisionFrames = false
        session.permissions.allowFullLiveDrive = false
        session.drivePausedByKillSwitch = false
        session.requiresDriveResume = false
        session.permissions.allowLiveCameraFrames = false
        session.permissions.allowLiveTriggers = false
        session.permissions.allowArmedExternalActions = false
        session.screenStreamActive = false
        session.cameraStreamActive = false
        session.triggersActive = false
        session.armedAction = nil
        if case .localOnly = session.realtimeStatus {
            // keep localOnly
        } else {
            session.realtimeStatus = .localOnly(reason: "Sensitive Live permissions expired on handover. Restart Live to re-authorize.")
        }
    }

    private func startLiveRealtimeConnection(
        sessionID: UUID,
        generation: UInt64,
        providerName: String,
        endpointHost: String,
        model: String,
        kind: LiveRealtimeKind,
        apiKey: String,
        instructions: String
    ) {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              liveListener != nil,
              !desktopCoordinator.controller.isHandOverSuspended,
              liveSession?.permissions.allowRemoteRealtimeAudio == true else { return }
        let fullLiveEnabled = liveSession?.permissions.allowFullLiveDrive == true
        let visionEnabled = fullLiveEnabled && liveSession?.permissions.allowLiveVisionFrames == true
        let nativeAudioEnabled = fullLiveEnabled && liveSession?.permissions.allowSpokenOutput == true && kind == .geminiLive
        let transport = makeLiveRealtimeTransport(kind)
        liveRealtimeTransport = transport
        liveRealtimeTask = Task { @MainActor [weak self] in
            do {
                try await transport.connect(
                    endpointHost: endpointHost,
                    model: model,
                    apiKey: apiKey,
                    instructions: instructions,
                    enableAudioInput: true,
                    enableVisionFrames: visionEnabled,
                    enableFullLiveDriveTools: fullLiveEnabled,
                    enableNativeAudioOutput: nativeAudioEnabled
                ) { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleLiveRealtimeEvent(event, sessionID: sessionID, generation: generation)
                    }
                }
                guard let self,
                      !Task.isCancelled,
                      self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                      self.liveListener != nil,
                      self.liveRealtimeTransport === transport,
                      !self.desktopCoordinator.controller.isHandOverSuspended,
                      self.liveSession?.permissions.allowRemoteRealtimeAudio == true,
                      let micState = self.liveSession?.micState,
                      !Self.isMicTerminated(micState) else {
                    transport.disconnect()
                    return
                }
                self.liveSession?.realtimeStatus = .connected(providerName: providerName, endpointHost: endpointHost)
            } catch {
                transport.disconnect()
                guard let self,
                      !Task.isCancelled,
                      self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                      self.liveRealtimeTransport === transport else { return }
                self.liveRealtimeTransport = nil
                self.invalidateLiveAudioQueue()
                self.liveSession?.realtimeStatus = .disconnected(reason: "Realtime unavailable (\(error.localizedDescription)); using local voice.")
            }
        }
    }

    private static func isMicTerminated(_ state: LiveMicState) -> Bool {
        switch state {
        case .off, .permissionDenied, .error: true
        case .starting, .listening, .muted, .pausedForHandOver, .pausedForSpeechOutput: false
        }
    }

    /// Centralized teardown of all Live audio, local-launch, vision, camera, Drive, and Realtime resources.
    private func teardownLiveIO(sessionID: UUID?) {
        liveLevel = 0
        liveEventGate.close()
        invalidateLiveAudioQueue()
        liveListenTask?.cancel()
        liveListenTask = nil
        liveListener?.stop()
        liveListener = nil
        cancelPendingLiveLocalAction()
        teardownFullLiveSubsystems()
        liveRealtimeTask?.cancel()
        liveRealtimeTask = nil
        liveRealtimeTransport?.disconnect()
        liveRealtimeTransport = nil
        if let sid = sessionID, case .live(let ownerSID, _) = microphoneOwner, ownerSID == sid {
            microphoneOwner = .none
        }
    }

    /// Invalidates any queued remote PCM16 audio chunks immediately so nothing buffered before mute,
    /// handover, error, or close can be dispatched later.
    func invalidateLiveAudioQueue() {
        liveEventGate.bumpAudioEpoch()
        liveAudioSendQueue.removeAll()
        liveAudioDrainTask?.cancel()
        liveAudioDrainTask = nil
        liveAudioDrainID = nil
    }

    private static let maxLiveAudioQueueDepth = 16

    private func enqueueLivePCM16Audio(_ pcmData: Data, sampleRate: Int, stamp: LiveEventGate.Stamp) {
        liveAudioSendQueue.append((
            stamp: stamp,
            pcmData: pcmData,
            sampleRate: sampleRate
        ))
        if liveAudioSendQueue.count > Self.maxLiveAudioQueueDepth {
            liveAudioSendQueue.removeFirst(liveAudioSendQueue.count - Self.maxLiveAudioQueueDepth)
        }
        guard liveAudioDrainTask == nil else { return }
        let drainID = UUID()
        liveAudioDrainID = drainID
        liveAudioDrainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                // A cancelled older consumer MUST NEVER clear the reference to a newer consumer.
                if self.liveAudioDrainID == drainID {
                    self.liveAudioDrainTask = nil
                    self.liveAudioDrainID = nil
                }
            }
            while !Task.isCancelled, !self.liveAudioSendQueue.isEmpty {
                let item = self.liveAudioSendQueue.removeFirst()
                guard self.liveAudioDrainID == drainID,
                      self.liveEventGate.isValidAudio(item.stamp),
                      self.isLiveSessionCurrent(sessionID: item.stamp.sessionID, generation: item.stamp.sessionGeneration),
                      let current = self.liveSession,
                      current.micState == .listening,
                      !self.desktopCoordinator.controller.isHandOverSuspended,
                      !current.requiresDriveResume,
                      current.permissions.allowRemoteRealtimeAudio,
                      let transport = self.liveRealtimeTransport,
                      transport.isConnected else {
                    self.liveAudioSendQueue.removeAll()
                    return
                }
                try? await transport.sendAudioPCM16(item.pcmData, sampleRate: item.sampleRate)
            }
        }
    }

    /// Toggles Live microphone mute without ending the session or interrupting active work.
    public func toggleLiveMute() {
        guard var session = liveSession else { return }
        switch session.micState {
        case .listening:
            liveEventGate.invalidateAll(accepting: false)
            invalidateLiveAudioQueue()
            forgetLiveFrames()
            interruptDrive(reason: .emergencyStop)
            liveArmedExpiryTask?.cancel()
            liveArmedExpiryTask = nil
            session.armedAction = nil
            session.micState = .muted
            session.partialTranscript = ""
            session.statusLine = "Muted"
            liveSession = session
            liveListener?.setMuted(true)
            liveLevel = 0
        case .muted:
            guard !desktopCoordinator.controller.isHandOverSuspended else {
                liveWasMutedBeforeHandOver = false
                liveEventGate.invalidateAll(accepting: false)
                session.micState = .pausedForHandOver
                session.statusLine = "Paused during handover"
                liveSession = session
                liveListener?.setMuted(true)
                return
            }
            liveEventGate.setAccepting(audio: true, commands: true)
            session.micState = .listening
            session.statusLine = "Listening"
            liveSession = session
            liveListener?.setMuted(false)
            startNextQueuedInstruction()
        case .pausedForSpeechOutput:
            // Muting while a reply is spoken silences both.
            stopLiveSpokenOutput()
            if liveSession?.micState == .listening { toggleLiveMute() }
        case .pausedForHandOver:
            // Preserve explicit manual mute request across the remainder of the handover;
            // NEVER unmute while any handover is still suspended.
            liveWasMutedBeforeHandOver = true
            liveEventGate.invalidateAll(accepting: false)
            invalidateLiveAudioQueue()
            liveListener?.setMuted(true)
        default:
            break
        }
    }

    /// Stops ONLY the Live teammate's active task, queued voice commands, queued local launch, and
    /// spoken output while keeping Live listening for fresh commands. Does NOT interrupt other
    /// teammates or an ordinary chat run that Live does not own.
    public func stopLiveTask(reason: String = "Stopped task") {
        // Cancel active spoken response first: it gives the microphone back on `liveSession`, so a
        // copy taken before would leave Live deaf.
        stopLiveSpokenOutput()
        guard var session = liveSession else { return }
        let agentID = session.agentID

        // Invalidate any pre-stop listener voice events still waiting to hop onto MainActor,
        // without turning off listening for new utterances spoken after Stop.
        liveEventGate.bumpCommandEpoch()

        // Cancel native audio immediately too so two voices never overlap.
        liveAudioOutputPlayer.stopImmediately()
        interruptDrive(reason: .emergencyStop)
        if session.armedAction != nil {
            liveArmedExpiryTask?.cancel()
            liveArmedExpiryTask = nil
            session.armedAction = nil
        }

        // Cancel any queued or in-flight local app/URL launch immediately.
        cancelPendingLiveLocalAction()

        // Cancel realtime response if connected.
        if let transport = liveRealtimeTransport {
            Task { await transport.cancelActiveResponse() }
        }

        // Cancel active work ONLY when Live owns the active run (never disturb ordinary chat).
        let ownsRun = liveOwnsActiveRun(for: agentID)
        liveWorkTask?.cancel()
        liveWorkTask = nil
        liveOwnedRunID = nil
        liveActiveDesktopGeneration = nil
        if ownsRun {
            cancelTeammateWorkScoped(agentID: agentID, reason: reason)
        } else if runs[agentID] == nil {
            endDesktopSession(for: agentID, clearMode: true, dismissOverlay: true)
        }

        session.activeTaskID = nil
        session.activeTaskUtterance = nil
        session.queuedInstructions = []
        session.ambiguousAppCandidates = []
        session.partialTranscript = ""
        session.lastStopReason = reason
        session.workState = .interrupted(summary: reason)
        session.statusLine = session.micState == .listening ? "\(reason) · Listening" : reason
        liveSession = session
    }

    /// Ends the Live session completely, immediately releasing microphone taps, recognition tasks,
    /// queued local actions, queued audio chunks, realtime connections, spoken audio, and any
    /// Live-owned in-flight task. Preserves any ordinary chat run that Live does not own.
    /// Never restarts automatically.
    public func stopLive(reason: String? = "Live closed", keepControlVisible: Bool = false) {
        let previous = liveSession
        let ownedRun = previous.map { liveOwnsActiveRun(for: $0.agentID) } ?? false
        liveGeneration &+= 1

        teardownLiveIO(sessionID: previous?.id)

        liveWorkTask?.cancel()
        liveWorkTask = nil
        liveOwnedRunID = nil
        liveActiveDesktopGeneration = nil
        liveSeenRealtimeToolCallIDs.removeAll()
        liveWasMutedBeforeHandOver = false
        stopLiveSpokenOutput()

        if let prev = previous {
            if ownedRun {
                cancelTeammateWorkScoped(agentID: prev.agentID, reason: reason ?? "Live closed")
            } else if runs[prev.agentID] == nil {
                endDesktopSession(for: prev.agentID, clearMode: true, dismissOverlay: true)
            }
        }

        liveLevel = 0
        liveSession = nil
        liveSegmenter = LiveSpeechSegmenter()
        if !keepControlVisible {
            liveControlVisible = false
        }
    }

    /// Called immediately when the user turns off Other apps (`setComputerUse(false)`):
    /// stops any Live session that depended on desktop modes, local app/URL launching, or
    /// session safe-desktop grants so Guide is NEVER silently downgraded to write-capable Chat
    /// and local app/URL launches stop immediately.
    func handleComputerUseDisabled() {
        guard let session = liveSession else { return }
        if session.desktopMode != nil
            || session.permissions.allowLocalAppLaunch
            || session.permissions.allowLocalURLOpen
            || session.permissions.allowSessionSafeDesktop
            || session.permissions.allowFullLiveDrive {
            stopLive(reason: "Other apps was turned off")
        }
    }

    /// Cancels any queued or in-flight local app/URL launch immediately.
    private func cancelPendingLiveLocalAction() {
        liveLocalActionID = nil
        liveLocalActionTask?.cancel()
        liveLocalActionTask = nil
    }

    /// True ONLY when the teammate's currently active run was started by the active Live session.
    private func liveOwnsActiveRun(for agentID: UUID) -> Bool {
        guard let owned = liveOwnedRunID else { return false }
        return activeRunIDs[agentID] == owned
    }

    /// Privacy invariant: if the Live control UI disappears/closes, stop listening immediately.
    public func setLiveControlVisible(_ visible: Bool) {
        liveControlVisible = visible
        if !visible, liveSession != nil {
            stopLive(reason: "Live control hidden")
        }
    }

    /// Privacy invariant: Mac sleep, screen lock, or quit immediately terminates Live and releases mic.
    /// Never restarts on wake or unlock.
    public func handleSystemSleepOrLock(reason: String) {
        if liveSession != nil {
            stopLive(reason: reason)
        }
        if call != nil {
            endCall()
        }
        cancelPushToTalk()
    }

    /// Pauses Live microphone capture while any handover or secret entry is active (ADR 0025, 0060).
    /// Immediately invalidates queued audio/command callbacks from origin, cancels queued local
    /// launches, disconnects remote Realtime audio, and expires ALL sensitive per-session
    /// permissions (`allowSessionSafeDesktop`, `allowLocalAppLaunch`, `allowLocalURLOpen`,
    /// `allowRemoteRealtimeAudio`, `allowLiveVisionFrames`) so re-authorization is required after
    /// handover. Safe under nested/concurrent handovers across multiple teammates.
    func pauseLiveForHandOver() {
        guard var session = liveSession else { return }
        liveEventGate.invalidateAll(accepting: false)
        invalidateLiveAudioQueue()
        liveListener?.setMuted(true)
        cancelPendingLiveLocalAction()
        teardownFullLiveSubsystems()
        liveRealtimeTask?.cancel()
        liveRealtimeTask = nil
        liveRealtimeTransport?.disconnect()
        liveRealtimeTransport = nil
        liveLevel = 0
        Self.revokeAllSensitivePermissions(on: &session)
        switch session.micState {
        case .listening, .starting, .pausedForSpeechOutput:
            liveWasMutedBeforeHandOver = false
            session.micState = .pausedForHandOver
            session.partialTranscript = ""
            session.statusLine = "Paused during handover"
        case .muted:
            liveWasMutedBeforeHandOver = true
            session.micState = .pausedForHandOver
            session.partialTranscript = ""
            session.statusLine = "Paused during handover"
        case .pausedForHandOver:
            // Already paused by an earlier concurrent handover: preserve liveWasMutedBeforeHandOver.
            session.partialTranscript = ""
            session.statusLine = "Paused during handover"
        case .off, .permissionDenied, .error:
            break
        }
        liveSession = session
    }

    /// Resumes local Live listening ONLY after ALL active handovers across the entire crew have
    /// ended, unless Live was closed or the user manually muted the microphone. Sensitive
    /// permissions expired on handover remain off until explicitly re-authorized in a new session.
    func resumeLiveAfterHandOver() {
        guard !desktopCoordinator.controller.isHandOverSuspended else { return }
        guard var session = liveSession else { return }
        guard session.micState == .pausedForHandOver else { return }
        if liveWasMutedBeforeHandOver {
            liveEventGate.invalidateAll(accepting: false)
            session.micState = .muted
            session.statusLine = "Muted"
            liveListener?.setMuted(true)
        } else {
            liveEventGate.setAccepting(audio: true, commands: true)
            session.micState = .listening
            session.statusLine = "Listening"
            liveListener?.setMuted(false)
        }
        liveSession = session
        startNextQueuedInstruction()
    }

    // MARK: Incoming continuous audio & utterance handling

    /// Processes an event injected directly (e.g. `submitLiveUtterance` or unit tests).
    /// Stamps synchronously against `liveEventGate` and delegates to the origin-stamped handler.
    public func handleLiveAudioEvent(_ event: LiveAudioEvent, sessionID: UUID, generation: UInt64) {
        guard let stamp = liveEventGate.stampAtOrigin(sessionID: sessionID, sessionGeneration: generation, for: event) else {
            return
        }
        handleLiveAudioEvent(event, stamp: stamp)
    }

    /// Processes an event stamped synchronously at callback origin before hopping to `MainActor`.
    /// Rejects any callback whose session, generation, audioEpoch, or commandEpoch was invalidated
    /// by mute, handover, stopTask, error, or close — even if Live resumed before this hop ran.
    private func handleLiveAudioEvent(_ event: LiveAudioEvent, stamp: LiveEventGate.Stamp) {
        let sessionID = stamp.sessionID
        let generation = stamp.sessionGeneration
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              liveControlVisible,
              var session = liveSession else {
            return
        }

        switch event {
        case let .level(value):
            guard liveEventGate.isValidCommand(stamp),
                  session.micState == .listening,
                  !desktopCoordinator.controller.isHandOverSuspended else {
                liveLevel = 0
                return
            }
            liveLevel = value

        case let .pcm16Audio(pcmData, sampleRate):
            // Queue raw PCM16 ONLY if origin stamp is still valid and Live mic is actively
            // listening, not in handover, and remote Realtime audio is opted in and connected.
            guard liveEventGate.isValidAudio(stamp),
                  session.micState == .listening,
                  !desktopCoordinator.controller.isHandOverSuspended,
                  !session.requiresDriveResume,
                  session.permissions.allowRemoteRealtimeAudio,
                  let transport = liveRealtimeTransport,
                  transport.isConnected else { return }
            enqueueLivePCM16Audio(pcmData, sampleRate: sampleRate, stamp: stamp)

        case let .triggerDetected(detection):
            guard liveEventGate.isValidCommand(stamp),
                  session.micState == .listening,
                  !desktopCoordinator.controller.isHandOverSuspended else { return }
            handleLiveTriggerDetection(detection, sessionID: sessionID, generation: generation)

        case let .partial(segmentID, text, nowNanos):
            guard liveEventGate.isValidCommand(stamp),
                  session.micState == .listening,
                  !desktopCoordinator.controller.isHandOverSuspended else { return }
            if let spoken = liveSpokenOutputText, LiveSpeechSegmenter.isSelfEcho(text, spokenOutput: spoken) {
                return
            }
            if liveUtteranceStart?.segmentID != segmentID { liveUtteranceStart = (segmentID, nowNanos) }
            session.partialTranscript = text
            liveSession = session

            // Partials may trigger ONLY safe immediate local interrupts (`para`/`cierra live`),
            // NEVER irreversible actions or local app launches.
            switch LiveCommandParser.parsePartial(text) {
            case .closeLive:
                let decisionNanos = liveMonotonicNanos()
                let totalMs = LiveLatencyTracker.millis(from: nowNanos, to: decisionNanos)
                liveLatencyTracker.record(LiveLatencySample(
                    kind: .localClose,
                    source: liveLatencySource,
                    coldStart: false,
                    decisionMs: totalMs,
                    totalMs: totalMs,
                    succeeded: true
                ))
                _ = liveSegmenter.shouldAcceptFinal(segmentID: segmentID)
                stopLive(reason: "Closed by voice")
            case .stopTask:
                guard session.workState.isBusy || liveSpeechTask != nil else { return }
                let decisionNanos = liveMonotonicNanos()
                let totalMs = LiveLatencyTracker.millis(from: nowNanos, to: decisionNanos)
                liveLatencyTracker.record(LiveLatencySample(
                    kind: .localInterrupt,
                    source: liveLatencySource,
                    coldStart: false,
                    decisionMs: totalMs,
                    totalMs: totalMs,
                    succeeded: true
                ))
                _ = liveSegmenter.shouldAcceptFinal(segmentID: segmentID)
                stopLiveTask(reason: "Stopped by voice")
            case .none:
                break
            }

        case let .final(segmentID, text, speechEndNanos, transcribedNanos):
            guard liveEventGate.isValidCommand(stamp),
                  session.micState == .listening,
                  !desktopCoordinator.controller.isHandOverSuspended else { return }
            if let spoken = liveSpokenOutputText, LiveSpeechSegmenter.isSelfEcho(text, spokenOutput: spoken) {
                return
            }
            // Per-segment deduplication: ignores duplicate callbacks for the same segmentID, while
            // accepting deliberate identical consecutive commands with distinct segmentIDs.
            guard liveSegmenter.shouldAcceptFinal(segmentID: segmentID) else { return }
            session.partialTranscript = ""
            liveSession = session
            let began = liveUtteranceStart?.segmentID == segmentID ? liveUtteranceStart?.nanos : nil
            handleFinalizedLiveUtterance(
                text,
                beganAfterPause: (began ?? speechEndNanos) > liveDrivePausedAtNanos,
                sessionID: sessionID,
                generation: generation,
                speechEndNanos: speechEndNanos,
                transcribedNanos: transcribedNanos
            )

        case let .interrupted(reason), let .error(reason):
            guard liveEventGate.isValidSession(stamp) else { return }
            teardownLiveIO(sessionID: sessionID)
            session = liveSession ?? session
            session.micState = .error(reason)
            session.partialTranscript = ""
            session.statusLine = reason
            liveSession = session

        case let .permissionDenied(reason):
            guard liveEventGate.isValidSession(stamp) else { return }
            teardownLiveIO(sessionID: sessionID)
            session = liveSession ?? session
            session.micState = .permissionDenied(reason)
            session.partialTranscript = ""
            session.statusLine = reason
            liveSession = session
        }
    }

    /// Direct test/UI helper for injecting a finalized utterance into an active Live session.
    public func submitLiveUtterance(
        _ text: String,
        segmentID: UInt64? = nil,
        speechEndNanos: UInt64? = nil,
        transcribedNanos: UInt64? = nil
    ) {
        guard let session = liveSession else { return }
        let now = liveMonotonicNanos()
        let seg = segmentID ?? {
            let next = liveSegmenter.lastCommittedSegmentID + 1
            return next
        }()
        handleLiveAudioEvent(
            .final(
                segmentID: seg,
                text: text,
                speechEndNanos: speechEndNanos ?? now,
                transcribedNanos: transcribedNanos ?? now
            ),
            sessionID: session.id,
            generation: session.generation
        )
    }

    /// Hybrid text steering directly from the floating Live capsule (works alongside voice and
    /// even while the microphone is muted). Uses the same local command parser and teammate
    /// dispatch as spoken turns, and NEVER approves a pending approval card.
    @discardableResult
    public func submitLiveTextInstruction(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let session = liveSession,
              liveControlVisible,
              !desktopCoordinator.controller.isHandOverSuspended else { return false }
        // Refuse during fatal/off/handover states; allow while listening, starting, muted, or speaking.
        switch session.micState {
        case .off, .pausedForHandOver:
            return false
        case .starting, .listening, .muted, .pausedForSpeechOutput, .permissionDenied, .error:
            break
        }
        let now = liveMonotonicNanos()
        liveSession?.partialTranscript = ""
        liveSession?.lastStopReason = nil
        return handleFinalizedLiveUtterance(
            trimmed,
            beganAfterPause: true,
            sessionID: session.id,
            generation: session.generation,
            speechEndNanos: now,
            transcribedNanos: now
        )
    }

    /// Reorder only the queue the person saw. A completion may already have advanced it.
    public func prioritizeLiveInstruction(at index: Int, in snapshot: LiveSession) {
        guard var session = liveSession, session.id == snapshot.id,
              session.queuedInstructions == snapshot.queuedInstructions,
              index > 0, session.queuedInstructions.indices.contains(index) else { return }
        let item = session.queuedInstructions.remove(at: index)
        session.queuedInstructions.insert(item, at: 0)
        liveSession = session
    }

    /// Removes one pending queued instruction from the active Live session.
    public func removeQueuedLiveInstruction(at index: Int, in snapshot: LiveSession? = nil) {
        guard var session = liveSession,
              snapshot == nil || (snapshot?.id == session.id && snapshot?.queuedInstructions == session.queuedInstructions),
              session.queuedInstructions.indices.contains(index) else { return }
        session.queuedInstructions.remove(at: index)
        liveSession = session
    }

    /// Clears all pending queued instructions from the active Live session without stopping active work.
    public func clearQueuedLiveInstructions() {
        guard var session = liveSession, !session.queuedInstructions.isEmpty else { return }
        session.queuedInstructions.removeAll()
        liveSession = session
    }

    /// Toggles explicit Drive pause/resume right from the Live capsule without ending the Live session.
    public func toggleLiveDrivePause() {
        guard let session = liveSession,
              session.permissions.allowFullLiveDrive else { return }
        if session.drivePausedByKillSwitch {
            resumeFullLiveDriveAfterKillSwitch()
        } else {
            invalidateLiveAudioQueue()
            liveSession?.requiresDriveResume = true
            triggerDriveKillSwitch(reason: .humanPointerInput, notice: "Drive paused from capsule.")
        }
    }

    // MARK: Command dispatch (instant local lane vs teammate model lane)

    @discardableResult
    private func handleFinalizedLiveUtterance(
        _ text: String,
        beganAfterPause: Bool,
        sessionID: UUID,
        generation: UInt64,
        speechEndNanos: UInt64,
        transcribedNanos: UInt64
    ) -> Bool {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              var session = liveSession else { return false }

        let decisionStart = liveMonotonicNanos()
        let parsed = LiveCommandParser.parseFinal(text, hasActiveTask: session.workState.isBusy)
        let decisionEnd = liveMonotonicNanos()
        let endpointingMs = LiveLatencyTracker.millis(from: speechEndNanos, to: transcribedNanos)
        let decisionMs = LiveLatencyTracker.millis(from: decisionStart, to: decisionEnd)

        if session.requiresDriveResume {
            switch parsed {
            case .closeLive, .stopTask, .muteMic, .ignored: break
            case .openOrFocusApp, .openURL, .teammateInstruction:
                return false
            }
        }
        switch parsed {
        case .ignored:
            return false

        case .closeLive:
            let totalMs = LiveLatencyTracker.millis(from: speechEndNanos, to: decisionEnd)
            liveLatencyTracker.record(LiveLatencySample(
                kind: .localClose,
                source: liveLatencySource,
                coldStart: false,
                endpointingMs: endpointingMs,
                decisionMs: decisionMs,
                totalMs: totalMs,
                succeeded: true
            ))
            stopLive(reason: "Closed by voice")

        case .stopTask:
            let totalMs = LiveLatencyTracker.millis(from: speechEndNanos, to: decisionEnd)
            liveLatencyTracker.record(LiveLatencySample(
                kind: .localInterrupt,
                source: liveLatencySource,
                coldStart: false,
                endpointingMs: endpointingMs,
                decisionMs: decisionMs,
                totalMs: totalMs,
                succeeded: true
            ))
            stopLiveTask(reason: "Stopped by voice")

        case .muteMic:
            if liveSession?.micState == .listening {
                if let transport = liveRealtimeTransport {
                    Task { await transport.cancelActiveResponse() }
                }
                toggleLiveMute()
            }

        case let .openOrFocusApp(query, isSwitch):
            if let transport = liveRealtimeTransport {
                Task { await transport.cancelActiveResponse() }
            }
            runLocalAppLaunch(
                query: query,
                isSwitch: isSwitch,
                utterance: text,
                sessionID: sessionID,
                generation: generation,
                speechEndNanos: speechEndNanos,
                endpointingMs: endpointingMs,
                decisionMs: decisionMs
            )

        case let .openURL(urlString, browserQuery):
            if let transport = liveRealtimeTransport {
                Task { await transport.cancelActiveResponse() }
            }
            runLocalURLOpen(
                urlString: urlString,
                browserQuery: browserQuery,
                utterance: text,
                sessionID: sessionID,
                generation: generation,
                speechEndNanos: speechEndNanos,
                endpointingMs: endpointingMs,
                decisionMs: decisionMs
            )

        case let .teammateInstruction(instruction, isCorrection):
            // Asking for something new after taking control gives it back. The end of a sentence
            // that began before does not.
            if session.drivePausedByKillSwitch, beganAfterPause {
                resumeFullLiveDriveAfterKillSwitch()
                session = liveSession ?? session
            }
            // If Live previously asked the person to disambiguate between app candidates and they
            // named one of those candidates directly, resolve it locally if permitted.
            if !session.ambiguousAppCandidates.isEmpty {
                let norm = LiveCommandParser.normalize(instruction)
                if let picked = session.ambiguousAppCandidates.first(where: {
                    LiveCommandParser.normalize($0) == norm
                }) {
                    runLocalAppLaunch(
                        query: picked,
                        isSwitch: false,
                        utterance: instruction,
                        sessionID: sessionID,
                        generation: generation,
                        speechEndNanos: speechEndNanos,
                        endpointingMs: endpointingMs,
                        decisionMs: decisionMs
                    )
                    return true
                }
            }
            // Instant ~1 ms local micro-commands (scroll, repeat scroll, next/new tab, zoom,
            // click, shortcut, direct typing) when Full Live / Drive is actively authorized.
            if session.isFullLiveDriveActive,
               let instant = LiveInstantDriveCommand.parse(instruction, lastScroll: liveLastInstantScroll, now: clock()) {
                if let transport = liveRealtimeTransport {
                    Task { await transport.cancelActiveResponse() }
                }
                runInstantFullLiveCommand(instant, utterance: instruction, sessionID: sessionID, generation: generation)
                return true
            }
            return dispatchLiveTeammateInstruction(
                instruction,
                isCorrection: isCorrection,
                sessionID: sessionID,
                generation: generation,
                speechEndNanos: speechEndNanos
            )
        }
        return true
    }

    /// Opens an explicit public `https://` website in a verified local browser via `NSWorkspace`
    /// with ZERO LLM round-trips when `permissions.allowLocalURLOpen` is explicitly enabled.
    private func runLocalURLOpen(
        urlString: String,
        browserQuery: String?,
        utterance: String,
        sessionID: UUID,
        generation: UInt64,
        speechEndNanos: UInt64,
        endpointingMs: Double,
        decisionMs: Double
    ) {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              var session = liveSession else { return }

        guard rest.computerUse else {
            stopLive(reason: "Other apps was turned off")
            return
        }

        guard let sanitized = LiveCommandParser.sanitizePublicHTTPSURL(urlString),
              let url = URL(string: sanitized),
              let host = url.host else {
            session.workState = .failed("Only public https:// websites can be opened locally.")
            session.statusLine = "Only public https:// websites can be opened locally."
            liveSession = session
            return
        }

        guard session.permissions.allowLocalURLOpen else {
            session.workState = .failed("Local website opening is disabled for this Live session.")
            session.statusLine = "Enable local https:// website opening in Live to open \(host)."
            liveSession = session
            liveLatencyTracker.record(LiveLatencySample(
                kind: .localOpenURL,
                source: liveLatencySource,
                coldStart: false,
                endpointingMs: endpointingMs,
                decisionMs: decisionMs,
                totalMs: LiveLatencyTracker.millis(from: speechEndNanos, to: liveMonotonicNanos()),
                succeeded: false,
                errorKind: "notAuthorized"
            ))
            return
        }

        cancelPendingLiveLocalAction()
        let actionID = UUID()
        liveLocalActionID = actionID

        session.workState = .launchingApp(host)
        session.statusLine = "Opening \(host)…"
        session.ambiguousAppCandidates = []
        session.localActionCount += 1
        liveSession = session

        let launcher = liveAppLauncher
        liveLocalActionTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled,
                  let self,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  self.liveLocalActionID == actionID,
                  self.rest.computerUse else { return }
            let outcome = await launcher.openURL(url, browserQuery: browserQuery, confirmTimeout: 2.0)
            guard !Task.isCancelled,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  self.liveLocalActionID == actionID,
                  var current = self.liveSession else { return }
            self.liveLocalActionID = nil
            self.liveLocalActionTask = nil

            let totalMs = LiveLatencyTracker.millis(from: speechEndNanos, to: self.liveMonotonicNanos())
            switch outcome {
            case let .opened(app, coldStart, confirmed, dispatchMs, confirmMs):
                current.activeAppName = app.displayName
                current.workState = .idle
                current.statusLine = confirmed
                    ? "Opened \(host) in \(app.displayName)"
                    : "Sent \(host) to \(app.displayName)"
                current.recordContext(LiveContextTurn(
                    utterance: utterance,
                    outcome: current.statusLine,
                    appName: app.displayName
                ))
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: .localOpenURL,
                    source: self.liveLatencySource,
                    coldStart: coldStart,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    dispatchMs: dispatchMs,
                    confirmationMs: confirmMs,
                    totalMs: totalMs,
                    succeeded: true
                ))
                if current.permissions.allowSpokenOutput {
                    self.speakLiveReply("Opened \(host) in \(app.displayName).", sessionID: sessionID, generation: generation)
                }

            case let .ambiguous(q, candidates):
                let names = candidates.prefix(4).map(\.displayName)
                current.ambiguousAppCandidates = names
                current.workState = .idle
                current.statusLine = "Which browser for “\(q)”? \(names.joined(separator: ", "))"
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: .localOpenURL,
                    source: self.liveLatencySource,
                    coldStart: false,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    totalMs: totalMs,
                    succeeded: false,
                    errorKind: "ambiguousBrowser"
                ))

            case let .notFound(q):
                current.workState = .failed("Browser “\(q)” is not installed.")
                current.statusLine = "Could not find installed browser “\(q)”."
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: .localOpenURL,
                    source: self.liveLatencySource,
                    coldStart: false,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    totalMs: totalMs,
                    succeeded: false,
                    errorKind: "browserNotFound"
                ))

            case let .notAuthorized(reason), let .failed(reason):
                current.workState = .failed(reason)
                current.statusLine = reason
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: .localOpenURL,
                    source: self.liveLatencySource,
                    coldStart: false,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    totalMs: totalMs,
                    succeeded: false,
                    errorKind: "urlOpenFailed"
                ))
            }
        }
    }

    /// Executes a verified local `NSWorkspace` open/focus/switch with ZERO network or LLM calls.
    private func runLocalAppLaunch(
        query: String,
        isSwitch: Bool,
        utterance: String,
        sessionID: UUID,
        generation: UInt64,
        speechEndNanos: UInt64,
        endpointingMs: Double,
        decisionMs: Double
    ) {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              var session = liveSession else { return }

        guard rest.computerUse else {
            stopLive(reason: "Other apps was turned off")
            return
        }

        guard session.permissions.allowLocalAppLaunch else {
            session.workState = .failed("Local app opening is disabled for this Live session.")
            session.statusLine = "Enable local app switching in Live to open \(query)."
            liveSession = session
            let now = liveMonotonicNanos()
            liveLatencyTracker.record(LiveLatencySample(
                kind: isSwitch ? .localSwitchApp : .localOpenApp,
                source: liveLatencySource,
                coldStart: false,
                endpointingMs: endpointingMs,
                decisionMs: decisionMs,
                totalMs: LiveLatencyTracker.millis(from: speechEndNanos, to: now),
                succeeded: false,
                errorKind: "notAuthorized"
            ))
            return
        }

        cancelPendingLiveLocalAction()
        let actionID = UUID()
        liveLocalActionID = actionID

        session.ambiguousAppCandidates = []
        session.workState = .launchingApp(query)
        session.statusLine = "Opening \(query)…"
        liveSession = session

        let launcher = liveAppLauncher
        liveLocalActionTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled,
                  let self,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  self.liveLocalActionID == actionID,
                  self.rest.computerUse else { return }
            let outcome = await launcher.openOrFocus(query: query)
            guard !Task.isCancelled,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  self.liveLocalActionID == actionID,
                  var current = self.liveSession else { return }
            self.liveLocalActionID = nil
            self.liveLocalActionTask = nil
            let endNanos = self.liveMonotonicNanos()
            let totalMs = LiveLatencyTracker.millis(from: speechEndNanos, to: endNanos)

            switch outcome {
            case let .opened(app, coldStart, confirmed, dispatchMs, confirmMs):
                current.activeAppName = app.displayName
                current.localActionCount += 1
                current.workState = .idle
                current.statusLine = confirmed ? "Opened \(app.displayName)" : "Launched \(app.displayName) (focus unconfirmed)"
                current.recordContext(LiveContextTurn(
                    utterance: utterance,
                    outcome: current.statusLine,
                    appName: app.displayName
                ))
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: isSwitch ? .localSwitchApp : .localOpenApp,
                    source: self.liveLatencySource,
                    coldStart: coldStart,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    dispatchMs: dispatchMs,
                    confirmationMs: confirmMs,
                    totalMs: totalMs,
                    succeeded: confirmed,
                    errorKind: confirmed ? nil : "frontmostUnconfirmed"
                ))
                if current.permissions.allowSpokenOutput {
                    self.speakLiveReply(current.statusLine, sessionID: sessionID, generation: generation)
                }

            case let .ambiguous(_, candidates):
                let names = candidates.map(\.displayName)
                current.ambiguousAppCandidates = names
                current.workState = .idle
                current.statusLine = "Which app did you mean: \(names.prefix(3).joined(separator: ", "))?"
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: isSwitch ? .localSwitchApp : .localOpenApp,
                    source: self.liveLatencySource,
                    coldStart: false,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    totalMs: totalMs,
                    succeeded: false,
                    errorKind: "ambiguous"
                ))

            case .notFound:
                current.workState = .failed("App not installed: \(query)")
                current.statusLine = "No installed app matched “\(query)”."
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: isSwitch ? .localSwitchApp : .localOpenApp,
                    source: self.liveLatencySource,
                    coldStart: false,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    totalMs: totalMs,
                    succeeded: false,
                    errorKind: "notFound"
                ))

            case let .notAuthorized(reason):
                current.workState = .failed(reason)
                current.statusLine = reason
                self.liveSession = current

            case let .failed(reason):
                current.workState = .failed(reason)
                current.statusLine = reason
                self.liveSession = current
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: isSwitch ? .localSwitchApp : .localOpenApp,
                    source: self.liveLatencySource,
                    coldStart: false,
                    endpointingMs: endpointingMs,
                    decisionMs: decisionMs,
                    totalMs: totalMs,
                    succeeded: false,
                    errorKind: "launchFailed"
                ))
            }
        }
    }

    /// Routes complex instructions and mid-task voice corrections through `AppModel`'s real answer
    /// loop, `DesktopCoordinator`, and `DesktopSessionController` using the LIVE frontmost app.
    /// Never interprets spoken text as an approval for a pending card.
    @discardableResult
    private func dispatchLiveTeammateInstruction(
        _ instruction: String,
        isCorrection: Bool,
        sessionID: UUID,
        generation: UInt64,
        speechEndNanos: UInt64
    ) -> Bool {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              var session = liveSession else { return false }

        // Defense-in-depth: NEVER silently downgrade a desktop mode (e.g. read-only Guide) to
        // write-capable Chat (`mode == nil`) if Other apps was turned off.
        if session.desktopMode != nil && !rest.computerUse {
            stopLive(reason: "Other apps was turned off")
            return false
        }

        guard session.modelTurnCount < session.budgets.maxModelTurnsPerSession else {
            session.workState = .failed("Live turn limit reached (\(session.budgets.maxModelTurnsPerSession)).")
            session.statusLine = "Live turn limit reached. Close and start a new session to continue."
            liveSession = session
            return false
        }

        let agentID = session.agentID

        // Never interpret spoken confirmations ("sí", "acepta", "allow", "yes") as approving a
        // pending card, and do not silently cancel or replace the pending card with them.
        if isWaitingForApproval(agentID), LiveCommandParser.isSpokenApprovalAttempt(instruction) {
            session.statusLine = "Spoken text cannot approve actions — click Allow or Deny"
            liveSession = session
            return false
        }

        // Never cancel, replace, or steer into an ordinary chat run that Live does not own!
        let ownsCurrentRun = liveOwnsActiveRun(for: agentID)
        if runs[agentID] != nil, !ownsCurrentRun {
            session.statusLine = "Busy with chat — wait for the current reply to finish"
            liveSession = session
            return false
        }

        // A new request while the teammate works waits its turn; only a correction replaces the work.
        if !isCorrection, ownsCurrentRun || session.activeTaskID != nil {
            guard session.queuedInstructions.count < session.budgets.maxQueuedInstructions else {
                return false
            }
            session.queuedInstructions.append(instruction)
            liveSession = session
            return true
        }

        cancelPendingLiveLocalAction()

        // If a Live-owned task is already running (or awaiting approval), invalidate the previous
        // Live plan BEFORE starting the updated instruction — preserving concise bounded context.
        var supersededPrior: String?
        let previousRun = ownsCurrentRun ? runs[agentID] : nil
        if session.workState.isBusy || ownsCurrentRun || (previousRun != nil && isWaitingForApproval(agentID)) {
            supersededPrior = session.activeTaskUtterance
            stopLiveSpokenOutput()
            if let transport = liveRealtimeTransport {
                Task { await transport.cancelActiveResponse() }
            }
            liveWorkTask?.cancel()
            liveWorkTask = nil
            liveOwnedRunID = nil
            liveActiveDesktopGeneration = nil
            if ownsCurrentRun {
                cancelTeammateWorkScoped(agentID: agentID, reason: "Replaced by newer Live instruction")
            } else if runs[agentID] == nil {
                endDesktopSession(for: agentID, clearMode: true, dismissOverlay: true)
            }
            if let prior = supersededPrior {
                session.recordContext(LiveContextTurn(
                    utterance: prior,
                    outcome: "Interrupted by newer voice instruction",
                    appName: session.activeAppName,
                    wasSuperseded: true
                ))
            }
        }

        // Always read the LIVE frontmost app right now (NEVER reuse Quick Ask's initial app,
        // and never treat Muster itself as a target external Mac app).
        let rawFrontApp = liveAppLauncher.frontmostApp()
        let liveFrontApp: DesktopAppInstance? = {
            guard let app = rawFrontApp else { return nil }
            if let ownID = Bundle.main.bundleIdentifier,
               app.bundleID?.caseInsensitiveCompare(ownID) == .orderedSame {
                return nil
            }
            if app.appName.caseInsensitiveCompare("Muster") == .orderedSame {
                return nil
            }
            return app
        }()
        if let liveFrontApp {
            session.activeAppName = liveFrontApp.appName
        }

        let taskID = UUID()
        session.activeTaskID = taskID
        session.activeTaskUtterance = instruction
        session.ambiguousAppCandidates = []
        session.modelTurnCount += 1
        session.workState = .working(summary: isCorrection ? "Updating: \(instruction)" : instruction)
        session.statusLine = isCorrection ? "Updated: \(instruction)" : "Working: \(instruction)"
        liveSession = session

        let hiddenLiveContext = buildLiveContextNote(
            supersededPrior: supersededPrior,
            context: session.contextWindow,
            liveApp: liveFrontApp
        )

        let targetMode = session.desktopMode

        // Observe completion, approval waits, first-effect latency, and optional single-stream voice reply.
        liveWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Wait for any cancelled prior run to finish its `finish(agentID)` cleanup before
            // starting the replacement run so `send(...)` never routes the new instruction into
            // the dying task's `steering` buffer.
            if let previousRun {
                await previousRun.value
            }
            guard !Task.isCancelled,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  self.liveSession?.activeTaskID == taskID else { return }

            if targetMode != nil && !self.rest.computerUse {
                self.stopLive(reason: "Other apps was turned off")
                return
            }

            // Re-check run ownership right before dispatching: never mix into or disturb an
            // ordinary chat run that started while waiting for a prior Live run to settle.
            if self.runs[agentID] != nil {
                if var current = self.liveSession, current.activeTaskID == taskID {
                    current.activeTaskID = nil
                    current.activeTaskUtterance = nil
                    current.workState = .idle
                    current.statusLine = "Busy with chat — wait for the current reply to finish"
                    self.liveSession = current
                }
                return
            }

            let askedMessageCount = self.conversations.conversation(for: agentID).messages.count

            // Dispatch through the real `AppModel` entry point (never `resolveApproval`!).
            // Keep the visible user bubble clean; pass Live context in hidden `ChatMessage.context`.
            if let mode = targetMode {
                self.submitDesktopRequest(
                    instruction,
                    to: agentID,
                    intendedApp: liveFrontApp,
                    mode: mode,
                    spoken: true,
                    extraContext: hiddenLiveContext
                )
            } else {
                self.send(
                    instruction,
                    to: agentID,
                    references: [],
                    replyingTo: nil,
                    spoken: true,
                    extraContext: hiddenLiveContext
                )
            }
            // Bind this exact runID and desktopGeneration to the active Live turn so ordinary
            // chat runs can NEVER inherit Live session privileges or be cancelled by idle Live close.
            self.liveOwnedRunID = self.activeRunIDs[agentID]
            self.liveActiveDesktopGeneration = self.desktopGenerations[agentID, default: 0]

            var recordedFirstEffect = false

            // Monitor approval cards & completion while the teammate runs.
            let watcher = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self,
                          self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                          var current = self.liveSession,
                          current.activeTaskID == taskID else { return }
                    if let pending = self.pendingApproval(of: agentID) {
                        let summary = pending.activity.desktopConsent?.attentionSummary ?? pending.activity.subject
                        if !recordedFirstEffect {
                            recordedFirstEffect = true
                            self.liveLatencyTracker.record(LiveLatencySample(
                                kind: .remoteFirstEffect,
                                source: self.liveLatencySource,
                                coldStart: false,
                                totalMs: LiveLatencyTracker.millis(from: speechEndNanos, to: self.liveMonotonicNanos()),
                                succeeded: true
                            ))
                        }
                        if case .waitingApproval(summary) = current.workState {
                            // already shown
                        } else {
                            current.workState = .waitingApproval(summary: summary)
                            current.statusLine = "Needs approval: \(summary)"
                            self.liveSession = current
                        }
                    } else if case .waitingApproval = current.workState {
                        current.workState = .working(summary: instruction)
                        current.statusLine = "Working: \(instruction)"
                        self.liveSession = current
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
            defer { watcher.cancel() }

            await self.waitForReply(agentID)
            guard !Task.isCancelled,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  var current = self.liveSession,
                  current.activeTaskID == taskID else { return }

            if !recordedFirstEffect {
                self.liveLatencyTracker.record(LiveLatencySample(
                    kind: .remoteFirstEffect,
                    source: self.liveLatencySource,
                    coldStart: false,
                    totalMs: LiveLatencyTracker.millis(from: speechEndNanos, to: self.liveMonotonicNanos()),
                    succeeded: true
                ))
            }

            let newMessages = self.conversations.conversation(for: agentID).messages.dropFirst(askedMessageCount)
            let errorReply = newMessages.last(where: { $0.role == .assistant && $0.isError })?.content
            let textReply = newMessages
                .filter { $0.role == .assistant && !$0.isError && $0.activity == nil }
                .map(\.content)
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            current.activeTaskID = nil
            current.activeTaskUtterance = nil
            self.liveOwnedRunID = nil
            self.liveActiveDesktopGeneration = nil
            if let err = errorReply, !err.isEmpty {
                current.workState = .failed(err)
                current.statusLine = err
                current.recordContext(LiveContextTurn(utterance: instruction, outcome: "Error: \(err)", appName: current.activeAppName))
            } else {
                let shortSummary = textReply.isEmpty ? "Done" : String(VoiceNote.clip(textReply).prefix(160))
                current.workState = .idle
                current.statusLine = shortSummary
                current.recordContext(LiveContextTurn(utterance: instruction, outcome: shortSummary, appName: current.activeAppName))
            }
            // Save before speaking: speaking closes the microphone on `liveSession`, and saving this
            // copy afterwards would say "Listening" over a microphone that never opens again.
            self.liveSession = current
            if errorReply?.isEmpty != false, current.permissions.allowSpokenOutput, !textReply.isEmpty {
                self.speakLiveReply(VoiceNote.clip(textReply), sessionID: sessionID, generation: generation)
            }
            self.startNextQueuedInstruction()
        }
        return true
    }

    /// Starts the oldest waiting request once the teammate is free and Live can act on it.
    private func startNextQueuedInstruction() {
        guard var session = liveSession, !session.queuedInstructions.isEmpty,
              !session.requiresDriveResume, session.activeTaskID == nil, liveSpokenOutputText == nil,
              session.micState == .listening || (session.micState == .muted && !session.permissions.allowFullLiveDrive),
              !desktopCoordinator.controller.isHandOverSuspended else { return }
        // The person is talking to this teammate in the chat: wait for that reply, losing nothing.
        if runs[session.agentID] != nil {
            let agentID = session.agentID
            Task { @MainActor [weak self] in
                await self?.waitForReply(agentID)
                self?.startNextQueuedInstruction()
            }
            return
        }
        let next = session.queuedInstructions.removeFirst()
        liveSession = session
        dispatchLiveTeammateInstruction(
            next, isCorrection: false, sessionID: session.id, generation: session.generation,
            speechEndNanos: liveMonotonicNanos()
        )
    }

    // MARK: Scoped cancellation & spoken output echo control

    /// Cancels active run, pending approvals, queued tools and desktop session strictly for `agentID`,
    /// leaving every other teammate and ordinary chat completely undisturbed.
    private func cancelTeammateWorkScoped(agentID: UUID, reason: String) {
        endDesktopSession(for: agentID, clearMode: true, dismissOverlay: true)
        // Cancel any non-desktop pending approval cards owned by THIS teammate too.
        let messageIDs = Set(conversations.conversation(for: agentID).messages.map(\.id))
        for cardID in Array(approvals.keys) where messageIDs.contains(cardID) {
            resolveApproval(cardID, approve: false)
        }
        stop(agentID)
    }

    /// Plays at most ONE spoken Live reply at a time, ducking the microphone and recording the
    /// echo sentence so the teammate's own voice never becomes commands.
    private func speakLiveReply(_ text: String, sessionID: UUID, generation: UInt64) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stopLiveSpokenOutput()
        liveSpokenOutputText = trimmed
        liveEventGate.invalidateAll(accepting: false)
        invalidateLiveAudioQueue()
        liveListener?.setOutputDucking(true)
        if liveSession?.micState == .listening {
            liveSession?.micState = .pausedForSpeechOutput
        }
        let limit = liveSpokenReplyLimit(trimmed)
        let speech = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.say(trimmed)
            guard !Task.isCancelled, self.isLiveSessionCurrent(sessionID: sessionID, generation: generation) else { return }
            self.reopenMicrophoneAfterSpeech()
            self.startNextQueuedInstruction()
        }
        liveSpeechTask = speech
        // A voice that never reports its end must not keep the microphone closed.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            guard let self, self.liveSpeechTask == speech, self.liveSpokenOutputText != nil,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation) else { return }
            self.stopLiveSpokenOutput()
            self.startNextQueuedInstruction()
        }
    }

    private func reopenMicrophoneAfterSpeech() {
        liveSpokenOutputText = nil
        liveListener?.setOutputDucking(false)
        guard liveSession?.micState == .pausedForSpeechOutput else { return }
        if desktopCoordinator.controller.isHandOverSuspended {
            liveSession?.micState = .pausedForHandOver
        } else {
            liveEventGate.setAccepting(audio: true, commands: true)
            liveSession?.micState = .listening
        }
    }

    private func stopLiveSpokenOutput() {
        liveSpeechTask?.cancel()
        liveSpeechTask = nil
        reopenMicrophoneAfterSpeech()
        stopSpeaking()
    }

    private func handleLiveRealtimeEvent(_ event: LiveRealtimeEvent, sessionID: UUID, generation: UInt64) {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              var session = liveSession else { return }
        switch event {
        case .connected:
            break
        case let .userTranscript(transcript):
            guard session.micState == .listening else { return }
            session.partialTranscript = transcript
            liveSession = session
        case let .responseTextDelta(delta):
            // Keep local/teammate lane and Realtime stream separated so one utterance never
            // produces two concurrent responses or overwrites active task status.
            guard session.micState == .listening, !session.requiresDriveResume, !session.workState.isBusy else { return }
            session.statusLine = String((session.statusLine + delta).suffix(140))
            liveSession = session
        case let .responseCompleted(text):
            guard session.micState == .listening, !session.requiresDriveResume, !session.workState.isBusy else { return }
            if !text.isEmpty {
                session.statusLine = String(text.prefix(160))
                liveSession = session
                if session.permissions.allowSpokenOutput {
                    speakLiveReply(VoiceNote.clip(text), sessionID: sessionID, generation: generation)
                }
            }
        case let .audioOutputPCM24kHz(pcmData):
            guard session.micState == .listening,
                  session.permissions.allowSpokenOutput,
                  !session.drivePausedByKillSwitch else { return }
            liveAudioOutputPlayer.enqueuePCM16(pcmData, sampleRate: 24_000)
        case let .toolCall(callID, name, argumentsJSON):
            // Every tool call from a Realtime provider is strictly fenced by Muster's own Live
            // session permissions — a remote model can NEVER bypass user opt-ins or approval cards.
            executeRealtimeToolCall(
                callID: callID,
                name: name,
                argumentsJSON: argumentsJSON,
                sessionID: sessionID,
                generation: generation
            )
        case .interrupted:
            liveAudioOutputPlayer.stopImmediately()
            session.workState = .interrupted(summary: "Interrupted")
            liveSession = session
        case let .disconnected(reason):
            invalidateLiveAudioQueue()
            liveAudioOutputPlayer.stopImmediately()
            liveVisionStreamer.stop()
            session.screenStreamActive = false
            session.realtimeStatus = .disconnected(reason: reason)
            liveSession = session
        }
    }

    /// Executes a Realtime model's function call strictly inside Muster's own fenced Live policy.
    /// Remote models NEVER receive authority to launch apps or open URLs, and NO remote tool
    /// runs while Live is muted, paused, or not actively listening (ADR 0060).
    private func executeRealtimeToolCall(
        callID: String,
        name: String,
        argumentsJSON: String,
        sessionID: UUID,
        generation: UInt64
    ) {
        guard isLiveSessionCurrent(sessionID: sessionID, generation: generation),
              let transport = liveRealtimeTransport else { return }

        let dedupeKey = callID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dedupeKey.isEmpty {
            guard liveSeenRealtimeToolCallIDs.insert(dedupeKey).inserted else { return }
        }

        Task { @MainActor [weak self] in
            guard let self,
                  self.isLiveSessionCurrent(sessionID: sessionID, generation: generation),
                  let current = self.liveSession else { return }
            let output: String
            if current.micState != .listening {
                output = "Refused: Live microphone is not actively listening."
            } else if name == "capture_screen_frame" {
                // A Realtime tool result carries text only; saying "captured" would invite a guess.
                output = self.liveSeenFrame != nil
                    ? "The screen already streams to you; use the latest frame."
                    : "Refused: this voice connection cannot receive pictures of the screen."
            } else if current.isFullLiveDriveActive, Self.fullLiveToolNames.contains(name) {
                let result = await self.executeFullLiveTool(
                    name: name,
                    argumentsJSON: argumentsJSON,
                    agentID: current.agentID,
                    sessionID: sessionID,
                    generation: generation
                )
                if name.hasPrefix("drive_") {
                    self.liveRealtimeDriveUntil = self.clock().addingTimeInterval(Self.realtimeDriveGap)
                }
                output = result.text
            } else {
                switch name {
                case "open_app", "open_url":
                    output = "Refused: local app and website launching is bound to direct spoken commands and is never granted to remote models."
                case "stop_task":
                    if current.workState.isBusy || self.liveOwnsActiveRun(for: current.agentID) {
                        self.stopLiveTask(reason: "Stopped")
                        output = "Cancelled active task."
                    } else {
                        output = "No active Live task to cancel."
                    }
                default:
                    output = "Refused: unsupported Live tool '\(name)'."
                }
            }
            try? await transport.sendToolResult(callID: callID, name: name, output: output)
        }
    }

    /// How long after a Realtime brain's Drive step its next one is still expected.
    private static let realtimeDriveGap: TimeInterval = 5

    private func buildLiveContextNote(
        supersededPrior: String?,
        context: [LiveContextTurn],
        liveApp: DesktopAppInstance?
    ) -> String? {
        var lines: [String] = []
        if let supersededPrior, !supersededPrior.isEmpty {
            lines.append("[Live correction: earlier request “\(supersededPrior)” was cancelled before completion. Carry over useful context only; do not execute cancelled steps.]")
        }
        let recent = context.suffix(3)
        if !recent.isEmpty {
            let summary = recent.map { turn in
                let appTag = turn.appName.map { "(\($0)) " } ?? ""
                return "\(appTag)“\(turn.utterance)” → \(turn.outcome)"
            }.joined(separator: " | ")
            lines.append("[Recent Live context: \(summary)]")
        }
        if let liveApp {
            lines.append("[Current frontmost app: \(liveApp.appName)]")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    func isLiveSessionCurrent(sessionID: UUID, generation: UInt64) -> Bool {
        guard let current = liveSession else { return false }
        return current.id == sessionID && current.generation == generation
    }
}
