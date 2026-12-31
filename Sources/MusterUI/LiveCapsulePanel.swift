import AppKit
import MusterCore
import SwiftUI

/// Persistent, non-activating floating capsule for Muster Live (Spec 0005, ADR 0060).
/// Works identically on Macs WITH a notch and Macs WITHOUT a notch, stays visible across Spaces
/// and when other apps activate, never steals focus, and stops Live immediately if closed or hidden.
@MainActor
public final class LiveCapsulePanel: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let onOpenMainWindow: () -> Void
    private var panel: NSPanel?
    private var observationTask: Task<Void, Never>?

    public init(model: AppModel, onOpenMainWindow: @escaping () -> Void) {
        self.model = model
        self.onOpenMainWindow = onOpenMainWindow
        super.init()
        model.dodgeLiveCapsuleIfOccluding = { [weak self] x, y in
            self?.dodgeIfOccluding(quartzX: x, quartzY: y) ?? false
        }
        startObserving()
    }

    public func teardown() {
        model.dodgeLiveCapsuleIfOccluding = { _, _ in false }
        observationTask?.cancel()
        observationTask = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// Slides the floating Live capsule to an unobstructed corner when a Full Live Drive click
    /// targets a control in another app directly underneath the capsule (e.g., Airbnb's Search bar).
    /// Never moves while an approval banner or unconfirmed armed action is waiting, and never
    /// weakens `DriveSelfProtection.isOwnWindow` (which still runs before every CGEvent).
    @discardableResult
    func dodgeIfOccluding(quartzX: Double, quartzY: Double) -> Bool {
        guard let panel, panel.isVisible,
              let session = model.liveSession,
              model.pendingApproval(of: session.agentID) == nil,
              session.armedAction?.isConfirmed != false,
              let primary = NSScreen.screens.first else {
            return false
        }
        let point = NSPoint(x: quartzX, y: primary.frame.height - quartzY)
        guard panel.frame.insetBy(dx: -12, dy: -12).contains(point) else {
            return false
        }
        let visible = (panel.screen ?? primary).visibleFrame
        let margin: CGFloat = 16
        let topY = visible.maxY - panel.frame.height - Theme.Live.topMargin
        let bottomY = visible.minY + margin
        let leftX = visible.minX + margin
        let rightX = visible.maxX - panel.frame.width - margin
        let candidates = [
            NSPoint(x: rightX, y: topY),
            NSPoint(x: rightX, y: bottomY),
            NSPoint(x: leftX, y: bottomY),
            NSPoint(x: leftX, y: topY),
        ]
        let best = candidates
            .filter { origin in
                !NSRect(origin: origin, size: panel.frame.size).insetBy(dx: -12, dy: -12).contains(point)
            }
            .max { a, b in
                let da = hypot((a.x + panel.frame.width / 2) - point.x, (a.y + panel.frame.height / 2) - point.y)
                let db = hypot((b.x + panel.frame.width / 2) - point.x, (b.y + panel.frame.height / 2) - point.y)
                return da < db
            }
        guard let origin = best else { return false }
        panel.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        return true
    }

    private func startObserving() {
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let active = withObservationTracking {
                    self.model.liveSession != nil
                } onChange: {
                    // woken on next tick
                }
                self.syncVisibility(active: active)
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func syncVisibility(active: Bool) {
        if active {
            showPanel()
        } else if let panel, panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func showPanel() {
        let isNew = (panel == nil)
        let panel = panel ?? makePanel()
        if isNew {
            let root = LiveCapsuleView(onOpenChat: { [weak self] in
                guard let self else { return }
                if let agentID = self.model.liveSession?.agentID {
                    self.model.selectedRoomID = nil
                    self.model.selectedAgentID = agentID
                }
                self.onOpenMainWindow()
                NSApp.activate()
            })
            .environment(model)
            let host = NSHostingView(rootView: root.fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak panel] height in
                    guard let panel, panel.isVisible else { return }
                    let targetHeight = ceil(height)
                    let delta = targetHeight - panel.frame.height
                    guard abs(delta) >= 1 else { return }
                    var frame = panel.frame
                    frame.origin.y -= delta
                    frame.size.height = targetHeight
                    if let visible = panel.screen?.visibleFrame {
                        frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - targetHeight))
                    }
                    panel.setFrame(frame, display: true)
                })
            panel.contentView = host
            let fitting = host.fittingSize
            let width = Theme.Live.capsuleWidth
            let height = max(120, ceil(fitting.height))
            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let visible = screen.visibleFrame
                // Dock top-right so centered website search bars (Airbnb, Google, X) stay unobstructed.
                let x = visible.maxX - width - 16
                let y = visible.maxY - height - Theme.Live.topMargin
                panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
            }
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        self.panel = panel
    }

    public func windowWillClose(_ notification: Notification) {
        model.setLiveControlVisible(false)
    }

    private func makePanel() -> NSPanel {
        let panel = KeyableLivePanel(
            contentRect: NSRect(x: 0, y: 0, width: Theme.Live.capsuleWidth, height: 186),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        // Never steals focus when shown, but accepts typing when the user clicks the inline field.
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.delegate = self
        return panel
    }
}

/// Borderless NSPanel that accepts typing on click without activating the main Muster window.
private final class KeyableLivePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Content of the persistent floating Live capsule. Public so `MusterSnapshot --live` can render it
/// in Light and Dark themes across every Live state.
public struct LiveCapsuleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var steerText = ""
    @State private var showsRecent = false
    @FocusState private var steerFocused: Bool
    public var onOpenChat: () -> Void

    public init(onOpenChat: @escaping () -> Void = {}) {
        self.onOpenChat = onOpenChat
    }

    public var body: some View {
        Group {
            if let session = model.liveSession, let agent = model.agent(session.agentID) {
                activeCapsule(session: session, agent: agent)
            } else {
                closedPlaceholder
            }
        }
        .frame(width: Theme.Live.capsuleWidth)
        .onChange(of: model.liveSession?.id) {
            steerText = ""
            showsRecent = false
            steerFocused = false
        }
    }

    private func activeCapsule(session: LiveSession, agent: Agent) -> some View {
        let pending = model.pendingApproval(of: agent.id)
        let micColor = micBadgeColor(for: session.micState, agent: agent)
        let isBusy = session.workState.isBusy || model.isStreaming(agent.id)
        let showStatus = pending == nil && !session.drivePausedByKillSwitch
            && session.pausedSensitiveAppName == nil && session.statusLine != session.micState.label
            && !session.statusLine.isEmpty

        return VStack(alignment: .leading, spacing: Theme.Live.sectionSpacing) {
            // Header row: Avatar, teammate name, live mic state, active app & mode pill.
            HStack(spacing: 8) {
                AgentAvatar(agent: agent, size: Theme.Live.avatarSize, mood: isBusy ? .working : .idle)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.name)
                            .font(Theme.authorName)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(session.permissions.allowFullLiveDrive ? "Full Live" : "Live")
                            .font(Theme.meta.weight(.semibold))
                            .foregroundStyle(micColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(micColor.opacity(0.14), in: Capsule())
                        if let app = session.activeAppName, !app.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "macwindow")
                                    .font(Theme.Glyph.meta)
                                Text(app)
                                    .font(Theme.meta)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.raised, in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        micIndicator(state: session.micState, tint: micColor)
                        Text(session.micState.label)
                            .font(Theme.caption.weight(.medium))
                            .foregroundStyle(micColor)
                        Text("·")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                        Text(session.desktopMode.map { "\($0.displayName)" } ?? "Chat")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                        Text("·")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                        Text(session.requiresDriveResume ? "Local commands" : session.realtimeStatus.badgeText)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                LiveIconButton(systemImage: "bubble.left", help: "Open chat", destructive: false, action: onOpenChat)
                LiveIconButton(
                    systemImage: "xmark",
                    help: "Close Live (Esc ×2 or ⌘⇧.)",
                    destructive: false
                ) {
                    model.stopLive(reason: "Closed from capsule")
                }
            }

            let grants = activeGrantTags(for: session)
            if !grants.isEmpty {
                HStack(spacing: 5) {
                    ForEach(grants, id: \.label) { badge in
                        HStack(spacing: 3) {
                            if let sym = badge.symbol {
                                Image(systemName: sym)
                                    .font(Theme.Glyph.meta)
                            }
                            Text(badge.label)
                                .font(Theme.meta)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(badge.accent ? micColor : Theme.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badge.accent ? micColor.opacity(0.12) : Theme.raised, in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
            }

            if showStatus
                || !session.partialTranscript.isEmpty || !session.queuedInstructions.isEmpty || !session.ambiguousAppCandidates.isEmpty {
                // Reserved-height live status / partial caption surface (nothing jumps when state changes).
                VStack(alignment: .leading, spacing: 5) {
                    if !session.partialTranscript.isEmpty {
                        Text("“\(session.partialTranscript)”")
                            .font(Theme.smallDetail)
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if showStatus {
                        Text(session.statusLine)
                            .font(Theme.smallDetail)
                            .foregroundStyle(statusTextColor(for: session))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !session.queuedInstructions.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                let full = session.queuedInstructions.count >= session.budgets.maxQueuedInstructions
                                Text(full ? "Queue full" : "Up next (\(session.queuedInstructions.count))")
                                    .font(Theme.meta.weight(.semibold))
                                    .foregroundStyle(full ? Theme.tint(.amber) : Theme.tertiary)
                                Spacer(minLength: 4)
                                if session.queuedInstructions.count > 1 {
                                    Button("Clear") {
                                        model.clearQueuedLiveInstructions()
                                    }
                                    .buttonStyle(.textLink)
                                    .font(Theme.meta)
                                }
                            }
                            ForEach(Array(session.queuedInstructions.enumerated()), id: \.offset) { idx, item in
                                HStack(spacing: 6) {
                                    Text(item)
                                        .font(Theme.meta)
                                        .foregroundStyle(Theme.secondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .help(item)
                                    if idx > 0 {
                                        LiveIconButton(systemImage: "arrow.up.to.line", help: "Run next", destructive: false) {
                                            model.prioritizeLiveInstruction(at: idx, in: session)
                                        }
                                    }
                                    LiveIconButton(systemImage: "xmark", help: "Remove queued instruction", destructive: false) {
                                        model.removeQueuedLiveInstruction(at: idx, in: session)
                                    }
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                    if !session.ambiguousAppCandidates.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(session.ambiguousAppCandidates.prefix(3), id: \.self) { candidate in
                                LiveActionPill(title: candidate, prominent: false) {
                                    model.submitLiveTextInstruction("Abre \(candidate)")
                                }
                            }
                        }
                    }
                }
                .padding(Theme.Live.innerPadding)
                .frame(minHeight: Theme.Live.statusLineMinHeight, alignment: .leading)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                )

            }

            // Hybrid text + voice steering bar: type mid-task or while muted without opening chat.
            if !session.requiresDriveResume && session.micState != .pausedForHandOver && session.micState != .off {
                liveSteeringBar(session: session, agent: agent)
            }

            // Optional collapsible recent turns log (text-only summaries from this Live session).
            if showsRecent && !session.contextWindow.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(session.contextWindow.suffix(3).enumerated()), id: \.offset) { _, turn in
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(turn.wasSuperseded ? Theme.tertiary : Theme.tint(agent.tint))
                                .frame(width: 5, height: 5)
                                .padding(.top, 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(turn.utterance)
                                    .font(Theme.meta.weight(.medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(turn.outcome)
                                    .font(Theme.meta)
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .padding(Theme.Live.innerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                )
            }

            if let sensitiveApp = session.pausedSensitiveAppName {
                LiveDrivePausedBanner(
                    title: "Paused for privacy (\(sensitiveApp))",
                    detail: "Screen, camera and controls paused.",
                    canResume: false
                ) {}
            } else if session.drivePausedByKillSwitch {
                LiveDrivePausedBanner(
                    title: session.requiresDriveResume ? "Drive paused" : "You took control",
                    detail: session.requiresDriveResume ? nil : "A new request resumes Drive.",
                    canResume: true
                ) {
                    model.resumeFullLiveDriveAfterKillSwitch()
                }
            }

            // Explicit single-shot Armed Action banner with countdown and one-click Disarm (ADR 0061).
            if let armed = session.armedAction {
                LiveArmedActionBanner(armed: armed, onArm: model.confirmArmedAction) {
                    model.disarmLiveAction(reason: armed.isConfirmed ? "Disarmed from capsule" : "Not armed")
                }
            }

            // Inline approval card when the Live teammate needs explicit confirmation (never voice-approved).
            if let pending {
                LiveApprovalBanner(activity: pending.activity) { approve in
                    model.answerApproval(pending.id, of: agent.id, approve: approve)
                }
            }

            // Controls row: Mute/Unmute, Pause/Resume Drive, Stop task, Recent, Chat.
            HStack(spacing: Theme.Live.controlSpacing) {
                let muted = session.micState == .muted
                LiveActionPill(
                    title: muted ? "Unmute" : "Mute",
                    systemImage: muted ? "mic.slash.fill" : "mic.fill",
                    prominent: muted
                ) {
                    model.toggleLiveMute()
                }
                .disabled(isMicBlocked(session.micState))

                if session.permissions.allowFullLiveDrive && session.pausedSensitiveAppName == nil && !session.drivePausedByKillSwitch {
                    LiveActionPill(
                        title: "Pause",
                        systemImage: "pause.fill",
                        prominent: false
                    ) {
                        model.toggleLiveDrivePause()
                    }
                }

                if isBusy {
                    LiveActionPill(
                        title: "Stop",
                        systemImage: "stop.fill",
                        prominent: true
                    ) {
                        model.stopLiveTask(reason: "Stopped from capsule")
                    }
                }

                Spacer(minLength: 4)

                if !session.contextWindow.isEmpty {
                    LiveActionPill(
                        title: "\(session.contextWindow.count)",
                        systemImage: "clock.arrow.circlepath",
                        prominent: showsRecent
                    ) {
                        showsRecent.toggle()
                    }
                    .help("Show recent turns from this Live session")
                }

                Text("Esc ×2")
                    .font(Theme.meta.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                    .help("Emergency stop · Esc twice or ⌘⇧.")
                    .accessibilityLabel("Press Escape twice to stop")
            }
        }
        .padding(Theme.Live.outerPadding)
        .background(Theme.composer, in: RoundedRectangle(cornerRadius: Theme.Live.outerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Live.outerRadius, style: .continuous)
                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func liveSteeringBar(session: LiveSession, agent: Agent) -> some View {
        let canSend = !steerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let accent = Theme.userBubble(for: agent.tint)
        let prompt: String
        if session.workState.isBusy {
            prompt = "Add instruction…"
        } else if session.micState != .listening {
            prompt = "Type to \(agent.name)…"
        } else {
            prompt = session.permissions.allowFullLiveDrive ? "Control computer…" : "Type or speak to \(agent.name)…"
        }
        return HStack(spacing: 6) {
            TextField(prompt, text: $steerText)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.text)
                .focused($steerFocused)
                .onSubmit { submitSteerText() }
                .frame(maxWidth: .infinity)

            Button {
                submitSteerText()
            } label: {
                Image(systemName: "arrow.up")
                    .font(Theme.Glyph.pill)
                    .foregroundStyle(canSend ? Color.white : Theme.tertiary)
                    .frame(width: 22, height: 22)
                    .background(canSend ? accent : Theme.raised, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .disabled(!canSend)
            .clickable(canSend)
            .help("Send instruction (↩)")
        }
        .padding(.leading, 11)
        .padding(.trailing, 6)
        .frame(height: Theme.Live.inputHeight)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous)
                .strokeBorder(steerFocused ? Theme.tint(agent.tint).opacity(0.85) : Theme.hairlineStrong, lineWidth: steerFocused ? 1.5 : 1)
                .allowsHitTesting(false)
        )
    }

    private func submitSteerText() {
        let payload = steerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return }
        if model.submitLiveTextInstruction(payload) { steerText = "" }
    }

    private var closedPlaceholder: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.slash")
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.tertiary)
            Text("Live off")
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Live.outerPadding)
        .padding(.vertical, 12)
        .background(Theme.composer, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private func micIndicator(state: LiveMicState, tint: Color) -> some View {
        switch state {
        case .listening:
            ActivityBars(tint: tint, moving: !reduceMotion, scale: 0.78)
        case .muted:
            Image(systemName: "mic.slash.fill")
                .font(Theme.Glyph.meta)
                .foregroundStyle(tint)
        case .pausedForHandOver:
            Image(systemName: "lock.fill")
                .font(Theme.Glyph.meta)
                .foregroundStyle(tint)
        case .pausedForSpeechOutput:
            Image(systemName: "speaker.wave.2.fill")
                .font(Theme.Glyph.meta)
                .foregroundStyle(tint)
        case .permissionDenied, .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Theme.Glyph.meta)
                .foregroundStyle(Theme.danger)
        case .off, .starting:
            Circle()
                .fill(Theme.tertiary)
                .frame(width: 6, height: 6)
        }
    }

    private func micBadgeColor(for state: LiveMicState, agent: Agent) -> Color {
        switch state {
        case .listening: Theme.tint(agent.tint)
        case .pausedForHandOver, .pausedForSpeechOutput: Theme.tint(.amber)
        case .permissionDenied, .error: Theme.danger
        case .muted, .off, .starting: Theme.secondary
        }
    }

    private func statusTextColor(for session: LiveSession) -> Color {
        switch session.micState {
        case .permissionDenied, .error: return Theme.danger
        default: break
        }
        switch session.workState {
        case .failed: return Theme.danger
        case .waitingApproval: return Theme.tint(.amber)
        default: return Theme.secondary
        }
    }

    private func isMicBlocked(_ state: LiveMicState) -> Bool {
        switch state {
        case .permissionDenied, .error, .off, .pausedForHandOver: true
        case .starting, .listening, .muted, .pausedForSpeechOutput: false
        }
    }

    private struct SensorBadge: Hashable {
        let label: String
        let symbol: String?
        let accent: Bool
    }

    private func activeGrantTags(for session: LiveSession) -> [SensorBadge] {
        var tags: [SensorBadge] = []
        let perms = session.permissions
        let active = session.isFullLiveDriveActive && session.micState == .listening
        if session.screenStreamActive || (perms.allowFullLiveDrive && perms.allowLiveVisionFrames) {
            tags.append(SensorBadge(label: "Screen", symbol: "rectangle.dashed.badge.record", accent: active && session.screenStreamActive))
        }
        if session.cameraStreamActive || perms.allowLiveCameraFrames {
            tags.append(SensorBadge(label: "Camera", symbol: "video.fill", accent: active && session.cameraStreamActive))
        }
        if session.triggersActive || perms.allowLiveTriggers {
            tags.append(SensorBadge(label: "Triggers", symbol: "waveform", accent: active && session.triggersActive))
        }
        if perms.allowLocalURLOpen && !perms.allowFullLiveDrive {
            tags.append(SensorBadge(label: "URLs", symbol: nil, accent: false))
        }
        if perms.allowSessionSafeDesktop && !perms.allowFullLiveDrive {
            tags.append(SensorBadge(label: "Auto-safe", symbol: nil, accent: false))
        }
        return tags
    }
}

/// Shared UserDefaults keys for non-sensitive UI preferences in `Start Live`.
/// Sensitive permissions (`allowLocalAppLaunch`, `allowLocalURLOpen`, `allowSessionSafeDesktop`,
/// `allowRemoteRealtimeAudio`) are NEVER persisted across sessions — each Live session requires
/// explicit opt-in (ADR 0060).
public enum LiveSetupDefaults {
    public static let desktopModeKey = "MusterLive.setup.desktopMode"
    public static let allowSpokenOutputKey = "MusterLive.setup.allowSpokenOutput"
}

/// Reusable informed-consent popover for starting Muster Live directly from the main chat composer.
public struct LiveSetupPopoverView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LiveSetupDefaults.desktopModeKey) private var savedMode = DesktopMode.guide.rawValue
    public let agentID: UUID
    public var onDismiss: () -> Void

    public init(agentID: UUID, onDismiss: @escaping () -> Void) {
        self.agentID = agentID
        self.onDismiss = onDismiss
    }

    public var body: some View {
        if let agent = model.agent(agentID) {
            LiveSetupForm(agent: agent, mode: DesktopMode(rawValue: savedMode), cancel: onDismiss, started: onDismiss)
                .id(agentID)
                .padding(Theme.Live.outerPadding)
                .frame(width: Theme.Live.capsuleWidth)
        }
    }
}

/// Each presentation owns fresh grants. Only the non-Drive mode and spoken replies persist.
struct LiveSetupForm: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LiveSetupDefaults.desktopModeKey) private var savedMode = DesktopMode.guide.rawValue
    @AppStorage(LiveSetupDefaults.allowSpokenOutputKey) private var spoken = false
    @State private var choices = LivePermissions(allowLocalAppLaunch: false)
    @State private var mode: DesktopMode?
    @State private var readiness = LiveReadinessReport.probeCurrent()
    let agent: Agent
    let cancel: () -> Void
    let started: () -> Void
    let practice: ((String) -> Void)?

    init(agent: Agent, mode: DesktopMode?, cancel: @escaping () -> Void, started: @escaping () -> Void,
         practice: ((String) -> Void)? = nil) {
        self.agent = agent
        _mode = State(initialValue: mode == .drive ? .guide : mode)
        self.cancel = cancel
        self.started = started
        self.practice = practice
    }

    var body: some View {
        let capability = model.liveRealtimeCapability(for: agent.id)
        let drive = model.isComputerUseOn && choices.allowFullLiveDrive
        let effectiveMode: DesktopMode? = model.isComputerUseOn ? (drive ? .drive : mode) : nil
        let issue = effectiveMode.flatMap { model.desktopBrainIssue(for: agent, mode: $0) }
        VStack(alignment: .leading, spacing: Theme.Live.sectionSpacing) {
            if practice == nil {
                HStack(spacing: Theme.Live.sectionSpacing) {
                    AgentAvatar(agent: agent, size: Theme.Live.avatarSize, mood: .idle)
                    Text(agent.name).font(Theme.Conversation.name).lineLimit(1)
                    Spacer()
                    Label("Live", systemImage: "waveform")
                        .font(Theme.authorName)
                        .foregroundStyle(Theme.secondary)
                }
            }

            if model.isComputerUseOn {
                Picker("Mode", selection: $mode) {
                    Text("Chat").tag(nil as DesktopMode?)
                    ForEach([DesktopMode.guide, .preview, .background], id: \.self) { item in
                        Text(item.displayName).tag(Optional(item))
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(drive)
                .clickable(!drive)

                option("Drive", "cursorarrow.motionlines", $choices.allowFullLiveDrive)
                if drive {
                    Text("Read, click, type and open apps or sites. Move the mouse to pause.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    option("Share screen with brain", "display", $choices.allowLiveVisionFrames)
                    option("Share camera with brain", "video", $choices.allowLiveCameraFrames)
                    option("Sound & gesture triggers", "hand.raised", $choices.allowLiveTriggers)
                    if choices.allowLiveTriggers {
                        option("Arm clicks, shortcuts & sends", "bolt", $choices.allowArmedExternalActions)
                    }
                } else {
                    option("Open Mac apps", "macwindow", $choices.allowLocalAppLaunch)
                    option("Open HTTPS sites", "globe", $choices.allowLocalURLOpen)
                    if let mode {
                        option(mode.allowsMutation ? "Skip prompts for reads & safe edits" : "Skip read prompts",
                               "checkmark.shield", $choices.allowSessionSafeDesktop)
                    }
                }
                Divider()
            }
            option("Speak replies", "speaker.wave.2", $spoken)
            if case let .supported(_, host, _, kind, _) = capability {
                option("Stream audio to \(kind.displayName)", "mic", $choices.allowRemoteRealtimeAudio)
                Text(host).font(Theme.caption).foregroundStyle(Theme.secondary)
            }

            let missing = readiness.missingForLive(drive: drive, camera: choices.allowLiveCameraFrames)
            if let issue {
                warning(issue)
            } else if !missing.isEmpty {
                HStack {
                    warning(missing.joined(separator: ", "))
                    Spacer()
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("Settings", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
                    .help("Open Privacy & Security")
                }
            }

            HStack(spacing: Theme.Live.sectionSpacing) {
                if let practice, model.isComputerUseOn {
                    Menu {
                        ForEach(["Describe this window", "Open Calculator", "List open tabs"], id: \.self) { prompt in
                            Button(prompt) { practice(prompt) }
                        }
                    } label: { Label("Try", systemImage: "sparkles") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .clickable()
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(drive ? "Start Drive" : "Start Live") {
                    guard issue == nil else { return }
                    if !drive && model.isComputerUseOn { savedMode = mode?.rawValue ?? "chat" }
                    let grants = choices.forLiveSetup(mode: effectiveMode, computerUse: model.isComputerUseOn,
                                                      spoken: spoken, realtime: capability.isSupported)
                    model.startLive(for: agent.id, desktopMode: effectiveMode, permissions: grants)
                    started()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(issue != nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            readiness = .probeCurrent()
        }
        .onChange(of: choices.allowFullLiveDrive) {
            choices.allowLiveVisionFrames = false
            choices.allowLiveCameraFrames = false
            choices.allowLiveTriggers = false
            choices.allowArmedExternalActions = false
        }
        .onChange(of: choices.allowLiveTriggers) { choices.allowArmedExternalActions = false }
        .onChange(of: mode) { choices.allowSessionSafeDesktop = false }
        .onChange(of: capability) { choices.allowRemoteRealtimeAudio = false }
        .onChange(of: model.isComputerUseOn) { choices = LivePermissions(allowLocalAppLaunch: false) }
    }

    private func option(_ title: String, _ symbol: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) {
            Label(title, systemImage: symbol)
                .font(Theme.Conversation.detail)
                .foregroundStyle(Theme.text, Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .frame(minHeight: Theme.Live.optionHeight)
        .clickable()
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(Theme.smallDetail)
            .foregroundStyle(Theme.secondary, Theme.tint(.amber))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct LiveDrivePausedBanner: View {
    let title: String
    let detail: String?
    let canResume: Bool
    let onResume: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: canResume ? "hand.raised.fill" : "lock.fill")
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.tint(.amber))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.meta.weight(.semibold))
                    .foregroundStyle(Theme.text)
                if let detail {
                    Text(detail)
                        .font(Theme.meta)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if canResume {
                LiveActionPill(title: "Resume Drive", prominent: false, action: onResume)
            }
        }
        .padding(Theme.Live.innerPadding)
        .background(Theme.tint(.amber).opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous)
                .strokeBorder(Theme.tint(.amber).opacity(0.32), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }
}

private struct LiveArmedActionBanner: View {
    let armed: LiveArmedAction
    let onArm: () -> Void
    let onDisarm: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: armed.trigger.symbolName)
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.tint(.amber))
            VStack(alignment: .leading, spacing: 2) {
                Text(armed.isConfirmed
                    ? "Armed · \(armed.trigger.displayName) (\(armed.remainingSeconds(at: .now))s)"
                    : "Arm this for a \(armed.trigger.displayName.lowercased())?")
                    .font(Theme.meta.weight(.semibold))
                    .foregroundStyle(Theme.tint(.amber))
                // What will happen, in Muster's words; the teammate's name for it comes second.
                Text(armed.target)
                    .font(Theme.smallDetail)
                    .foregroundStyle(Theme.text)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(armed.target)
                if armed.title != armed.target {
                    Text("Called “\(armed.title)”")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if armed.isConfirmed {
                LiveActionPill(title: "Disarm", prominent: false, action: onDisarm)
            } else {
                LiveActionPill(title: "Not Now", prominent: false, action: onDisarm)
                LiveActionPill(title: "Arm", prominent: true, action: onArm)
            }
        }
        .padding(Theme.Live.innerPadding)
        .background(Theme.tint(.amber).opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous)
                .strokeBorder(Theme.tint(.amber).opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }
}

private struct LiveApprovalBanner: View {
    let activity: Activity
    let answer: (Bool) -> Void

    private var summaryText: String {
        activity.desktopConsent?.attentionSummary ?? activity.subject
    }

    private var allowLabel: String {
        if let consent = activity.desktopConsent, consent.purpose == .sendCaptureToProvider {
            return "Send"
        }
        if activity.remote != nil { return "Review" }
        if activity.kind == .picture { return "Make" }
        return [.command, .operate, .fillLogin, .fillCard, .fillAddress].contains(activity.kind) ? "Run" : "Allow"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(Theme.tint(.amber))
                    .frame(width: 6, height: 6)
                Text("Approval needed")
                    .font(Theme.meta.weight(.semibold))
                    .foregroundStyle(Theme.tint(.amber))
            }
            Text(summaryText)
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.text)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Spacer(minLength: 4)
                LiveActionPill(title: "Deny", prominent: false) { answer(false) }
                LiveActionPill(title: allowLabel, prominent: true) { answer(true) }
            }
        }
        .padding(Theme.Live.innerPadding)
        .background(Theme.tint(.amber).opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Live.innerRadius, style: .continuous)
                .strokeBorder(Theme.tint(.amber).opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }
}

private struct LiveActionPill: View {
    let title: String
    var systemImage: String? = nil
    let prominent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(Theme.Glyph.pill)
                }
                Text(title)
                    .font(Theme.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(prominent ? Theme.userText : Theme.text)
            .padding(.horizontal, Theme.Live.pillHorizontalPadding + 2)
            .frame(height: Theme.Live.controlHeight)
            .background(
                prominent
                    ? Theme.userBubble.opacity(hovering ? 0.88 : 1)
                    : (hovering ? Theme.hover : Theme.raised),
                in: Capsule()
            )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

private struct LiveIconButton: View {
    let systemImage: String
    let help: String
    let destructive: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(Theme.Glyph.dismiss)
                .foregroundStyle(destructive ? Theme.danger : Theme.secondary)
                .frame(width: 24, height: 24)
                .background(hovering ? Theme.hover : Theme.raised, in: Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(help)
        .accessibilityLabel(help)
    }
}
