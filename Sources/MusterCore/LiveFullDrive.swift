import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
import Carbon.HIToolbox
@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import SoundAnalysis
import Vision
#endif

/// Clean-room Full Live / Drive primitives (Spec 0006, ADR 0061):
/// - Real CoreGraphics `CGEvent` physical input sink with `eventSourceUserData` synthetic tagging
///   so Muster's own input never false-triggers the human kill-switch.
/// - Deterministic key-combo translation and smooth cursor path planning.
/// - Sensitive-app privacy filter (password managers, Keychain, SecurityAgent).
/// - On-device sound (`SoundAnalysis` finger snap) and hand-gesture (`Vision` hand pose) triggers
///   plus explicit, single-shot, TTL-bounded Armed actions.

// MARK: Sensitive app privacy filter

/// Automatically pauses Full Live screen/camera streaming, Drive input, and trigger execution
/// whenever a password manager, Keychain, or macOS security prompt is frontmost (ADR 0025, 0061).
public enum LiveSensitiveAppFilter {
    public static let blockedBundlePrefixes: [String] = [
        "com.apple.keychainaccess",
        "com.apple.passwords",
        "com.apple.securityagent",
        "com.apple.localauthentication",
        "com.1password",
        "com.agilebits.onepassword",
        "com.agilebits.onepassword7",
        "com.bitwarden",
        "com.dashlane",
        "com.lastpass",
        "org.keepassxc",
        "com.keepassx",
        "com.enpass",
        "com.nordpass",
        "me.proton.pass",
        "com.authy",
        "com.yubico",
    ]

    public static let blockedAppNames: Set<String> = [
        "keychain access",
        "acceso a llaveros",
        "passwords",
        "contrasenas",
        "1password",
        "bitwarden",
        "dashlane",
        "lastpass",
        "keepassxc",
        "securityagent",
        "proton pass",
        "nordpass",
        "enpass",
    ]

    /// Returns a human-readable app label if the frontmost app is protected and must pause
    /// Full Live vision, Drive, and triggers; returns `nil` when safe.
    public static func sensitiveAppName(bundleID: String?, appName: String?) -> String? {
        if let bid = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bid.isEmpty {
            if blockedBundlePrefixes.contains(where: { bid == $0 || bid.hasPrefix($0 + ".") }) {
                return appName?.isEmpty == false ? appName : bid
            }
        }
        if let rawName = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            let norm = rawName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if blockedAppNames.contains(norm) || norm.contains("1password") || norm.contains("keychain") || norm.contains("bitwarden") {
                return rawName
            }
        }
        return nil
    }

    public static func sensitiveAppName(for app: DesktopAppInstance?) -> String? {
        guard let app else { return nil }
        return sensitiveAppName(bundleID: app.bundleID, appName: app.appName)
    }
}

// MARK: Focused password field

/// Knows when the person is about to type a secret in any app, not only in a password manager.
public enum LiveSecureFieldDetector {
    public struct Focus: Equatable, Sendable {
        public var role: String
        public var subrole: String?
        public var title: String?
        public var description: String?
        public var placeholder: String?

        public init(role: String, subrole: String? = nil, title: String? = nil, description: String? = nil, placeholder: String? = nil) {
            self.role = role
            self.subrole = subrole
            self.title = title
            self.description = description
            self.placeholder = placeholder
        }
    }

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// `secureInputOn` is macOS's own signal that an app is protecting the keyboard, and is enough
    /// alone: web pages often hide the focused field from Accessibility. Labels only count on text
    /// fields, so a focused "Forgot password?" link does not pause anything.
    public static func isSecure(focus: Focus?, secureInputOn: Bool) -> Bool {
#if os(macOS)
        if secureInputOn { return true }
        guard let focus else { return false }
        let isText = textRoles.contains(focus.role)
        return SystemAXBridge.isProtectedAX(
            role: focus.role, subrole: focus.subrole,
            title: isText ? focus.title : nil,
            description: isText ? focus.description : nil,
            placeholder: isText ? focus.placeholder : nil
        )
#else
        // Nothing can be looked at here, so nothing counts as safe to type in.
        true
#endif
    }

    static func isFocused(in processID: pid_t?) -> Bool {
#if os(macOS)
        if IsSecureEventInputEnabled() { return true }
        return isSecure(focus: processID.flatMap(focus(in:)), secureInputOn: false)
#else
        false
#endif
    }

#if os(macOS)
    private static func focus(in processID: pid_t) -> Focus? {
        // Drive never types in Muster, and asking our own process would wait on this thread.
        guard processID > 0, processID != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let element = SystemAXBridge.axElement(app, attribute: kAXFocusedUIElementAttribute as CFString) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard let role = SystemAXBridge.axString(element, attribute: kAXRoleAttribute as CFString) else { return nil }
        return Focus(
            role: role,
            subrole: SystemAXBridge.axString(element, attribute: kAXSubroleAttribute as CFString),
            title: SystemAXBridge.axString(element, attribute: kAXTitleAttribute as CFString),
            description: SystemAXBridge.axString(element, attribute: kAXDescriptionAttribute as CFString),
            placeholder: SystemAXBridge.axString(element, attribute: kAXPlaceholderValueAttribute as CFString)
        )
    }
#endif
}

// MARK: Terminals

/// Typing in a terminal runs commands outside the sandbox and without a card, which is what
/// `run_command` is for (ADR 0006). Only a teammate with full access may.
public enum DriveTerminalFilter {
    private static let bundleIDs: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
        "com.apple.scripteditor2",
    ]
    private static let names: Set<String> = [
        "terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "wezterm", "hyper", "tabby",
        "script editor", "editor de scripts",
    ]

    public static func isTerminal(_ app: DesktopAppInstance?) -> Bool {
        guard let app else { return false }
        if let id = app.bundleID?.lowercased(), bundleIDs.contains(id) || id.hasPrefix("dev.warp.") { return true }
        return names.contains(app.appName.lowercased())
    }
}

// MARK: Muster's own windows

/// Drive never acts on Muster itself: a teammate that could press Allow on its own approval card,
/// or change its own permissions, would have no approvals at all (ADR 0024, 0061).
public enum DriveSelfProtection {
    static let refusal = "Drive never acts on Muster itself. Only the person can use Muster's windows; open the app you need first."

    @MainActor public static func isOwnWindow(x: Double, y: Double) -> Bool {
#if os(macOS)
        guard let app = NSApp, let primary = NSScreen.screens.first else { return false }
        let point = NSPoint(x: x, y: primary.frame.height - y)
        // The topmost window that would take the click, looking through our click-through overlays
        // (the Drive cursor halo always sits right under the pointer).
        var above = 0
        for _ in 0..<8 {
            let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: above)
            guard number > 0, let window = app.window(withWindowNumber: number) else { return false }
            if !window.ignoresMouseEvents { return true }
            above = number
        }
        return false
#else
        false
#endif
    }

    @MainActor public static func hasKeyWindow() -> Bool {
#if os(macOS)
        NSApp?.keyWindow != nil
#else
        false
#endif
    }

    static func isMuster(_ app: DesktopAppInstance?) -> Bool {
        guard let app else { return false }
        if let own = Bundle.main.bundleIdentifier, app.bundleID?.caseInsensitiveCompare(own) == .orderedSame { return true }
        return app.appName.caseInsensitiveCompare("Muster") == .orderedSame
    }
}

// MARK: Drive cursor motion & key-combo planner

public enum DriveMotionPlanner {
    /// Produces a short, interruptible sequence of pointer moves from `start` to `end`.
    /// When `smooth` is false (e.g. Reduce Motion) or the distance is tiny, jumps in one step.
    public static func interpolatedMoves(
        from start: (x: Double, y: Double),
        to end: (x: Double, y: Double),
        steps: Int = 4,
        smooth: Bool = true
    ) -> [DriveInputEvent] {
        guard end.x.isFinite, end.y.isFinite else { return [] }
        let clampedSteps = smooth ? max(1, min(steps, 16)) : 1
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        if clampedSteps == 1 || !start.x.isFinite || !start.y.isFinite || distance < 12 {
            return [.mouseMove(x: end.x, y: end.y)]
        }
        var events: [DriveInputEvent] = []
        events.reserveCapacity(clampedSteps)
        for i in 1...clampedSteps {
            let t = Double(i) / Double(clampedSteps)
            // Ease-out cubic for natural deceleration without overshoot.
            let eased = 1.0 - pow(1.0 - t, 3.0)
            events.append(.mouseMove(x: start.x + dx * eased, y: start.y + dy * eased))
        }
        return events
    }

    /// Builds a complete click or double-click sequence with optional smooth approach.
    public static func clickSequence(
        from start: (x: Double, y: Double)?,
        at point: (x: Double, y: Double),
        button: String = "left",
        clicks: Int = 1,
        smooth: Bool = true
    ) -> [DriveInputEvent] {
        guard point.x.isFinite, point.y.isFinite else { return [] }
        var events: [DriveInputEvent] = []
        if let start {
            events.append(contentsOf: interpolatedMoves(from: start, to: point, steps: 3, smooth: smooth))
        } else {
            events.append(.mouseMove(x: point.x, y: point.y))
        }
        let repeatCount = max(1, min(clicks, 3))
        let isRight = button.lowercased() == "right"
        for _ in 0..<repeatCount {
            if isRight {
                events.append(.rightMouseDown(x: point.x, y: point.y))
                events.append(.rightMouseUp(x: point.x, y: point.y))
            } else {
                events.append(.mouseDown(x: point.x, y: point.y))
                events.append(.mouseUp(x: point.x, y: point.y))
            }
        }
        return events
    }

    /// Builds an interruptible drag sequence (`mouseMove` -> `mouseDown` -> `mouseDrag` steps -> `mouseUp`).
    public static func dragSequence(
        from start: (x: Double, y: Double),
        to end: (x: Double, y: Double),
        steps: Int = 8
    ) -> [DriveInputEvent] {
        guard start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else { return [] }
        let n = max(2, min(steps, 20))
        var events: [DriveInputEvent] = [
            .mouseMove(x: start.x, y: start.y),
            .mouseDown(x: start.x, y: start.y),
        ]
        for i in 1...n {
            let t = Double(i) / Double(n)
            events.append(.mouseDrag(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            ))
        }
        events.append(.mouseUp(x: end.x, y: end.y))
        return events
    }
}

/// Parses human-readable shortcut strings like `"cmd+l"`, `"cmd+shift+n"`, `"return"`, `"escape"`
/// into balanced `[DriveInputEvent]` virtual key sequences for macOS HID keycodes.
public enum DriveKeyCombo {
    // macOS ANSI virtual keycodes (Carbon HIToolbox Events.h standard constants).
    private static let modifierCodes: [String: UInt16] = [
        "cmd": 55, "command": 55, "meta": 55, "⌘": 55,
        "shift": 56, "⇧": 56,
        "opt": 58, "option": 58, "alt": 58, "⌥": 58,
        "ctrl": 59, "control": 59, "⌃": 59,
    ]

    private static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "backspace": 51, "delete": 51, "escape": 53, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// Parses a shortcut expression (e.g. `"cmd+shift+t"`, `"return"`) into balanced modifier
    /// down -> keyPress -> modifier up events. Returns `nil` for unknown or empty expressions.
    public static func events(for combo: String) -> [DriveInputEvent]? {
        let parts = combo
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }

        var mods: [UInt16] = []
        var primaryKey: UInt16?
        for part in parts {
            if let mod = modifierCodes[part] {
                if !mods.contains(mod) { mods.append(mod) }
            } else if let key = keyCodes[part] {
                guard primaryKey == nil else { return nil }
                primaryKey = key
            } else {
                return nil
            }
        }
        guard let key = primaryKey else { return nil }
        var seq: [DriveInputEvent] = mods.map { .modifierDown(keyCode: $0) }
        seq.append(.keyPress(keyCode: key))
        seq.append(contentsOf: mods.reversed().map { .modifierUp(keyCode: $0) })
        return seq
    }

    /// Escape, Tab, arrows, Home, End and Page Up/Down, without modifiers.
    private static let movingKeys: Set<UInt16> = [53, 48, 123, 124, 125, 126, 115, 119, 116, 121]

    /// True for input that scrolls, moves the pointer or changes focus and cannot submit anything.
    static func onlyMovesAround(_ event: DriveInputEvent) -> Bool {
        switch event {
        case .mouseMove, .scroll: true
        case let .keyPress(code): movingKeys.contains(code)
        case .modifierDown, .modifierUp, .mouseDown, .mouseDrag, .mouseUp, .rightMouseDown, .rightMouseUp, .typeText: false
        }
    }

    /// Says what a sequence does, from its events alone ("Press ⇧⌘D", "Click at (200, 140)").
    static func describe(_ events: [DriveInputEvent]) -> String {
        var modifiers: Set<UInt16> = []
        var parts: [String] = []
        for event in events {
            switch event {
            case let .modifierDown(code): modifiers.insert(code)
            case let .modifierUp(code): modifiers.remove(code)
            case let .keyPress(code):
                let held = [(59, "⌃"), (58, "⌥"), (56, "⇧"), (55, "⌘")].filter { modifiers.contains($0.0) }.map(\.1).joined()
                let name = keyCodes.filter { $0.value == code }.map(\.key).max { ($0.count, $0) < ($1.count, $1) } ?? "key \(code)"
                parts.append("Press \(held)\(name.count == 1 ? name.uppercased() : name.capitalized)")
            case let .mouseDown(x, y): parts.append("Click at (\(Int(x)), \(Int(y)))")
            case let .rightMouseDown(x, y): parts.append("Right-click at (\(Int(x)), \(Int(y)))")
            case let .typeText(text): parts.append("Type “\(text)”")
            case .scroll: parts.append("Scroll")
            case .mouseMove, .mouseDrag, .mouseUp, .rightMouseUp: break
            }
        }
        return parts.isEmpty ? "Move the pointer" : parts.joined(separator: ", then ")
    }

    /// Splits typed text into small interruptible `.typeText` chunks so a human kill-switch
    /// halts long typing mid-sentence cleanly.
    public static func typingEvents(for text: String, chunkSize: Int = 8) -> [DriveInputEvent] {
        guard !text.isEmpty else { return [] }
        let capped = String(text.prefix(1_000))
        var result: [DriveInputEvent] = []
        var idx = capped.startIndex
        let size = max(1, chunkSize)
        while idx < capped.endIndex {
            let next = capped.index(idx, offsetBy: size, limitedBy: capped.endIndex) ?? capped.endIndex
            result.append(.typeText(String(capped[idx..<next])))
            idx = next
        }
        return result
    }
}

// MARK: Real CoreGraphics CGEvent Drive sink (clean-room public macOS API)

/// Counts quick presses on one spot, as a real mouse does. Apps read the number from the event:
/// without it a double click arrives as two single ones.
struct DriveClickCounter: Equatable, Sendable {
    private var button: DriveInputEvent?
    private var count: Int64 = 0
    private var lastPressAt: Date?

    /// The click number to stamp on this press and on its release.
    mutating func press(_ event: DriveInputEvent, at now: Date, interval: TimeInterval) -> Int64 {
        let again = event == button && lastPressAt.map { now.timeIntervalSince($0) <= interval } == true
        count = again ? min(count + 1, 3) : 1
        button = event
        lastPressAt = now
        return count
    }

    var current: Int64 { max(1, count) }
}

#if os(macOS)
/// Real physical macOS pointer/keyboard sink backed by `CoreGraphics.CGEvent`.
/// Stamps EVERY posted `CGEvent` with `DriveSyntheticEventTag.musterMagic` in
/// `CGEventField.eventSourceUserData` so `DriveKillSwitchMonitor` distinguishes Muster's own
/// synthetic events from real human mouse/keyboard takeover (ADR 0061).
public final class CGEventDriveInputSink: DriveInputSink, @unchecked Sendable {
    private let lock = NSLock()
    private var activeModifierFlags: CGEventFlags = []
    private var clicks = DriveClickCounter()
    private let interEventDelayNanoseconds: UInt64

    public init(interEventDelayNanoseconds: UInt64 = 5_000_000) {
        self.interEventDelayNanoseconds = interEventDelayNanoseconds
    }

    public func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func currentForegroundTarget() -> DesktopTarget? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let app = DesktopAppInstance(
            appName: front.localizedName ?? front.bundleIdentifier ?? "App",
            bundleID: front.bundleIdentifier,
            processID: front.processIdentifier
        )
        let window = DesktopWindowID(windowID: "front", title: app.appName, documentIdentity: nil)
        return DesktopTarget(app: app, window: window)
    }

    /// Current pointer position in Quartz global display coordinates (top-left origin).
    public static func currentCursorPoint() -> (x: Double, y: Double)? {
        guard let loc = CGEvent(source: nil)?.location else { return nil }
        return (Double(loc.x), Double(loc.y))
    }

    public func post(_ event: DriveInputEvent) async throws {
        // Forget the modifier even if its release cannot be posted, or every later event, in any
        // session, would carry it: a click would become a ⌘-click.
        if case let .modifierUp(keyCode) = event {
            lock.withLock { _ = activeModifierFlags.remove(Self.flag(for: keyCode)) }
        }
        guard isAccessibilityTrusted() else {
            throw DesktopError.failed("Accessibility permission is required for physical Drive input.")
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let clickNumber = lock.withLock { () -> Int64 in
            switch event {
            case .mouseDown, .rightMouseDown: clicks.press(event, at: .now, interval: NSEvent.doubleClickInterval)
            default: clicks.current
            }
        }
        switch event {
        case let .modifierDown(keyCode):
            let flag = Self.flag(for: keyCode)
            let flags = lock.withLock { () -> CGEventFlags in
                activeModifierFlags.insert(flag)
                return activeModifierFlags
            }
            if let ev = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
                ev.flags = flags
                stampAndPost(ev)
            }

        case let .modifierUp(keyCode):
            let flag = Self.flag(for: keyCode)
            let flags = lock.withLock { () -> CGEventFlags in
                activeModifierFlags.remove(flag)
                return activeModifierFlags
            }
            if let ev = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                ev.flags = flags
                stampAndPost(ev)
            }

        case let .mouseMove(x, y):
            if let ev = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left) {
                stampAndPost(ev)
            }

        case let .mouseDown(x, y):
            if let ev = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left) {
                ev.setIntegerValueField(.mouseEventClickState, value: clickNumber)
                ev.flags = lock.withLock { activeModifierFlags }
                stampAndPost(ev)
            }

        case let .mouseDrag(x, y):
            if let ev = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left) {
                ev.setIntegerValueField(.mouseEventClickState, value: clickNumber)
                ev.flags = lock.withLock { activeModifierFlags }
                stampAndPost(ev)
            }

        case let .mouseUp(x, y):
            if let ev = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left) {
                ev.setIntegerValueField(.mouseEventClickState, value: clickNumber)
                ev.flags = lock.withLock { activeModifierFlags }
                stampAndPost(ev)
            }

        case let .rightMouseDown(x, y):
            if let ev = CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .right) {
                ev.setIntegerValueField(.mouseEventClickState, value: clickNumber)
                ev.flags = lock.withLock { activeModifierFlags }
                stampAndPost(ev)
            }

        case let .rightMouseUp(x, y):
            if let ev = CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .right) {
                ev.setIntegerValueField(.mouseEventClickState, value: clickNumber)
                ev.flags = lock.withLock { activeModifierFlags }
                stampAndPost(ev)
            }

        case let .scroll(x, y, deltaX, deltaY):
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left) {
                stampAndPost(move)
            }
            if let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0) {
                stampAndPost(ev)
            }

        case let .keyPress(keyCode):
            let flags = lock.withLock { activeModifierFlags }
            if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
                down.flags = flags
                stampAndPost(down)
            }
            if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                up.flags = flags
                stampAndPost(up)
            }

        case let .typeText(text):
            let utf16 = Array(text.utf16)
            guard !utf16.isEmpty else { return }
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                utf16.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                    up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                }
                stampAndPost(down)
                stampAndPost(up)
            }
        }

        if interEventDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: interEventDelayNanoseconds)
        }
    }

    private func stampAndPost(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: DriveSyntheticEventTag.musterMagic)
        event.post(tap: .cghidEventTap)
    }

    private static func flag(for keyCode: UInt16) -> CGEventFlags {
        switch keyCode {
        case 55, 54: .maskCommand
        case 56, 60: .maskShift
        case 58, 61: .maskAlternate
        case 59, 62: .maskControl
        default: []
        }
    }
}
#endif

// MARK: Instant zero-model local Full Live desktop commands (Spanish & English)

/// Deterministic local micro-commands executed in ~1 ms without waiting on an LLM when
/// Full Live / Drive is active (`allowFullLiveDrive == true`). Strictly routed through
/// `DriveSessionGuard`, `LiveSensitiveAppFilter`, and the human kill-switch.
public enum LiveInstantDriveCommand: Equatable, Sendable {
    case scroll(deltaY: Int32, label: String)
    case keyCombo(combo: String, label: String)
    case clickAtPointer(button: String, clicks: Int, label: String)
    case typeText(String)

    public struct LastScrollMemory: Equatable, Sendable {
        public var deltaY: Int32
        public var recordedAt: Date

        public init(deltaY: Int32, recordedAt: Date) {
            self.deltaY = deltaY
            self.recordedAt = recordedAt
        }
    }

    /// Parses direct spoken micro-gestures in Spanish or English. Rejects negations, quotes,
    /// destructive window-closing shortcuts (`cmd+q`, `cmd+w`), and multi-step requests.
    public static func parse(
        _ utterance: String,
        lastScroll: LastScrollMemory? = nil,
        now: Date = .now
    ) -> LiveInstantDriveCommand? {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 140 else { return nil }
        if trimmed.contains("\"") || trimmed.contains("“") || trimmed.contains("”") { return nil }

        let norm = LiveCommandParser.normalize(trimmed)
        guard !norm.isEmpty else { return nil }
        // Reject negations.
        if norm.hasPrefix("no ") || norm.hasPrefix("don t ") || norm.hasPrefix("dont ") || norm.hasPrefix("never ") {
            return nil
        }

        // 1. Repeat last scroll within 15 seconds ("otra vez", "un poco más", "again", "a little more").
        if let prev = lastScroll, now.timeIntervalSince(prev.recordedAt) <= 15 {
            if ["otra vez", "de nuevo", "again", "mas", "more"].contains(norm) {
                return .scroll(deltaY: prev.deltaY, label: prev.deltaY < 0 ? "Scroll down again" : "Scroll up again")
            }
            if ["un poco mas", "poquito mas", "a little more", "a bit more"].contains(norm) {
                let half = prev.deltaY == 0 ? 0 : (prev.deltaY > 0 ? max(1, prev.deltaY / 2) : min(-1, prev.deltaY / 2))
                return .scroll(deltaY: half, label: half < 0 ? "Scroll down a bit" : "Scroll up a bit")
            }
        }

        // 2. Scroll gestures (negative lines scroll down on macOS scrollWheelEvent2).
        switch norm {
        case "baja", "bajar", "scroll down", "desplaza abajo", "baja la pagina":
            return .scroll(deltaY: -6, label: "Scroll down")
        case "baja un poco", "scroll down a bit", "scroll down a little":
            return .scroll(deltaY: -3, label: "Scroll down a bit")
        case "baja mucho", "scroll down a lot":
            return .scroll(deltaY: -14, label: "Scroll down far")
        case "sube", "subir", "scroll up", "desplaza arriba", "sube la pagina":
            return .scroll(deltaY: 6, label: "Scroll up")
        case "sube un poco", "scroll up a bit", "scroll up a little":
            return .scroll(deltaY: 3, label: "Scroll up a bit")
        case "sube mucho", "scroll up a lot":
            return .scroll(deltaY: 14, label: "Scroll up far")

        // 3. Safe navigation & zoom shortcuts.
        case "siguiente pestana", "proxima pestana", "next tab":
            return .keyCombo(combo: "ctrl+tab", label: "Next tab")
        case "pestana anterior", "previous tab", "prev tab":
            return .keyCombo(combo: "ctrl+shift+tab", label: "Previous tab")
        case "nueva pestana", "abre nueva pestana", "new tab":
            return .keyCombo(combo: "cmd+t", label: "New tab")
        case "acerca", "haz zoom", "zoom in":
            return .keyCombo(combo: "cmd+=", label: "Zoom in")
        case "aleja", "quita zoom", "zoom out":
            return .keyCombo(combo: "cmd+-", label: "Zoom out")

        // 4. Direct pointer clicks at current cursor location.
        case "clic", "click", "haz clic", "pincha":
            return .clickAtPointer(button: "left", clicks: 1, label: "Click")
        case "doble clic", "double click", "haz doble clic":
            return .clickAtPointer(button: "left", clicks: 2, label: "Double click")
        case "clic derecho", "click derecho", "right click":
            return .clickAtPointer(button: "right", clicks: 1, label: "Right click")

        default:
            break
        }

        // 5. Explicit key press: "pulsa enter", "press return", "press cmd+l".
        for prefix in ["pulsa ", "presiona ", "press "] {
            if norm.hasPrefix(prefix) {
                let rawKey = String(norm.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "comando ", with: "cmd+")
                    .replacingOccurrences(of: "command ", with: "cmd+")
                    .replacingOccurrences(of: "control ", with: "ctrl+")
                    .replacingOccurrences(of: "mayus ", with: "shift+")
                    .replacingOccurrences(of: " ", with: "+")
                // Never auto-run destructive app-quit or close-window combos via instant voice lane.
                let blocked: Set<String> = ["cmd+q", "cmd+w", "cmd+shift+w", "cmd+opt+esc", "cmd+backspace"]
                if !blocked.contains(rawKey), DriveKeyCombo.events(for: rawKey) != nil {
                    return .keyCombo(combo: rawKey, label: "Press \(rawKey)")
                }
                return nil
            }
        }

        // 6. Direct typing into focused field: "escribe <text>" / "type <text>".
        let lowerRaw = trimmed.lowercased()
        for prefix in ["escribe ", "type "] {
            if lowerRaw.hasPrefix(prefix) {
                let payload = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !payload.isEmpty, payload.count <= 120 else { return nil }
                // Avoid hijacking task sentences like "escribe un correo a Juan explicando..."
                let lowerPayload = payload.lowercased()
                if lowerPayload.hasPrefix("un correo") || lowerPayload.hasPrefix("un email")
                    || lowerPayload.hasPrefix("un mensaje") || lowerPayload.hasPrefix("a message")
                    || lowerPayload.hasPrefix("an email") {
                    return nil
                }
                return .typeText(payload)
            }
        }

        return nil
    }
}

// MARK: Real-time local triggers & explicit Armed actions (ADR 0061)

public enum LiveTriggerKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case fingerSnap = "finger_snap"
    case thumbsUp = "thumbs_up"
    case openPalmStop = "open_palm_stop"

    public var displayName: String {
        switch self {
        case .fingerSnap: "Finger snap"
        case .thumbsUp: "Thumbs up"
        case .openPalmStop: "Open palm (Stop)"
        }
    }

    public var symbolName: String {
        switch self {
        case .fingerSnap: "waveform"
        case .thumbsUp: "hand.thumbsup.fill"
        case .openPalmStop: "hand.raised.fill"
        }
    }

    public var requiresCamera: Bool {
        switch self {
        case .fingerSnap: false
        case .thumbsUp, .openPalmStop: true
        }
    }

    public static func parse(_ raw: String) -> LiveTriggerKind? {
        let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch norm {
        case "finger_snap", "snap", "chasquido", "finger_snapping": return .fingerSnap
        case "thumbs_up", "thumb_up", "pulgar_arriba", "pulgar": return .thumbsUp
        case "open_palm", "open_palm_stop", "palm", "stop_hand", "mano_abierta": return .openPalmStop
        default: return nil
        }
    }
}

public struct LiveTriggerDetection: Equatable, Sendable {
    public var kind: LiveTriggerKind
    public var confidence: Double
    public var detectedAt: Date

    public init(kind: LiveTriggerKind, confidence: Double, detectedAt: Date = .now) {
        self.kind = kind
        self.confidence = confidence
        self.detectedAt = detectedAt
    }
}

/// Action explicitly prepared ("armed") by the person during Full Live to fire once on a trigger.
public enum LiveArmedActionPayload: Equatable, Sendable {
    case openApp(query: String)
    case openURL(urlString: String, browserQuery: String?)
    case driveSequence(events: [DriveInputEvent], summary: String)
    case sendDraft(draftMessageID: UUID, summary: String)
    case teammateInstruction(instruction: String)

    /// True for actions that leave the Mac or may: a click or a shortcut can press Send as well as
    /// anything else, and Muster cannot tell which. Only keys that move around count as local.
    public var isExternalAction: Bool {
        switch self {
        case .sendDraft: true
        case let .driveSequence(events, _): !events.allSatisfy(DriveKeyCombo.onlyMovesAround)
        case .openApp, .openURL, .teammateInstruction: false
        }
    }
}

/// Explicit, single-shot, TTL-bounded armed action shown in the Live capsule HUD (ADR 0061).
public struct LiveArmedAction: Equatable, Sendable, Identifiable {
    public let id: UUID
    public var trigger: LiveTriggerKind
    /// What the teammate calls it.
    public var title: String
    /// What it does, written by Muster from the payload. The capsule shows this first.
    public var target: String
    /// False while a click, a shortcut or a send that the teammate asked for waits for the person
    /// to press Arm. Until then no trigger fires it.
    public var isConfirmed: Bool
    public var payload: LiveArmedActionPayload
    public var armedAt: Date
    public var expiresAt: Date
    public let sessionID: UUID
    public let sessionGeneration: UInt64
    public let takeoverEpoch: UInt64

    public init(
        id: UUID = UUID(),
        trigger: LiveTriggerKind,
        title: String,
        target: String,
        isConfirmed: Bool = true,
        payload: LiveArmedActionPayload,
        armedAt: Date = .now,
        ttlSeconds: TimeInterval = 120,
        sessionID: UUID,
        sessionGeneration: UInt64,
        takeoverEpoch: UInt64
    ) {
        self.id = id
        self.trigger = trigger
        self.title = title
        self.target = target
        self.isConfirmed = isConfirmed
        self.payload = payload
        self.armedAt = armedAt
        self.expiresAt = armedAt.addingTimeInterval(max(10, min(ttlSeconds, 300)))
        self.sessionID = sessionID
        self.sessionGeneration = sessionGeneration
        self.takeoverEpoch = takeoverEpoch
    }

    public func isExpired(at now: Date) -> Bool {
        now >= expiresAt
    }

    public func remainingSeconds(at now: Date) -> Int {
        max(0, Int(ceil(expiresAt.timeIntervalSince(now))))
    }
}

// MARK: On-device SoundAnalysis finger-snap trigger detector

public protocol LiveSoundTriggerDetecting: AnyObject, Sendable {
    #if os(macOS)
    func start(format: AVAudioFormat, onDetection: @escaping @Sendable (LiveTriggerDetection) -> Void) throws
    func analyze(buffer: AVAudioPCMBuffer, at time: AVAudioTime)
    #endif
    func stop()
}

#if os(macOS)
/// On-device Apple `SoundAnalysis` classifier detecting `finger_snapping` locally on the Mac
/// with confidence gating and cooldown so background speech does not false-trigger (ADR 0061).
public final class SoundAnalysisSnapDetector: NSObject, LiveSoundTriggerDetecting, SNResultsObserving, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.muster.live.sound-trigger", qos: .userInitiated)
    private var analyzer: SNAudioStreamAnalyzer?
    private var onDetection: (@Sendable (LiveTriggerDetection) -> Void)?
    private var lastFireAt: Date = .distantPast
    public let minConfidence: Double
    public let cooldownSeconds: TimeInterval

    public init(minConfidence: Double = 0.72, cooldownSeconds: TimeInterval = 1.2) {
        self.minConfidence = max(0.3, min(minConfidence, 0.99))
        self.cooldownSeconds = max(0.4, cooldownSeconds)
    }

    public func start(format: AVAudioFormat, onDetection: @escaping @Sendable (LiveTriggerDetection) -> Void) throws {
        stop()
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTimeMakeWithSeconds(0.5, preferredTimescale: 48_000)
        request.overlapFactor = 0.75
        let streamAnalyzer = SNAudioStreamAnalyzer(format: format)
        try streamAnalyzer.add(request, withObserver: self)
        lock.withLock {
            self.analyzer = streamAnalyzer
            self.onDetection = onDetection
            self.lastFireAt = .distantPast
        }
    }

    public func analyze(buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        let current = lock.withLock { analyzer }
        guard let current else { return }
        // Make a lightweight copy or analyze directly on the serial queue via unchecked box.
        let framePosition = time.sampleTime
        nonisolated(unsafe) let safeAnalyzer = current
        nonisolated(unsafe) let safeBuffer = buffer
        queue.async {
            safeAnalyzer.analyze(safeBuffer, atAudioFramePosition: framePosition)
        }
    }

    public func stop() {
        let old = lock.withLock { () -> SNAudioStreamAnalyzer? in
            defer {
                self.analyzer = nil
                self.onDetection = nil
            }
            return self.analyzer
        }
        old?.removeAllRequests()
    }

    public func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let classification = result as? SNClassificationResult,
              let snap = classification.classification(forIdentifier: "finger_snapping"),
              snap.confidence >= minConfidence else {
            return
        }
        let now = Date()
        let callback = lock.withLock { () -> (@Sendable (LiveTriggerDetection) -> Void)? in
            guard now.timeIntervalSince(lastFireAt) >= cooldownSeconds else { return nil }
            lastFireAt = now
            return onDetection
        }
        callback?(LiveTriggerDetection(kind: .fingerSnap, confidence: snap.confidence, detectedAt: now))
    }

    public func request(_ request: any SNRequest, didFailWithError error: any Error) {
        // SoundAnalysis transient failure stays silent and fail-closed.
    }
}
#endif

// MARK: On-device Vision hand-pose gesture classifier

/// Pure normalized 2D hand landmarks (Vision coordinates: origin bottom-left, y increases upward)
/// so hand-pose classification is 100% deterministic and unit-tested offline.
public struct HandPoseSnapshot: Equatable, Sendable {
    public var wrist: CGPoint
    public var thumbTip: CGPoint
    public var thumbIP: CGPoint
    public var indexTip: CGPoint
    public var indexPIP: CGPoint
    public var middleTip: CGPoint
    public var middlePIP: CGPoint
    public var ringTip: CGPoint
    public var ringPIP: CGPoint
    public var littleTip: CGPoint
    public var littlePIP: CGPoint
    public var confidence: Double

    public init(
        wrist: CGPoint,
        thumbTip: CGPoint, thumbIP: CGPoint,
        indexTip: CGPoint, indexPIP: CGPoint,
        middleTip: CGPoint, middlePIP: CGPoint,
        ringTip: CGPoint, ringPIP: CGPoint,
        littleTip: CGPoint, littlePIP: CGPoint,
        confidence: Double = 0.9
    ) {
        self.wrist = wrist
        self.thumbTip = thumbTip
        self.thumbIP = thumbIP
        self.indexTip = indexTip
        self.indexPIP = indexPIP
        self.middleTip = middleTip
        self.middlePIP = middlePIP
        self.ringTip = ringTip
        self.ringPIP = ringPIP
        self.littleTip = littleTip
        self.littlePIP = littlePIP
        self.confidence = confidence
    }
}

/// On-device hand gesture recognizer using Apple `Vision` (`VNDetectHumanHandPoseRequest`).
/// Never uploads frames anywhere; runs purely on ephemeral in-memory camera frames (ADR 0061).
public enum LiveHandGestureClassifier {
    /// Classifies normalized Vision hand landmarks into `.thumbsUp` or `.openPalmStop`.
    public static func classify(
        _ pose: HandPoseSnapshot,
        minConfidence: Double = 0.7
    ) -> LiveTriggerDetection? {
        guard pose.confidence >= minConfidence else { return nil }

        let indexExtended = pose.indexTip.y > pose.indexPIP.y + 0.04
        let middleExtended = pose.middleTip.y > pose.middlePIP.y + 0.04
        let ringExtended = pose.ringTip.y > pose.ringPIP.y + 0.04
        let littleExtended = pose.littleTip.y > pose.littlePIP.y + 0.04

        // Open palm held upright: all four fingers clearly extended above PIP joints -> visual Stop!
        if indexExtended && middleExtended && ringExtended && littleExtended {
            return LiveTriggerDetection(kind: .openPalmStop, confidence: pose.confidence)
        }

        // Thumbs up: thumb tip clearly above thumb IP and wrist, other fingers curled down.
        let thumbUp = pose.thumbTip.y > pose.thumbIP.y + 0.05 && pose.thumbTip.y > pose.wrist.y + 0.12
        let othersCurled = !indexExtended && !middleExtended && !ringExtended && !littleExtended
        if thumbUp && othersCurled {
            return LiveTriggerDetection(kind: .thumbsUp, confidence: pose.confidence)
        }

        return nil
    }

#if os(macOS)
    /// Runs Apple's on-device `VNDetectHumanHandPoseRequest` on an ephemeral `CGImage`.
    public static func detect(in cgImage: CGImage, minConfidence: Double = 0.7) -> LiveTriggerDetection? {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first else { return nil }
            let wrist = try obs.recognizedPoint(.wrist)
            let thumbTip = try obs.recognizedPoint(.thumbTip)
            let thumbIP = try obs.recognizedPoint(.thumbIP)
            let indexTip = try obs.recognizedPoint(.indexTip)
            let indexPIP = try obs.recognizedPoint(.indexPIP)
            let middleTip = try obs.recognizedPoint(.middleTip)
            let middlePIP = try obs.recognizedPoint(.middlePIP)
            let ringTip = try obs.recognizedPoint(.ringTip)
            let ringPIP = try obs.recognizedPoint(.ringPIP)
            let littleTip = try obs.recognizedPoint(.littleTip)
            let littlePIP = try obs.recognizedPoint(.littlePIP)
            let minPointConf = Double(min(
                wrist.confidence, thumbTip.confidence, thumbIP.confidence,
                indexTip.confidence, indexPIP.confidence,
                middleTip.confidence, middlePIP.confidence,
                ringTip.confidence, ringPIP.confidence,
                littleTip.confidence, littlePIP.confidence
            ))
            guard minPointConf >= minConfidence else {
                return nil
            }
            let snapshot = HandPoseSnapshot(
                wrist: wrist.location,
                thumbTip: thumbTip.location, thumbIP: thumbIP.location,
                indexTip: indexTip.location, indexPIP: indexPIP.location,
                middleTip: middleTip.location, middlePIP: middlePIP.location,
                ringTip: ringTip.location, ringPIP: ringPIP.location,
                littleTip: littleTip.location, littlePIP: littlePIP.location,
                confidence: minPointConf
            )
            return classify(snapshot, minConfidence: minConfidence)
        } catch {
            return nil
        }
    }
#endif
}
