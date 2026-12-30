import AppKit
import CoreGraphics
import MusterCore
import SwiftUI

/// Non-activating, click-through visual cursor halo + teammate badge rendered on screen while
/// Full Live / Drive moves or clicks the physical cursor (Spec 0006, ADR 0061).
@MainActor
public final class DriveCursorOverlayPanel {
    private let model: AppModel
    private var panel: NSPanel?
    private var observationTask: Task<Void, Never>?

    public init(model: AppModel) {
        self.model = model
        startObserving()
        render(model.activeDriveCursor)
    }

    public func teardown() {
        observationTask?.cancel()
        observationTask = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func startObserving() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let next = withObservationTracking {
                    self.model.activeDriveCursor
                } onChange: {}
                self.render(next)
                await withCheckedContinuation { continuation in
                    withObservationTracking {
                        _ = self.model.activeDriveCursor
                    } onChange: {
                        continuation.resume()
                    }
                }
            }
        }
    }

    private func render(_ indicator: DriveCursorIndicator?) {
        guard let indicator,
              let agent = model.agent(indicator.agentID),
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            panel?.orderOut(nil)
            return
        }
        // Convert Quartz top-left global coordinate (x, y) to AppKit bottom-left screen coordinate.
        let appKitY = primaryHeight - indicator.y
        let width: CGFloat = 180
        let height: CGFloat = 44
        let frame = NSRect(
            x: indicator.x - 16,
            y: appKitY - height + 16,
            width: width,
            height: height
        )

        let panel = panel ?? makePanel()
        panel.contentView = NSHostingView(
            rootView: DriveCursorOverlayView(indicator: indicator, agent: agent)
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
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        return panel
    }
}

/// Visual content of the synthetic Drive cursor halo and teammate action pill.
public struct DriveCursorOverlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let indicator: DriveCursorIndicator
    public let agent: Agent

    public init(indicator: DriveCursorIndicator, agent: Agent) {
        self.indicator = indicator
        self.agent = agent
    }

    public var body: some View {
        let tint = Theme.tint(agent.tint)
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .strokeBorder(tint, lineWidth: indicator.isClicking ? 3 : 2)
                    .background(tint.opacity(indicator.isClicking ? 0.28 : 0.14), in: Circle())
                    .frame(width: indicator.isClicking ? 24 : 20, height: indicator.isClicking ? 24 : 20)
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
            }
            .animation(reduceMotion ? nil : Theme.quick, value: indicator.isClicking)

            HStack(spacing: 4) {
                AgentAvatar(agent: agent, size: 16, mood: .working)
                Text(indicator.label)
                    .font(Theme.meta.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Theme.composer, in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.6), lineWidth: 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

extension NSEvent {
    /// True for input Muster posted through Drive, false for the person's own.
    var isFromDrive: Bool {
        DriveSyntheticEventTag.isSynthetic(userData: cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0)
    }
}

/// Drops every Drive click and key that reaches one of Muster's windows, so a teammate can never
/// press its own approval card, whatever moved under the pointer after the check in `AppModel`.
@MainActor
final class DriveSelfInputGuard {
    private var monitor: Any?

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp,
            .keyDown, .keyUp, .flagsChanged,
        ], handler: Self.personOnly)
    }

    /// The event when it is the person's, or `nil`, which makes AppKit drop it, when it is Drive's.
    nonisolated static func personOnly(_ event: NSEvent) -> NSEvent? {
        event.isFromDrive ? nil : event
    }

    func teardown() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// MARK: Global + local physical kill-switch monitor (ADR 0061)

/// Hands control back on real human pointer movement, clicks and key presses while Drive is engaged
/// (`AppModel.driveEngagement`). `DriveTakeoverDetector` tells them from Muster's own events.
@MainActor
public final class DriveKillSwitchMonitor {
    private let model: AppModel
    private var globalMonitor: Any?
    private var localMonitor: Any?
    // Always on, not only while Drive runs: an event posted just before Drive stopped can still arrive.
    private let selfInputGuard = DriveSelfInputGuard()
    private var observationTask: Task<Void, Never>?
    private var detector = DriveTakeoverDetector()

    public init(model: AppModel) {
        self.model = model
        startObserving()
        syncMonitors()
    }

    public func teardown() {
        observationTask?.cancel()
        observationTask = nil
        unregisterMonitors()
        selfInputGuard.teardown()
    }

    private nonisolated static func userData(of event: NSEvent) -> Int64 {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
    }

    private nonisolated static func input(of event: NSEvent) -> DriveTakeoverDetector.Input? {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: .pointerPressed
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            .pointerMoved(deltaX: event.deltaX, deltaY: event.deltaY)
        case .keyDown: .keyPressed
        default: nil
        }
    }

    private func startObserving() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.syncMonitors()
                await withCheckedContinuation { continuation in
                    withObservationTracking {
                        _ = self.model.isFullLiveDriveKillSwitchActive
                    } onChange: {
                        continuation.resume()
                    }
                }
            }
        }
    }

    private func syncMonitors() {
        if model.isFullLiveDriveKillSwitchActive {
            registerMonitorsIfNeeded()
        } else {
            unregisterMonitors()
        }
    }

    private func registerMonitorsIfNeeded() {
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .keyDown,
        ]
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                guard let input = Self.input(of: event) else { return }
                let userData = Self.userData(of: event)
                // Global monitors are called on the main thread; waiting for a later turn would
                // let Drive post more events first.
                MainActor.assumeIsolated {
                    self?.handle(input, userData: userData, inMuster: false)
                }
            }
        }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                guard let input = Self.input(of: event) else { return event }
                let userData = Self.userData(of: event)
                MainActor.assumeIsolated {
                    self?.handle(input, userData: userData, inMuster: true)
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

    private func handle(_ input: DriveTakeoverDetector.Input, userData: Int64, inMuster: Bool) {
        let counts = switch model.driveEngagement {
        case .acting, .betweenSteps: true
        // The person just pressed Arm and is about to snap their fingers: moving the hand away from
        // the mouse is not taking control, and neither is reaching for Disarm. Using another app is.
        case .armed: !inMuster && !input.isMovement
        // Typing in another app pauses Drive even before its first step.
        case .idle: input == .keyPressed && !inMuster && model.isFullLiveDriveKillSwitchActive
        }
        guard counts else {
            detector.reset()
            return
        }
        guard let reason = detector.record(input, userData: userData, at: .now) else { return }
        detector.reset()
        model.triggerDriveKillSwitch(reason: reason)
    }
}

// MARK: Click-through active-Drive screen edge glow (ADR 0050, 0061)

/// Subtle perimeter glow rendered around the active display while Full Live / Drive is actively
/// controlling the Mac. Click-through, excluded from screen capture (`sharingType = .none`),
/// Core Animation–backed (zero SwiftUI clock), respects Reduce Motion, and vanishes instantly on
/// mute, kill-switch, privacy pause, handover, or close.
@MainActor
public final class DriveScreenGlowPanel {
    private let model: AppModel
    private var panel: NSPanel?
    private var glowView: ScreenEdgeGlowNSView?
    private var observationTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?

    public init(model: AppModel) {
        self.model = model
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        startObserving()
        sync()
    }

    public func teardown() {
        observationTask?.cancel()
        observationTask = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
        glowView = nil
    }

    private func startObserving() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.sync()
                await withCheckedContinuation { continuation in
                    withObservationTracking {
                        _ = self.model.isFullLiveScreenGlowActive
                        _ = self.model.activeDriveCursor
                    } onChange: {
                        continuation.resume()
                    }
                }
            }
        }
    }

    private func sync() {
        guard model.isFullLiveScreenGlowActive,
              let session = model.liveSession,
              let agent = model.agent(session.agentID) else {
            panel?.orderOut(nil)
            return
        }
        let targetScreen: NSScreen? = {
            if let cursor = model.activeDriveCursor,
               let primaryHeight = NSScreen.screens.first?.frame.height {
                let pt = NSPoint(x: cursor.x, y: primaryHeight - cursor.y)
                if let match = NSScreen.screens.first(where: { $0.frame.contains(pt) }) {
                    return match
                }
            }
            return NSScreen.main ?? NSScreen.screens.first
        }()
        guard let screen = targetScreen else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? makePanel()
        let view = glowView ?? ScreenEdgeGlowNSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        view.configure(color: NSColor(Theme.tint(agent.tint)), animate: !reduceMotion)
        if panel.contentView !== view {
            panel.contentView = view
        }
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        self.glowView = view
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        // Excluded from ScreenCaptureKit / screenshots so the model never sees the glow itself.
        panel.sharingType = .none
        return panel
    }
}

private final class ScreenEdgeGlowNSView: NSView {
    private let borderLayer = CAShapeLayer()
    private let outerGlowLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.lineWidth = Theme.Live.screenGlowWidth
        outerGlowLayer.fillColor = NSColor.clear.cgColor
        outerGlowLayer.lineWidth = Theme.Live.screenGlowWidth * 2.5
        outerGlowLayer.shadowOpacity = 0.55
        outerGlowLayer.shadowRadius = 14
        outerGlowLayer.shadowOffset = .zero
        layer?.addSublayer(outerGlowLayer)
        layer?.addSublayer(borderLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let inset = Theme.Live.screenGlowWidth / 2
        let path = CGPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            cornerWidth: Theme.Live.screenGlowCornerRadius,
            cornerHeight: Theme.Live.screenGlowCornerRadius,
            transform: nil
        )
        borderLayer.frame = bounds
        borderLayer.path = path
        outerGlowLayer.frame = bounds
        outerGlowLayer.path = path
    }

    func configure(color: NSColor, animate: Bool) {
        borderLayer.strokeColor = color.withAlphaComponent(0.68).cgColor
        outerGlowLayer.strokeColor = color.withAlphaComponent(0.22).cgColor
        outerGlowLayer.shadowColor = color.cgColor
        if animate {
            if borderLayer.animation(forKey: "muster.drive.glow") == nil {
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = 0.55
                anim.toValue = 1.0
                anim.duration = 1.4
                anim.autoreverses = true
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                borderLayer.add(anim, forKey: "muster.drive.glow")
                outerGlowLayer.add(anim, forKey: "muster.drive.glow")
            }
        } else {
            borderLayer.removeAnimation(forKey: "muster.drive.glow")
            outerGlowLayer.removeAnimation(forKey: "muster.drive.glow")
            borderLayer.opacity = 0.78
            outerGlowLayer.opacity = 0.65
        }
        needsLayout = true
    }
}
