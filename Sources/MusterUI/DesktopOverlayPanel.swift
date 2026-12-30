import AppKit
import MusterCore
import QuartzCore
import SwiftUI

/// Click-through, nonactivating screen overlay highlighting a verified control in Guide or Preview
/// mode (Phase 2, ADR 0050, ADR 0058). Never accepts focus or intercepts mouse events; hides on
/// display changes, staleness or emergency stop.
@MainActor
public final class DesktopOverlayPanel {
    private let model: AppModel
    private var panel: NSPanel?
    private var screenObserver: NSObjectProtocol?
    private var observationTask: Task<Void, Never>?
    private var trackingTask: Task<Void, Never>?

    public init(model: AppModel) {
        self.model = model
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Recompute or hide immediately when displays change.
                self?.refresh()
            }
        }
        startObserving()
        refresh()
    }

    public func teardown() {
        trackingTask?.cancel()
        trackingTask = nil
        observationTask?.cancel()
        observationTask = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }

    private func startObserving() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let nextTarget = withObservationTracking {
                    self.model.activeDesktopOverlay
                } onChange: {
                    // Tracked by the outer loop tick on notification below.
                }
                self.render(nextTarget)
                self.syncTracking(for: nextTarget)
                // Re-wait for next state change via withCheckedContinuation on onChange.
                await withCheckedContinuation { continuation in
                    withObservationTracking {
                        _ = self.model.activeDesktopOverlay
                    } onChange: {
                        continuation.resume()
                    }
                }
            }
        }
    }

    private func syncTracking(for overlay: DesktopOverlayTarget?) {
        trackingTask?.cancel()
        trackingTask = nil
        guard let overlay else { return }
        trackingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self,
                      let current = self.model.activeDesktopOverlay,
                      current.sessionID == overlay.sessionID else { return }

                // Hide immediately if observation aged past staleness budget.
                if Date().timeIntervalSince(current.generation.capturedAt) > DesktopBudgets.initial.observationMaxAge {
                    self.model.dismissDesktopOverlay()
                    return
                }

                let displays = Self.currentDisplayMetrics()
                guard let primaryHeight = NSScreen.screens.first?.frame.height else {
                    self.model.dismissDesktopOverlay()
                    return
                }

                // Query live window bounds off the main thread (metadata only, zero content read).
                let liveWindowBounds = await SystemAXBridge.liveWindowFrame(for: current.target)
                guard !Task.isCancelled, self.model.activeDesktopOverlay?.sessionID == current.sessionID else { return }

                let adjustedControlBounds: DesktopRect
                if let prevWin = current.windowBounds,
                   let moved = DesktopOverlayGeometry.recomputeOnWindowChange(
                       controlBounds: current.bounds,
                       previousWindow: prevWin,
                       currentWindow: liveWindowBounds
                   ) {
                    adjustedControlBounds = moved
                } else {
                    adjustedControlBounds = current.bounds
                }

                let isOccluded = Self.isRectOccluded(
                    adjustedControlBounds,
                    target: current.target,
                    targetWindowBounds: liveWindowBounds ?? current.windowBounds
                )
                let shouldHide = DesktopOverlayGeometry.shouldHide(
                    overlay: current,
                    currentGeneration: current.generation,
                    currentWindowBounds: liveWindowBounds,
                    isOccluded: isOccluded,
                    displays: displays,
                    primaryDisplayHeight: primaryHeight
                )
                if shouldHide {
                    self.model.dismissDesktopOverlay()
                    return
                }
                if adjustedControlBounds != current.bounds {
                    self.render(current, overrideBounds: adjustedControlBounds)
                }
            }
        }
    }

    public func refresh() {
        render(model.activeDesktopOverlay)
    }

    private static func currentDisplayMetrics() -> [DesktopDisplayMetrics] {
        NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return DesktopDisplayMetrics(
                displayID: id,
                frame: DesktopRect(
                    x: screen.frame.origin.x,
                    y: screen.frame.origin.y,
                    width: screen.frame.width,
                    height: screen.frame.height
                ),
                scale: screen.backingScaleFactor
            )
        }
    }

    /// Checks via documented `CGWindowListCopyWindowInfo` whether a higher z-order normal window
    /// (including another window of the SAME app, excluding Muster itself) overlaps the highlighted control rect.
    private static func isRectOccluded(
        _ controlRect: DesktopRect,
        target: DesktopTarget,
        targetWindowBounds: DesktopRect?
    ) -> Bool {
        guard target.app.processID > 0 else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let entries: [DesktopOverlayGeometry.OnScreenWindowEntry] = list.compactMap { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict) else { return nil }
            let winNum = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let layer = (entry[kCGWindowLayer as String] as? Int) ?? 0
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            return DesktopOverlayGeometry.OnScreenWindowEntry(
                windowNumber: winNum,
                ownerPID: pid,
                layer: layer,
                title: title,
                bounds: DesktopRect(x: cgRect.origin.x, y: cgRect.origin.y, width: cgRect.width, height: cgRect.height)
            )
        }
        return DesktopOverlayGeometry.isOccluded(
            controlRect: controlRect,
            target: target,
            targetWindowBounds: targetWindowBounds,
            onScreenWindows: entries,
            excludedPID: ProcessInfo.processInfo.processIdentifier
        )
    }

    private func render(_ overlay: DesktopOverlayTarget?, overrideBounds: DesktopRect? = nil) {
        guard let overlay,
              let agent = model.agent(overlay.agentID),
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            panel?.orderOut(nil)
            return
        }

        let displays = Self.currentDisplayMetrics()
        guard let rect = DesktopOverlayGeometry.appKitRect(
            for: overrideBounds ?? overlay.bounds,
            displays: displays,
            primaryDisplayHeight: primaryHeight
        ) else {
            panel?.orderOut(nil)
            return
        }

        let pad = Theme.DesktopOverlay.pad
        let calloutHeight = Theme.DesktopOverlay.calloutHeight
        let frame = NSRect(
            x: rect.x - pad,
            y: rect.y - pad - calloutHeight,
            width: max(rect.width + pad * 2, Theme.DesktopOverlay.minPanelWidth),
            height: rect.height + pad * 2 + calloutHeight
        )

        let panel = panel ?? makePanel()
        panel.contentView = NSHostingView(
            rootView: DesktopOverlayView(
                overlay: overlay,
                agent: agent,
                highlightSize: CGSize(width: rect.width, height: rect.height),
                pad: pad
            )
        )
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        return panel
    }
}

/// Visual content of the Guide/Preview highlight ring and teammate callout. Public for snapshots.
public struct DesktopOverlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let overlay: DesktopOverlayTarget
    public let agent: Agent
    public let highlightSize: CGSize
    public let pad: CGFloat

    public init(
        overlay: DesktopOverlayTarget,
        agent: Agent,
        highlightSize: CGSize,
        pad: CGFloat? = nil
    ) {
        self.overlay = overlay
        self.agent = agent
        self.highlightSize = highlightSize
        self.pad = pad ?? Theme.DesktopOverlay.pad
    }

    public var body: some View {
        let tint = Theme.tint(agent.tint)
        VStack(alignment: .leading, spacing: Theme.DesktopOverlay.stackSpacing) {
            ZStack {
                if !reduceMotion && !LayerMotion.drawnInstead {
                    OverlayPulseRing(color: tint, cornerRadius: Theme.DesktopOverlay.ringRadius)
                }
                RoundedRectangle(cornerRadius: Theme.DesktopOverlay.ringRadius, style: .continuous)
                    .strokeBorder(tint, lineWidth: Theme.DesktopOverlay.ringLineWidth)
                    .background(
                        tint.opacity(Theme.DesktopOverlay.ringFillOpacity),
                        in: RoundedRectangle(cornerRadius: Theme.DesktopOverlay.ringRadius, style: .continuous)
                    )
            }
            .frame(width: highlightSize.width + pad, height: highlightSize.height + pad)

            HStack(spacing: Theme.DesktopOverlay.calloutSpacing) {
                AgentAvatar(agent: agent, size: Theme.DesktopOverlay.avatarSize, mood: .idle)
                VStack(alignment: .leading, spacing: Theme.DesktopOverlay.calloutTextSpacing) {
                    HStack(spacing: Theme.DesktopOverlay.badgeSpacing) {
                        Text(overlay.mode.displayName)
                            .font(Theme.tag)
                            .foregroundStyle(tint)
                        if overlay.conditional {
                            Text("Conditional")
                                .font(Theme.tag)
                                .foregroundStyle(Theme.tint(.amber))
                        }
                        Text(overlay.target.app.appName)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                    Text(calloutSummary)
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, Theme.DesktopOverlay.calloutHorizontalPadding)
            .padding(.vertical, Theme.DesktopOverlay.calloutVerticalPadding)
            .background(Theme.composer, in: RoundedRectangle(cornerRadius: Theme.DesktopOverlay.calloutRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.DesktopOverlay.calloutRadius, style: .continuous)
                    .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
            )
            .shadow(
                color: .black.opacity(Theme.DesktopOverlay.shadowOpacity),
                radius: Theme.DesktopOverlay.shadowRadius,
                y: Theme.DesktopOverlay.shadowY
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, pad / 2)
        .padding(.top, pad / 2)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(overlay.mode.displayName): \(calloutSummary)")
    }

    private var calloutSummary: String {
        if let proposed = overlay.proposedValue, !proposed.isEmpty {
            return "\(overlay.caption) → “\(proposed)”"
        }
        return overlay.caption
    }
}

/// Core Animation pulsing border layer (ADR 0050: zero SwiftUI clock/TimelineView).
private struct OverlayPulseRing: NSViewRepresentable {
    let color: Color
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> PulseRingLayerView {
        let view = PulseRingLayerView()
        view.configure(color: NSColor(color), cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ nsView: PulseRingLayerView, context: Context) {
        nsView.configure(color: NSColor(color), cornerRadius: cornerRadius)
    }
}

private final class PulseRingLayerView: NSView {
    private let ringLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        ringLayer.fillColor = NSColor.clear.cgColor
        ringLayer.lineWidth = Theme.DesktopOverlay.pulseLineWidth
        layer?.addSublayer(ringLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        ringLayer.frame = bounds
        ringLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: cornerRadiusValue, cornerHeight: cornerRadiusValue, transform: nil)
    }

    private var cornerRadiusValue: CGFloat = 10

    func configure(color: NSColor, cornerRadius: CGFloat) {
        cornerRadiusValue = cornerRadius
        ringLayer.strokeColor = color.withAlphaComponent(0.55).cgColor
        if ringLayer.animation(forKey: "muster.overlay.pulse") == nil {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.25
            pulse.toValue = 0.85
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ringLayer.add(pulse, forKey: "muster.overlay.pulse")
        }
        needsLayout = true
    }
}

// MARK: Global + local emergency stop monitor (Esc ×2 and ⌘⇧.)

/// Registers global and local key monitors ONLY while at least one desktop or Live session is active.
/// Detects both double-tap Escape and `⌘⇧.` while ignoring key repeats and never reading or logging
/// typed characters (Phase 2, ADR 0060/0061).
@MainActor
public final class DesktopEmergencyStopMonitor {
    private let model: AppModel
    private var detector = EmergencyStopDetector()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var observationTask: Task<Void, Never>?

    public init(model: AppModel) {
        self.model = model
        startObserving()
        syncMonitors()
    }

    public func teardown() {
        observationTask?.cancel()
        observationTask = nil
        unregisterMonitors()
    }

    private func startObserving() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.syncMonitors()
                await withCheckedContinuation { continuation in
                    withObservationTracking {
                        _ = self.model.hasActiveDesktopSessions
                    } onChange: {
                        continuation.resume()
                    }
                }
            }
        }
    }

    private func syncMonitors() {
        if model.hasActiveDesktopSessions {
            registerMonitorsIfNeeded()
        } else {
            unregisterMonitors()
        }
    }

    private func registerMonitorsIfNeeded() {
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Esc ×2 and ⌘⇧. are the person's stops; a teammate pressing keys in an app is not.
                guard !event.isFromDrive else { return }
                let keyCode = event.keyCode
                let isRepeat = event.isARepeat
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                Task { @MainActor [weak self] in
                    self?.handleKeyDown(keyCode: keyCode, isRepeat: isRepeat, modifiers: mods)
                }
            }
        }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard !event.isFromDrive else { return event }
                let keyCode = event.keyCode
                let isRepeat = event.isARepeat
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                MainActor.assumeIsolated {
                    self?.handleKeyDown(keyCode: keyCode, isRepeat: isRepeat, modifiers: mods)
                }
                return event
            }
        }
    }

    private func unregisterMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        detector.reset()
    }

    private func handleKeyDown(keyCode: UInt16, isRepeat: Bool, modifiers: NSEvent.ModifierFlags) {
        guard model.hasActiveDesktopSessions else {
            unregisterMonitors()
            return
        }
        if let trigger = detector.recordKeyDown(
            keyCode: keyCode,
            isRepeat: isRepeat,
            hasCommand: modifiers.contains(.command),
            hasShift: modifiers.contains(.shift),
            hasOption: modifiers.contains(.option),
            hasControl: modifiers.contains(.control),
            at: .now
        ) {
            model.emergencyStopDesktopSessions(reason: trigger.reason)
            unregisterMonitors()
        }
    }
}
