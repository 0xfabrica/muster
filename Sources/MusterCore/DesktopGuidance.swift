import Foundation

/// Geometry, overlay state and double-Escape emergency stop detector for Guide and Preview
/// (Phase 2, ADR 0058). Pure logic in `MusterCore` so placement across mixed displays,
/// window movement, occlusion, staleness and held Escape keys are tested offline.

// MARK: Overlay target and display geometry

/// Verified target highlighted by the click-through overlay during Guide or Preview.
public struct DesktopOverlayTarget: Equatable, Sendable {
    public var sessionID: UUID
    public var agentID: UUID
    public var mode: DesktopMode
    public var target: DesktopTarget
    public var generation: DesktopSnapshotGeneration
    public var controlRef: String
    public var controlLabel: String
    public var bounds: DesktopRect
    public var windowBounds: DesktopRect?
    public var proposedValue: String?
    public var caption: String
    public var conditional: Bool

    public init(
        sessionID: UUID = UUID(),
        agentID: UUID,
        mode: DesktopMode,
        target: DesktopTarget,
        generation: DesktopSnapshotGeneration,
        controlRef: String,
        controlLabel: String,
        bounds: DesktopRect,
        windowBounds: DesktopRect? = nil,
        proposedValue: String? = nil,
        caption: String,
        conditional: Bool = false
    ) {
        self.sessionID = sessionID
        self.agentID = agentID
        self.mode = mode
        self.target = target
        self.generation = generation
        self.controlRef = controlRef
        self.controlLabel = controlLabel
        self.bounds = bounds
        self.windowBounds = windowBounds
        self.proposedValue = proposedValue
        self.caption = caption
        self.conditional = conditional
    }
}

/// Metrics of one macOS display in AppKit screen coordinates (bottom-left origin).
public struct DesktopDisplayMetrics: Equatable, Sendable {
    public var displayID: UInt32
    public var frame: DesktopRect
    public var scale: Double

    public init(displayID: UInt32, frame: DesktopRect, scale: Double) {
        self.displayID = displayID
        self.frame = frame
        self.scale = max(1.0, scale)
    }
}

/// Pure coordinate conversion, mixed-scale snapping and staleness/occlusion hiding for overlays.
public enum DesktopOverlayGeometry {
    /// Converts a macOS Accessibility top-left rectangle into AppKit bottom-left screen coordinates,
    /// snapping edges to the target display's backing scale. Returns `nil` when degenerate or off all displays.
    public static func appKitRect(
        for axRect: DesktopRect,
        displays: [DesktopDisplayMetrics],
        primaryDisplayHeight: Double
    ) -> DesktopRect? {
        guard axRect.width > 0, axRect.height > 0, primaryDisplayHeight > 0, !displays.isEmpty else {
            return nil
        }
        let convertedY = primaryDisplayHeight - axRect.y - axRect.height
        let candidate = DesktopRect(
            x: axRect.x,
            y: convertedY,
            width: axRect.width,
            height: axRect.height,
            displayID: axRect.displayID,
            scale: axRect.scale
        )
        let matchingDisplay = displays.first(where: { display in
            if let preferredID = axRect.displayID, display.displayID == preferredID {
                return intersects(candidate, display.frame)
            }
            return false
        }) ?? displays.first(where: { intersects(candidate, $0.frame) })

        guard let display = matchingDisplay else { return nil }
        let scale = display.scale
        func snap(_ value: Double) -> Double { (value * scale).rounded() / scale }
        return DesktopRect(
            x: snap(candidate.x),
            y: snap(candidate.y),
            width: max(1.0 / scale, snap(candidate.width)),
            height: max(1.0 / scale, snap(candidate.height)),
            displayID: display.displayID,
            scale: scale
        )
    }

    /// Recomputes control bounds when a window translates cleanly without resizing.
    /// Returns `nil` (signal to hide the overlay) if the window resized or closed.
    public static func recomputeOnWindowChange(
        controlBounds: DesktopRect,
        previousWindow: DesktopRect,
        currentWindow: DesktopRect?
    ) -> DesktopRect? {
        guard let currentWindow else { return nil }
        let widthDelta = abs(currentWindow.width - previousWindow.width)
        let heightDelta = abs(currentWindow.height - previousWindow.height)
        guard widthDelta < 0.5, heightDelta < 0.5 else {
            // Resizing can reflow controls; hide until a fresh observation verifies bounds.
            return nil
        }
        let dx = currentWindow.x - previousWindow.x
        let dy = currentWindow.y - previousWindow.y
        return DesktopRect(
            x: controlBounds.x + dx,
            y: controlBounds.y + dy,
            width: controlBounds.width,
            height: controlBounds.height,
            displayID: currentWindow.displayID ?? controlBounds.displayID,
            scale: currentWindow.scale ?? controlBounds.scale
        )
    }

    /// Whether the overlay must be hidden due to occlusion, staleness, closed/resized window or display change.
    public static func shouldHide(
        overlay: DesktopOverlayTarget,
        currentGeneration: DesktopSnapshotGeneration?,
        currentWindowBounds: DesktopRect?,
        isOccluded: Bool,
        displays: [DesktopDisplayMetrics],
        primaryDisplayHeight: Double
    ) -> Bool {
        if isOccluded { return true }
        guard currentGeneration == overlay.generation else { return true }
        if let previousWindow = overlay.windowBounds {
            guard let moved = recomputeOnWindowChange(
                controlBounds: overlay.bounds,
                previousWindow: previousWindow,
                currentWindow: currentWindowBounds
            ) else { return true }
            return appKitRect(for: moved, displays: displays, primaryDisplayHeight: primaryDisplayHeight) == nil
        }
        if let currentWindowBounds, !intersects(overlay.bounds, currentWindowBounds) {
            return true
        }
        return appKitRect(for: overlay.bounds, displays: displays, primaryDisplayHeight: primaryDisplayHeight) == nil
    }

    public static func intersects(_ a: DesktopRect, _ b: DesktopRect) -> Bool {
        let ax2 = a.x + a.width
        let ay2 = a.y + a.height
        let bx2 = b.x + b.width
        let by2 = b.y + b.height
        return a.x < bx2 && ax2 > b.x && a.y < by2 && ay2 > b.y
    }

    /// Front-to-back window entry from `CGWindowListCopyWindowInfo` for testable occlusion checks.
    public struct OnScreenWindowEntry: Equatable, Sendable {
        public var windowNumber: UInt32
        public var ownerPID: Int32
        public var layer: Int
        public var title: String
        public var bounds: DesktopRect

        public init(windowNumber: UInt32, ownerPID: Int32, layer: Int = 0, title: String = "", bounds: DesktopRect) {
            self.windowNumber = windowNumber
            self.ownerPID = ownerPID
            self.layer = layer
            self.title = title
            self.bounds = bounds
        }
    }

    /// Returns true if any higher z-order normal window — including another window belonging to the
    /// SAME app — overlaps `controlRect` above the target window (Phase 2).
    public static func isOccluded(
        controlRect: DesktopRect,
        target: DesktopTarget,
        targetWindowBounds: DesktopRect?,
        onScreenWindows: [OnScreenWindowEntry],
        excludedPID: Int32
    ) -> Bool {
        guard target.app.processID > 0 else { return false }
        let numericTargetID = UInt32(target.window.windowID)

        for entry in onScreenWindows {
            if entry.ownerPID == excludedPID { continue }
            guard entry.layer == 0 else { continue }

            // Stop ONLY when we reach the EXACT target window (not merely any window with the same PID!).
            if entry.ownerPID == target.app.processID {
                if let numericTargetID, entry.windowNumber == numericTargetID {
                    return false
                }
                if let targetWindowBounds {
                    let sameFrame = abs(entry.bounds.x - targetWindowBounds.x) <= 6
                        && abs(entry.bounds.y - targetWindowBounds.y) <= 6
                        && abs(entry.bounds.width - targetWindowBounds.width) <= 6
                        && abs(entry.bounds.height - targetWindowBounds.height) <= 6
                    if sameFrame && (entry.title.isEmpty || entry.title == target.window.title) {
                        return false
                    }
                } else if !entry.title.isEmpty && entry.title == target.window.title {
                    return false
                }
            }

            if intersects(controlRect, entry.bounds) {
                return true
            }
        }
        return false
    }
}

// MARK: Double-Escape emergency stop detector

/// Detects two distinct Escape key presses within `windowSeconds` (default 1.0 s), ignoring key repeats.
/// Never stores or logs key characters or other keycodes (Phase 2).
public struct DoubleEscapeDetector: Equatable, Sendable {
    public static let escapeKeyCode: UInt16 = 53
    public static let defaultWindow: TimeInterval = 1.0

    public let window: TimeInterval
    private var lastEscapeAt: Date?

    public init(window: TimeInterval = DoubleEscapeDetector.defaultWindow) {
        self.window = window
    }

    /// Processes a raw keyDown event. Returns `true` only on the second non-repeat Escape press within `window`.
    public mutating func recordKeyDown(keyCode: UInt16, isRepeat: Bool, at now: Date) -> Bool {
        if isRepeat {
            // Held Escape key must never trigger an emergency stop.
            return false
        }
        guard keyCode == Self.escapeKeyCode else {
            lastEscapeAt = nil
            return false
        }
        if let previous = lastEscapeAt {
            let elapsed = now.timeIntervalSince(previous)
            if elapsed >= 0, elapsed <= window {
                lastEscapeAt = nil
                return true
            }
        }
        lastEscapeAt = now
        return false
    }

    public mutating func reset() {
        lastEscapeAt = nil
    }
}

// MARK: Combined emergency stop detector (Esc ×2 and ⌘⇧.)

/// Which emergency shortcut stopped the active desktop or Live session.
public enum EmergencyStopTrigger: Equatable, Sendable {
    case doubleEscape
    case commandShiftPeriod

    public var reason: String {
        switch self {
        case .doubleEscape: "Emergency stop (Esc ×2)"
        case .commandShiftPeriod: "Emergency stop (⌘⇧.)"
        }
    }
}

/// Detects either double-tap Escape or `⌘⇧.` anywhere on macOS while ignoring key repeats
/// and never storing or logging typed characters.
public struct EmergencyStopDetector: Equatable, Sendable {
    /// macOS ANSI virtual keycode for `.` (`kVK_ANSI_Period`).
    public static let periodKeyCode: UInt16 = 47

    private var doubleEscape: DoubleEscapeDetector

    public init(escapeWindow: TimeInterval = DoubleEscapeDetector.defaultWindow) {
        self.doubleEscape = DoubleEscapeDetector(window: escapeWindow)
    }

    /// Processes a raw keyDown event. Returns the matching trigger on `⌘⇧.` (without Option/Control)
    /// or on the second non-repeat Escape press within the configured window.
    public mutating func recordKeyDown(
        keyCode: UInt16,
        isRepeat: Bool,
        hasCommand: Bool = false,
        hasShift: Bool = false,
        hasOption: Bool = false,
        hasControl: Bool = false,
        at now: Date
    ) -> EmergencyStopTrigger? {
        if isRepeat { return nil }
        if keyCode == Self.periodKeyCode, hasCommand, hasShift, !hasOption, !hasControl {
            doubleEscape.reset()
            return .commandShiftPeriod
        }
        if !hasCommand, !hasShift, !hasOption, !hasControl,
           doubleEscape.recordKeyDown(keyCode: keyCode, isRepeat: false, at: now) {
            return .doubleEscape
        }
        if keyCode != DoubleEscapeDetector.escapeKeyCode {
            doubleEscape.reset()
        }
        return nil
    }

    public mutating func reset() {
        doubleEscape.reset()
    }
}
