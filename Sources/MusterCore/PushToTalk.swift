import Foundation

/// Push-to-talk voice guidance lifecycle for Other apps (Phase 3, ADR 0042, ADR 0058).
/// Reuses `CallListening` from `Call.swift`, records the intended target app before showing UI,
/// coordinates with an active `Call`, guarantees at-most-once submission on release, and never
/// interprets dictated text as an approval.

public enum PushToTalkState: Equatable, Sendable {
    case idle
    case listening(agentID: UUID, targetApp: DesktopAppInstance?, mode: DesktopMode?, startedAt: Date)
    case submitting(agentID: UUID, targetApp: DesktopAppInstance?, mode: DesktopMode?)
    case failed(reason: String, fallbackToText: Bool)

    public var isListening: Bool {
        if case .listening = self { return true }
        return false
    }
}

/// Separates release-to-first-visible-feedback latency from model round-trip latency (Phase 3).
public struct PushToTalkTiming: Equatable, Sendable {
    public var releasedAt: Date
    public var firstVisibleFeedbackAt: Date
    /// Timestamp recorded by the UI view when `.submitting` actually renders on screen.
    public var feedbackRenderedAt: Date?
    public var modelCompletedAt: Date?

    public init(
        releasedAt: Date,
        firstVisibleFeedbackAt: Date,
        feedbackRenderedAt: Date? = nil,
        modelCompletedAt: Date? = nil
    ) {
        self.releasedAt = releasedAt
        self.firstVisibleFeedbackAt = firstVisibleFeedbackAt
        self.feedbackRenderedAt = feedbackRenderedAt
        self.modelCompletedAt = modelCompletedAt
    }

    public var releaseToFeedbackSeconds: TimeInterval {
        max(0, (feedbackRenderedAt ?? firstVisibleFeedbackAt).timeIntervalSince(releasedAt))
    }

    public var modelLatencySeconds: TimeInterval? {
        modelCompletedAt.map { max(0, $0.timeIntervalSince(feedbackRenderedAt ?? firstVisibleFeedbackAt)) }
    }
}

/// Outcome of releasing or cancelling a push-to-talk gesture.
public enum PushToTalkSubmission: Equatable, Sendable {
    case submitted(transcript: String, targetApp: DesktopAppInstance?, timing: PushToTalkTiming)
    case silence
    case cancelled
    case duplicateReleaseIgnored
    case appSwitched(intended: DesktopAppInstance, current: DesktopAppInstance)
    case failed(reason: String)
}

extension AppModel {
    // MARK: Push-to-talk for Other apps

    /// Starts holding to listen for `agentID`. Pass `mode == nil` for ordinary spoken Chat (matching
    /// typed Chat), or an explicit `DesktopMode` (`.guide`, `.preview`, `.background`) for Other apps.
    public func beginPushToTalk(
        for agentID: UUID,
        intendedApp: DesktopAppInstance?,
        mode: DesktopMode? = .guide
    ) {
        guard let agent = agent(agentID) else { return }
        cancelPushToTalk()
        if mode != nil || !agent.destination.isLocal, let issue = desktopBrainIssue(for: agent, mode: mode) {
            pushToTalkState = .failed(reason: issue, fallbackToText: true)
            return
        }

        // Coordinate with an existing Call or Live session: only one microphone owner at a time.
        if let activeLive = liveSession, activeLive.micState == .listening {
            pttPausedLive = true
            toggleLiveMute()
        } else {
            pttPausedLive = false
        }
        if let activeCall = call, !activeCall.muted {
            pttMutedExistingCall = true
            toggleCallMute()
        } else {
            pttMutedExistingCall = false
        }
        microphoneOwner = .pushToTalk(agentID: agentID)

        let token = UUID()
        pttToken = token
        pttReleased = false
        pttTranscript = nil
        pttError = nil
        pttIntendedApp = intendedApp
        pttTargetAgentID = agentID
        pttTargetMode = mode
        if mode != nil, let intendedApp {
            activeDesktopApps[agentID] = intendedApp.appName
        }

        let listener = makeListener()
        pttListener = listener
        pushToTalkState = .listening(agentID: agentID, targetApp: intendedApp, mode: mode, startedAt: clock())

        pttListenTask = Task { @MainActor [weak self] in
            do {
                let heard = try await listener.listen { [weak self] level in
                    Task { @MainActor in self?.callLevel = level }
                }
                guard let self, self.pttToken == token, !Task.isCancelled else { return }
                self.pttTranscript = heard
                self.callLevel = 0
            } catch is CancellationError {
                guard let self, self.pttToken == token else { return }
                self.callLevel = 0
            } catch {
                guard let self, self.pttToken == token else { return }
                self.callLevel = 0
                self.pttError = error.localizedDescription
                self.pushToTalkState = .failed(reason: error.localizedDescription, fallbackToText: true)
                self.restoreCallMuteAfterPushToTalk()
            }
        }
    }

    /// Releases push-to-talk and submits at most ONCE. Never interprets dictated text as an approval.
    /// `currentFrontmostApp` validates whether the person switched apps before submitting.
    @discardableResult
    public func releasePushToTalk(
        currentFrontmostApp: (() -> DesktopAppInstance?)? = nil
    ) async -> PushToTalkSubmission {
        guard let token = pttToken, !pttReleased else {
            return .duplicateReleaseIgnored
        }
        guard case let .listening(agentID, intendedApp, mode, _) = pushToTalkState else {
            if case let .failed(reason, _) = pushToTalkState {
                pttToken = nil
                return .failed(reason: reason)
            }
            return .cancelled
        }
        // Mark released immediately so repeated releases are idempotent no-ops.
        pttReleased = true
        let releasedAt = clock()

        // First visible state transition happens immediately upon release; the UI calls
        // `markPushToTalkFeedbackVisible()` when `.submitting` renders on screen.
        pushToTalkState = .submitting(agentID: agentID, targetApp: intendedApp, mode: mode)
        let firstFeedbackAt = clock()
        lastPushToTalkTiming = PushToTalkTiming(releasedAt: releasedAt, firstVisibleFeedbackAt: firstFeedbackAt)

        // Finalize (NOT cancel) active recording so partial recognition flushes instead of returning nil.
        pttListener?.finish()
        if let listenTask = pttListenTask {
            await listenTask.value
        }

        // Check if cancelled while stopping.
        guard pttToken == token else {
            return .cancelled
        }

        defer {
            pttListener = nil
            pttListenTask = nil
            pttToken = nil
            callLevel = 0
            restoreCallMuteAfterPushToTalk()
            if case .submitting = pushToTalkState {
                pushToTalkState = .idle
            }
        }

        if let error = pttError {
            pushToTalkState = .failed(reason: error, fallbackToText: true)
            return .failed(reason: error)
        }

        if mode != nil, let agent = agent(agentID), let issue = desktopBrainIssue(for: agent, mode: mode) {
            pushToTalkState = .failed(reason: issue, fallbackToText: true)
            return .failed(reason: issue)
        }

        // Validate intended target before reading only when targeting a desktop mode.
        if mode != nil,
           let intendedApp,
           let checkFrontmost = currentFrontmostApp,
           let liveApp = checkFrontmost(),
           liveApp.processID != intendedApp.processID || liveApp.appName != intendedApp.appName {
            activeDesktopApps[agentID] = nil
            return .appSwitched(intended: intendedApp, current: liveApp)
        }

        let transcript = (pttTranscript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else {
            activeDesktopApps[agentID] = nil
            return .silence
        }

        let existingRendered = lastPushToTalkTiming?.feedbackRenderedAt
        let timing = PushToTalkTiming(
            releasedAt: releasedAt,
            firstVisibleFeedbackAt: firstFeedbackAt,
            feedbackRenderedAt: existingRendered
        )
        lastPushToTalkTiming = timing
        pttAwaitingCompletionAgentID = agentID

        // Submit using the exact selected mode: ordinary Chat when `mode == nil`, or the explicit
        // desktop mode when chosen. NEVER interpret dictated text as an approval!
        if let mode {
            guard rest.computerUse else { return .cancelled }
            submitDesktopRequest(
                transcript,
                to: agentID,
                intendedApp: intendedApp,
                mode: mode,
                spoken: true
            )
            return .submitted(transcript: transcript, targetApp: intendedApp, timing: timing)
        } else {
            send(transcript, to: agentID, references: [], replyingTo: nil, spoken: true)
            return .submitted(transcript: transcript, targetApp: nil, timing: timing)
        }
    }

    /// Called by the UI view when the `.submitting` visual indicator is rendered on screen.
    public func markPushToTalkFeedbackVisible() {
        if lastPushToTalkTiming != nil, lastPushToTalkTiming?.feedbackRenderedAt == nil {
            lastPushToTalkTiming?.feedbackRenderedAt = clock()
        }
    }

    /// Cancels listening, stops the microphone immediately and discards any partial dictation.
    public func cancelPushToTalk() {
        pttToken = nil
        pttReleased = true
        pttListener?.stop()
        pttListener = nil
        pttListenTask?.cancel()
        pttListenTask = nil
        pttTranscript = nil
        pttError = nil
        callLevel = 0
        if case let .listening(agentID, _, _, _) = pushToTalkState {
            activeDesktopApps[agentID] = nil
        }
        pushToTalkState = .idle
        restoreCallMuteAfterPushToTalk()
    }

    /// Submits a typed or dictated Other apps request without bringing the main window forward
    /// and without ever treating the text as an approval for a pending card.
    public func submitDesktopRequest(
        _ text: String,
        to agentID: UUID,
        intendedApp: DesktopAppInstance?,
        mode: DesktopMode = .guide,
        spoken: Bool = false,
        extraContext: String? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rest.computerUse, !trimmed.isEmpty, let agent = agent(agentID) else { return }
        if let issue = desktopBrainIssue(for: agent, mode: mode) {
            append(ChatMessage(role: .assistant, content: issue, isError: true), to: agentID)
            save()
            return
        }
        setDesktopMode(mode, for: agentID)
        var contextLines: [String] = []
        if let intendedApp {
            activeDesktopApps[agentID] = intendedApp.appName
            contextLines.append("[Target app: \(intendedApp.appName) · Mode: \(mode.displayName)]")
        }
        if let extraContext, !extraContext.isEmpty {
            contextLines.append(extraContext)
        }
        let hiddenContext = contextLines.isEmpty ? nil : contextLines.joined(separator: "\n")
        // Notice: calls `send(...)` directly, never `resolveApproval(...)`, so dictated text like
        // "yes" or "approve" can NEVER approve a pending card!
        // Keep the user's visible chat bubble clean (no internal `[Target app: ...]` scaffolding).
        send(trimmed, to: agentID, references: [], replyingTo: nil, spoken: spoken, extraContext: hiddenContext)
    }

    private func restoreCallMuteAfterPushToTalk() {
        if case .pushToTalk = microphoneOwner {
            if let live = liveSession, liveListener != nil {
                microphoneOwner = .live(sessionID: live.id, agentID: live.agentID)
            } else if let activeCall = call {
                microphoneOwner = .call(agentID: activeCall.agentID)
            } else {
                microphoneOwner = .none
            }
        }
        if pttPausedLive {
            pttPausedLive = false
            if liveSession?.micState == .muted {
                toggleLiveMute()
            }
        }
        if pttMutedExistingCall {
            pttMutedExistingCall = false
            if call?.muted == true {
                toggleCallMute()
            }
        }
    }
}
