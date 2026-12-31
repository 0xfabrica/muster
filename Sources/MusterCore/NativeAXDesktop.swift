import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
#endif

/// Read-only native macOS Accessibility observation backend (Phase 1, ADR 0058).
/// Runs blocking `AXUIElement` calls off the UI thread, enforces depth/node/text/wait bounds,
/// excludes sensitive values before serialization, and scopes refs to process + window + snapshot.
/// Never prompts for Screen Recording, never moves the pointer and never steals focus.

// MARK: Testable Accessibility tree snapshot bridge

/// Raw node read from macOS Accessibility before redaction and ref assignment.
public struct RawAXNode: Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var identifier: String?
    public var title: String?
    public var description: String?
    public var value: String?
    public var placeholder: String?
    public var isEnabled: Bool
    public var isFocused: Bool
    public var isProtected: Bool
    public var bounds: DesktopRect?
    public var actions: Set<String>
    public var isValueSettable: Bool
    public var children: [RawAXNode]

    public init(
        role: String,
        subrole: String? = nil,
        identifier: String? = nil,
        title: String? = nil,
        description: String? = nil,
        value: String? = nil,
        placeholder: String? = nil,
        isEnabled: Bool = true,
        isFocused: Bool = false,
        isProtected: Bool = false,
        bounds: DesktopRect? = nil,
        actions: Set<String> = [],
        isValueSettable: Bool = false,
        children: [RawAXNode] = []
    ) {
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.title = title
        self.description = description
        self.value = value
        self.placeholder = placeholder
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.isProtected = isProtected
        self.bounds = bounds
        self.actions = actions
        self.isValueSettable = isValueSettable
        self.children = children
    }
}

/// Raw window observation returned by the AX bridge for one app instance.
public struct RawAXWindowSnapshot: Equatable, Sendable {
    public var app: DesktopAppInstance
    public var window: DesktopWindowID
    public var root: RawAXNode?
    public var wasTruncatedByNodes: Bool
    public var wasTruncatedByDepth: Bool
    public var wasTruncatedByChildren: Bool

    public init(
        app: DesktopAppInstance,
        window: DesktopWindowID,
        root: RawAXNode?,
        wasTruncatedByNodes: Bool = false,
        wasTruncatedByDepth: Bool = false,
        wasTruncatedByChildren: Bool = false
    ) {
        self.app = app
        self.window = window
        self.root = root
        self.wasTruncatedByNodes = wasTruncatedByNodes
        self.wasTruncatedByDepth = wasTruncatedByDepth
        self.wasTruncatedByChildren = wasTruncatedByChildren
    }
}

/// Low-level Accessibility bridge abstraction so `NativeAXObserver` can be tested deterministically
/// offline with zero live macOS Accessibility access in CI.
public protocol AXSystemBridge: Sendable {
    func isTrusted() -> Bool
    func runningApps() async throws -> [DesktopAppInstance]
    func frontmostApp() async throws -> DesktopAppInstance?
    /// Resolves app + window metadata WITHOUT reading any child controls or window contents.
    func resolveWindowMetadata(
        appName: String,
        preferredTarget: DesktopTarget?,
        timeout: TimeInterval
    ) async throws -> DesktopTarget?
    func readWindow(
        appName: String,
        preferredTarget: DesktopTarget?,
        maxDepth: Int,
        maxNodes: Int,
        timeout: TimeInterval
    ) async throws -> RawAXWindowSnapshot
}

public extension AXSystemBridge {
    func resolveWindowMetadata(
        appName: String,
        preferredTarget: DesktopTarget?,
        timeout: TimeInterval
    ) async throws -> DesktopTarget? { nil }
}

// MARK: Real macOS AXUIElement bridge

#if os(macOS)
/// Public documented macOS Accessibility implementation (`AXUIElement` + `NSWorkspace`).
/// All blocking AX IPC runs on a background task with `AXUIElementSetMessagingTimeout`, never
/// touching the main thread, pointer, focus or Screen Recording APIs.
public struct SystemAXBridge: AXSystemBridge {
    public init() {}

    public func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func runningApps() async throws -> [DesktopAppInstance] {
        guard isTrusted() else { throw DesktopError.notTrusted }
        let apps: [DesktopAppInstance] = await MainActor.run {
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && !$0.isTerminated }
                .compactMap { app in
                    guard let name = app.localizedName, !name.isEmpty else { return nil }
                    return DesktopAppInstance(appName: name, bundleID: app.bundleIdentifier, processID: app.processIdentifier)
                }
                .sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
        }
        return apps
    }

    public func frontmostApp() async throws -> DesktopAppInstance? {
        await MainActor.run {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  let name = app.localizedName, !name.isEmpty else { return nil }
            return DesktopAppInstance(appName: name, bundleID: app.bundleIdentifier, processID: app.processIdentifier)
        }
    }

    public func resolveWindowMetadata(
        appName: String,
        preferredTarget: DesktopTarget?,
        timeout: TimeInterval
    ) async throws -> DesktopTarget? {
        guard isTrusted() else { throw DesktopError.notTrusted }
        try Task.checkCancellation()
        let appInstance = try await resolveAppInstance(appName: appName, preferredTarget: preferredTarget)
        return try await Self.runDetachedCancellable(priority: .userInitiated) {
            try Self.readWindowMetadataBlocking(app: appInstance, preferredWindow: preferredTarget?.window, timeout: timeout)
        }
    }

    /// Runs blocking AX IPC on a detached task while propagating parent task cancellation explicitly
    /// (including timeouts and emergency stop) so cancelled work aborts before dispatching.
    static func runDetachedCancellable<T: Sendable>(
        priority: TaskPriority = .userInitiated,
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let detached = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try work()
        }
        return try await withTaskCancellationHandler {
            try await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    private func resolveAppInstance(appName: String, preferredTarget: DesktopTarget?) async throws -> DesktopAppInstance {
        let candidates = try await runningApps()
        if let preferred = preferredTarget, preferred.app.processID > 0 {
            guard let exact = candidates.first(where: { $0.processID == preferred.app.processID }) else {
                throw DesktopError.failed("\(preferred.app.appName) (PID \(preferred.app.processID)) is no longer running.")
            }
            return exact
        }
        guard let matched = candidates.first(where: {
            $0.appName.compare(appName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw DesktopError.failed("No open app named \(appName).")
        }
        return matched
    }

    private static func readWindowMetadataBlocking(
        app: DesktopAppInstance,
        preferredWindow: DesktopWindowID?,
        timeout: TimeInterval
    ) throws -> DesktopTarget {
        let axApp = AXUIElementCreateApplication(app.processID)
        AXUIElementSetMessagingTimeout(axApp, Float(max(0.5, min(timeout, 15))))
        let windowElement = try selectWindowElement(in: axApp, app: app, preferredWindow: preferredWindow)
        let title = axString(windowElement, attribute: kAXTitleAttribute as CFString) ?? app.appName
        let document = axString(windowElement, attribute: kAXDocumentAttribute as CFString)
        let winID = windowIdentifier(for: windowElement, app: app)
        return DesktopTarget(app: app, window: DesktopWindowID(windowID: winID, title: title, documentIdentity: document))
    }

    static func selectWindowElement(
        in axApp: AXUIElement,
        app: DesktopAppInstance,
        preferredWindow: DesktopWindowID?
    ) throws -> AXUIElement {
        try Task.checkCancellation()
        let windows = axElements(axApp, attribute: kAXWindowsAttribute as CFString)
        if let preferredWindow {
            // Require an exact windowID match — never fall back to an unrelated same-title window
            // when the original window disappears (ADR 0058).
            let exactMatches = windows.filter { element in
                windowIdentifier(for: element, app: app) == preferredWindow.windowID
            }
            guard exactMatches.count == 1 else {
                if exactMatches.count > 1 {
                    throw DesktopError.failed("Multiple windows matched “\(preferredWindow.title)” ambiguously in \(app.appName).")
                }
                throw DesktopError.failed("The target window “\(preferredWindow.title)” in \(app.appName) is closed or unavailable.")
            }
            let matched = exactMatches[0]
            // Verify document identity BEFORE walking AX contents or sending any input.
            let liveDocument = axString(matched, attribute: kAXDocumentAttribute as CFString)
            guard liveDocument == preferredWindow.documentIdentity else {
                throw DesktopError.failed("The document inside “\(preferredWindow.title)” changed; fresh observation and consent are required.")
            }
            return matched
        }
        if let front = axElement(axApp, attribute: kAXFocusedWindowAttribute as CFString)
            ?? axElement(axApp, attribute: kAXMainWindowAttribute as CFString)
            ?? windows.first {
            return front
        }
        throw DesktopError.failed("\(app.appName) has no open window to read.")
    }

    /// Reads ONLY the current screen-space bounds of `target`'s window (off main thread, zero content read)
    /// for live overlay geometry/occlusion validation (Phase 2).
    public static func liveWindowFrame(for target: DesktopTarget, timeout: TimeInterval = 1.0) async -> DesktopRect? {
        guard AXIsProcessTrusted(), target.app.processID > 0 else { return nil }
        return try? await runDetachedCancellable(priority: .utility) {
            let axApp = AXUIElementCreateApplication(target.app.processID)
            AXUIElementSetMessagingTimeout(axApp, Float(max(0.25, min(timeout, 3))))
            guard let win = try? selectWindowElement(in: axApp, app: target.app, preferredWindow: target.window) else {
                return nil
            }
            return axBounds(win)
        }
    }

    public func readWindow(
        appName: String,
        preferredTarget: DesktopTarget?,
        maxDepth: Int,
        maxNodes: Int,
        timeout: TimeInterval
    ) async throws -> RawAXWindowSnapshot {
        guard isTrusted() else { throw DesktopError.notTrusted }
        try Task.checkCancellation()
        let appInstance = try await resolveAppInstance(appName: appName, preferredTarget: preferredTarget)

        // Keep all blocking AX IPC off the UI thread with explicit cancellation propagation.
        return try await Self.runDetachedCancellable(priority: .userInitiated) {
            try Self.readWindowBlocking(
                app: appInstance,
                preferredWindow: preferredTarget?.window,
                maxDepth: maxDepth,
                maxNodes: maxNodes,
                timeout: timeout
            )
        }
    }

    private static func readWindowBlocking(
        app: DesktopAppInstance,
        preferredWindow: DesktopWindowID?,
        maxDepth: Int,
        maxNodes: Int,
        timeout: TimeInterval
    ) throws -> RawAXWindowSnapshot {
        let axApp = AXUIElementCreateApplication(app.processID)
        AXUIElementSetMessagingTimeout(axApp, Float(max(0.5, min(timeout, 15))))

        // Pick requested window or front/focused window without activating the app.
        let windowElement = try selectWindowElement(in: axApp, app: app, preferredWindow: preferredWindow)

        let title = axString(windowElement, attribute: kAXTitleAttribute as CFString) ?? app.appName
        let document = axString(windowElement, attribute: kAXDocumentAttribute as CFString)
        let winID = windowIdentifier(for: windowElement, app: app)
        let windowMeta = DesktopWindowID(windowID: winID, title: title, documentIdentity: document)

        var nodeCount = 0
        var truncatedNodes = false
        var truncatedDepth = false
        var truncatedChildren = false

        let safeBatchAttributes: [CFString] = [
            kAXRoleAttribute as CFString,
            kAXSubroleAttribute as CFString,
            kAXIdentifierAttribute as CFString,
            kAXTitleAttribute as CFString,
            kAXDescriptionAttribute as CFString,
            kAXPlaceholderValueAttribute as CFString,
            kAXEnabledAttribute as CFString,
            kAXFocusedAttribute as CFString,
            kAXPositionAttribute as CFString,
            kAXSizeAttribute as CFString,
            kAXChildrenAttribute as CFString,
        ]
        let containerRolesWithoutValue: Set<String> = [
            "AXGroup", "AXGenericElement", "AXSection", "AXSplitGroup", "AXLayoutArea",
        ]

        func walk(_ element: AXUIElement, depth: Int) throws -> RawAXNode? {
            try Task.checkCancellation()
            guard nodeCount < maxNodes else {
                truncatedNodes = true
                return nil
            }
            nodeCount += 1

            let role: String
            let subrole: String?
            let identifier: String?
            let title: String?
            let desc: String?
            let placeholder: String?
            let enabled: Bool
            let focused: Bool
            let bounds: DesktopRect?
            let children: [AXUIElement]
            let unreadableChildren: Bool

            if let batch = axBatchMetadata(element, attributes: safeBatchAttributes) {
                role = batch.role
                subrole = batch.subrole
                identifier = batch.identifier
                title = batch.title
                desc = batch.description
                placeholder = batch.placeholder
                enabled = batch.isEnabled
                focused = batch.isFocused
                bounds = batch.bounds
                children = batch.children
                unreadableChildren = batch.unreadableChildren
            } else {
                role = axString(element, attribute: kAXRoleAttribute as CFString) ?? "AXUnknown"
                subrole = axString(element, attribute: kAXSubroleAttribute as CFString)
                identifier = axString(element, attribute: kAXIdentifierAttribute as CFString)
                title = axString(element, attribute: kAXTitleAttribute as CFString)
                desc = axString(element, attribute: kAXDescriptionAttribute as CFString)
                placeholder = axString(element, attribute: kAXPlaceholderValueAttribute as CFString)
                enabled = axBool(element, attribute: kAXEnabledAttribute as CFString) ?? true
                focused = axBool(element, attribute: kAXFocusedAttribute as CFString) ?? false
                bounds = axBounds(element)
                (children, unreadableChildren) = axChildrenResult(element)
            }

            let isProtected = Self.isProtectedAX(role: role, subrole: subrole, title: title, description: desc, placeholder: placeholder)
            let isPureContainer = containerRolesWithoutValue.contains(role)
            // Exclude sensitive values BEFORE reading or serializing kAXValueAttribute.
            let value = (isProtected || isPureContainer) ? nil : axValueString(element)
            let actions = Set(axActions(element))
            var settable: DarwinBoolean = false
            let canSetValue = !isProtected
                && !isPureContainer
                && AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
                && settable.boolValue

            var childNodes: [RawAXNode] = []
            if unreadableChildren {
                truncatedChildren = true
            }
            if depth < maxDepth {
                for child in children {
                    try Task.checkCancellation()
                    if nodeCount >= maxNodes {
                        truncatedNodes = true
                        break
                    }
                    if let parsed = try walk(child, depth: depth + 1) {
                        childNodes.append(parsed)
                    }
                }
            } else {
                if !children.isEmpty { truncatedDepth = true }
            }

            return RawAXNode(
                role: role,
                subrole: subrole,
                identifier: identifier,
                title: title,
                description: desc,
                value: value,
                placeholder: placeholder,
                isEnabled: enabled,
                isFocused: focused,
                isProtected: isProtected,
                bounds: bounds,
                actions: actions,
                isValueSettable: canSetValue,
                children: childNodes
            )
        }

        let root = try walk(windowElement, depth: 0)
        return RawAXWindowSnapshot(
            app: app,
            window: windowMeta,
            root: root,
            wasTruncatedByNodes: truncatedNodes,
            wasTruncatedByDepth: truncatedDepth,
            wasTruncatedByChildren: truncatedChildren
        )
    }

    static func isProtectedAX(
        role: String, subrole: String?, title: String?, description: String?, placeholder: String?
    ) -> Bool {
        let lowerRole = role.lowercased()
        let lowerSub = (subrole ?? "").lowercased()
        if lowerRole.contains("secure") || lowerSub.contains("secure") || lowerSub.contains("password") {
            return true
        }
        let combined = [title, description, placeholder].compactMap { $0?.lowercased() }.joined(separator: " ")
        return combined.contains("password")
            || combined.contains("passcode")
            || combined.contains("one-time")
            || combined.contains("verification code")
            || combined.contains("otp")
            || combined.contains("card number")
            || combined.contains("cvv")
            || combined.contains("security code")
            || combined.contains("captcha")
    }

    static func windowIdentifier(for element: AXUIElement, app: DesktopAppInstance) -> String {
        if let id = axString(element, attribute: kAXIdentifierAttribute as CFString), !id.isEmpty {
            return "ax:\(app.processID):\(id)"
        }
        let title = axString(element, attribute: kAXTitleAttribute as CFString) ?? ""
        let doc = axString(element, attribute: kAXDocumentAttribute as CFString) ?? ""
        let bounds = axBounds(element)
        let geom = bounds.map { "\(Int($0.x))x\(Int($0.y)):\(Int($0.width))x\(Int($0.height))" } ?? "0"
        return "ax:\(app.processID):\(title):\(doc):\(geom)"
    }

    static func axElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success, let value else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func axChildrenResult(_ element: AXUIElement) -> (children: [AXUIElement], unreadable: Bool) {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        switch status {
        case .success:
            guard let array = value as? [Any] else { return ([], false) }
            let elements = array.compactMap { item -> AXUIElement? in
                let ref = item as CFTypeRef
                guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
                return unsafeDowncast(ref, to: AXUIElement.self)
            }
            return (elements, false)
        case .attributeUnsupported, .noValue:
            return ([], false)
        default:
            return ([], true)
        }
    }

    static func axElements(_ element: AXUIElement, attribute: CFString) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let array = value as? [Any] else { return [] }
        return array.compactMap { item in
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(ref, to: AXUIElement.self)
        }
    }

    static func axString(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        if let str = value as? String { return str }
        if let url = value as? URL { return url.absoluteString }
        return nil
    }

    static func axValueString(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let value else { return nil }
        if let str = value as? String { return str }
        if let num = value as? NSNumber { return num.stringValue }
        return nil
    }

    static func axBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    static func axActions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
              let list = names as? [String] else { return [] }
        return list
    }

    private struct AXBatchMetadata {
        var role: String
        var subrole: String?
        var identifier: String?
        var title: String?
        var description: String?
        var placeholder: String?
        var isEnabled: Bool
        var isFocused: Bool
        var bounds: DesktopRect?
        var children: [AXUIElement]
        var unreadableChildren: Bool
    }

    /// Reads safe metadata + child list in one Mach IPC round-trip (excluding `kAXValueAttribute`
    /// so protected values are still never read). Falls back to individual calls if the app rejects
    /// batch queries.
    private static func axBatchMetadata(_ element: AXUIElement, attributes: [CFString]) -> AXBatchMetadata? {
        var rawValues: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &rawValues) == .success,
              let values = rawValues as? [Any],
              values.count == attributes.count else {
            return nil
        }

        func validRef(at index: Int) -> AnyObject? {
            let item = values[index] as AnyObject
            if CFGetTypeID(item) == AXValueGetTypeID() {
                let axVal = unsafeDowncast(item, to: AXValue.self)
                if AXValueGetType(axVal) == .axError { return nil }
            }
            return item
        }

        func string(at index: Int) -> String? {
            guard let item = validRef(at: index) else { return nil }
            if let str = item as? String { return str }
            if let url = item as? URL { return url.absoluteString }
            return nil
        }

        func bool(at index: Int) -> Bool? {
            guard let item = validRef(at: index) else { return nil }
            return (item as? NSNumber)?.boolValue
        }

        let bounds: DesktopRect? = {
            guard let posRef = validRef(at: 8), let sizeRef = validRef(at: 9),
                  CFGetTypeID(posRef) == AXValueGetTypeID(),
                  CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero
            var size = CGSize.zero
            let posVal = unsafeDowncast(posRef, to: AXValue.self)
            let sizeVal = unsafeDowncast(sizeRef, to: AXValue.self)
            guard AXValueGetValue(posVal, .cgPoint, &point),
                  AXValueGetValue(sizeVal, .cgSize, &size) else { return nil }
            return DesktopRect(x: point.x, y: point.y, width: size.width, height: size.height)
        }()

        let (children, unreadableChildren): ([AXUIElement], Bool) = {
            let raw = values[10] as AnyObject
            if CFGetTypeID(raw) == AXValueGetTypeID() {
                let axVal = unsafeDowncast(raw, to: AXValue.self)
                if AXValueGetType(axVal) == .axError {
                    var err: AXError = .failure
                    if AXValueGetValue(axVal, .axError, &err),
                       err == .attributeUnsupported || err == .noValue {
                        return ([], false)
                    }
                    return ([], true)
                }
            }
            guard let array = raw as? [Any] else { return ([], false) }
            let elements = array.compactMap { item -> AXUIElement? in
                let ref = item as CFTypeRef
                guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
                return unsafeDowncast(ref, to: AXUIElement.self)
            }
            return (elements, false)
        }()

        return AXBatchMetadata(
            role: string(at: 0) ?? "AXUnknown",
            subrole: string(at: 1),
            identifier: string(at: 2),
            title: string(at: 3),
            description: string(at: 4),
            placeholder: string(at: 5),
            isEnabled: bool(at: 6) ?? true,
            isFocused: bool(at: 7) ?? false,
            bounds: bounds,
            children: children,
            unreadableChildren: unreadableChildren
        )
    }

    static func axBounds(_ element: AXUIElement) -> DesktopRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        let posVal = unsafeDowncast(posRef, to: AXValue.self)
        let sizeVal = unsafeDowncast(sizeRef, to: AXValue.self)
        guard AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size) else { return nil }
        return DesktopRect(x: point.x, y: point.y, width: size.width, height: size.height)
    }
}
#endif

// MARK: NativeAXObserver (read-only native backend)

#if os(macOS)
/// Read-only native Accessibility observer conforming to `DesktopObserver` and `DesktopReader`.
/// Scopes refs to `nativeax:<pid>:<windowID>:<snapshotID>:e<N>`, redacts protected fields before
/// serialization, and enforces depth, node, text and wait budgets (Phase 1, ADR 0058).
public final class NativeAXObserver: DesktopObserver, DesktopReader, @unchecked Sendable {
    private let bridge: any AXSystemBridge
    public let budgets: DesktopBudgets
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var nextSequence = 0

    public init(
        bridge: any AXSystemBridge = SystemAXBridge(),
        budgets: DesktopBudgets = .initial,
        clock: @escaping @Sendable () -> Date = { .now }
    ) {
        self.bridge = bridge
        self.budgets = budgets
        self.clock = clock
    }

    public var backendKind: DesktopBackendKind { .nativeAX }
    public var capabilities: DesktopCapabilities { [.listApps, .observeAX] }

    public func isTrusted() -> Bool { bridge.isTrusted() }

    public func availability() -> DesktopAvailability {
        guard isTrusted() else {
            return .missingAccessibilityPermission(message: DesktopError.notTrusted.localizedDescription)
        }
        return .ready(backend: .nativeAX, capabilities: capabilities)
    }

    public func openApps() async throws -> [DesktopAppInstance] {
        guard isTrusted() else { throw DesktopError.notTrusted }
        return try await bridge.runningApps()
    }

    public func openApps() async throws -> [String] {
        let instances: [DesktopAppInstance] = try await openApps()
        return Array(Set(instances.map(\.appName))).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    public func frontmostApp() async throws -> DesktopAppInstance? {
        try await bridge.frontmostApp()
    }

    public func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? {
        guard isTrusted() else { throw DesktopError.notTrusted }
        return try await bridge.resolveWindowMetadata(
            appName: app,
            preferredTarget: preferredTarget,
            timeout: budgets.operationTimeout
        )
    }

    public func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        guard isTrusted() else { throw DesktopError.notTrusted }
        let raw = try await bridge.readWindow(
            appName: app,
            preferredTarget: preferredTarget,
            maxDepth: budgets.maxTreeDepth,
            maxNodes: budgets.maxNodeCount,
            timeout: budgets.operationTimeout
        )
        let sequence = lock.withLock {
            nextSequence += 1
            return nextSequence
        }
        let snapshotID = "n\(sequence)"
        let target = DesktopTarget(app: raw.app, window: raw.window)
        let generation = DesktopSnapshotGeneration(
            backend: .nativeAX,
            snapshotID: snapshotID,
            sequence: sequence,
            capturedAt: clock()
        )
        return Self.buildObservation(
            from: raw,
            target: target,
            generation: generation,
            budgets: budgets
        )
    }

    public func look(at app: String) async throws -> DesktopWindow {
        let observation = try await observe(app: app, preferredTarget: nil)
        return observation.legacyWindow
    }

    public func act(_ action: DesktopAction) async throws -> String {
        throw DesktopError.unsupportedCapability("native read-only observation backend does not execute actions")
    }

    /// Formats a `RawAXWindowSnapshot` into a bounded `DesktopObservation` with scoped refs,
    /// disambiguated duplicate labels and redacted protected fields.
    public static func buildObservation(
        from raw: RawAXWindowSnapshot,
        target: DesktopTarget,
        generation: DesktopSnapshotGeneration,
        budgets: DesktopBudgets = .initial
    ) -> DesktopObservation {
        guard let root = raw.root else {
            return DesktopObservation(
                target: target,
                targetIdentityVerified: raw.app.processID > 0,
                generation: generation,
                outline: "window “\(raw.window.title)”\n  (no accessible controls reported; this app has incomplete Accessibility support)",
                controls: [:],
                coverage: DesktopObservationCoverage(
                    hasRoot: false,
                    truncatedByNodeLimit: raw.wasTruncatedByNodes,
                    truncatedByDepthLimit: raw.wasTruncatedByDepth,
                    truncatedByTextLimit: false,
                    truncatedByChildLimit: raw.wasTruncatedByChildren
                )
            )
        }

        var lines: [String] = []
        var controls: [String: DesktopControl] = [:]
        var nextRefIndex = 1
        var visitedNodes = 0
        var outlineLength = 0
        var cutByLength = false
        var cutByNodes = raw.wasTruncatedByNodes
        var cutByDepth = raw.wasTruncatedByDepth
        var labelOccurrences: [String: Int] = [:]
        // Reserve room for the truncation notice so appending it never pushes the outline over
        // `budgets.maxOutlineCharacters` (or `ToolOutput.inlineLimit`, preventing double truncation).
        let footerReserve = budgets.maxOutlineCharacters >= 256 ? 96 : 0
        let contentCharacterLimit = max(1, budgets.maxOutlineCharacters - footerReserve)

        // Structural container roles that Chromium/React often stamp with delegated AXPress even
        // when they carry no label/value of their own and only wrap real interactive controls.
        let wrapperContainerRoles: Set<String> = ["group", "genericelement", "section", "webarea"]

        func walk(_ node: RawAXNode, depth: Int, path: [Int], parentLabel: String) {
            guard !cutByLength else { return }
            guard visitedNodes < budgets.maxNodeCount else {
                cutByNodes = true
                return
            }
            visitedNodes += 1

            let normalizedRole = Self.normalizeRole(node.role, subrole: node.subrole)
            let rawLabel = Self.bestLabel(node)
            let sensitivity = Self.classifySensitivity(node, role: normalizedRole, label: rawLabel)
            // Exclude sensitive values before serialization!
            let safeValue: String? = sensitivity.requiresHandOver
                ? nil
                : node.value.map { Self.collapseWhitespace($0, limit: 120) }
                    .flatMap { $0.isEmpty ? nil : $0 }

            let rawSupportedOps = Self.supportedOperations(for: node, role: normalizedRole)
            // Skip assigning meaningless refs to unlabeled non-leaf structural wrappers
            // (e.g. React `<div onclick>` containers wrapping real links/buttons).
            let isUnlabeledWrapperContainer = wrapperContainerRoles.contains(normalizedRole)
                && rawLabel.isEmpty
                && safeValue == nil
                && !node.children.isEmpty
                && !sensitivity.requiresHandOver
            let supportedOps = isUnlabeledWrapperContainer ? [] : rawSupportedOps
            let isInteractive = !supportedOps.isEmpty || sensitivity.requiresHandOver

            // Skip redundant child `statictext` whose text is already identical to its emitted
            // parent's label (e.g. `link “Home” [e1]` -> `statictext = Home`), reclaiming ~30%
            // of the outline budget on web pages for real content.
            let isRedundantChildText = !isInteractive
                && normalizedRole == "statictext"
                && rawLabel.isEmpty
                && !parentLabel.isEmpty
                && safeValue?.compare(parentLabel, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame

            // Never emit unlabeled, valueless, non-interactive structural wrappers (such as empty
            // web `AXGroup`s or groups whose children were cut off at the node/depth limit).
            let hasContent = (depth == 0 || !rawLabel.isEmpty || safeValue != nil) && !isRedundantChildText

            var nextDepth = depth
            var nextParentLabel = parentLabel
            if hasContent || isInteractive {
                var displayLabel = rawLabel
                var occurrence = 1
                if isInteractive, !rawLabel.isEmpty {
                    let key = "\(normalizedRole)::\(rawLabel.lowercased())"
                    occurrence = labelOccurrences[key, default: 0] + 1
                    labelOccurrences[key] = occurrence
                    if occurrence > 1 {
                        displayLabel = "\(rawLabel) (#\(occurrence))"
                    }
                }

                var refTag = ""
                if isInteractive {
                    let shortRef = "e\(nextRefIndex)"
                    nextRefIndex += 1
                    let scopedRef = Self.scopedRef(
                        pid: target.app.processID,
                        windowID: target.window.windowID,
                        snapshotID: generation.snapshotID,
                        shortRef: shortRef
                    )
                    let control = DesktopControl(
                        ref: shortRef,
                        backendRef: scopedRef,
                        role: normalizedRole,
                        label: displayLabel,
                        value: safeValue,
                        bounds: node.bounds,
                        supportedOperations: supportedOps,
                        sensitivity: sensitivity,
                        isEnabled: node.isEnabled,
                        axIdentifier: node.identifier,
                        structuralPath: path,
                        occurrenceIndex: occurrence,
                        effectEvidence: DesktopControl.inferredEffectEvidence(role: normalizedRole, subrole: node.subrole)
                    )
                    controls[shortRef] = control
                    refTag = " [\(shortRef)]"
                }

                var line = String(repeating: "  ", count: min(depth, 12)) + normalizedRole
                if !displayLabel.isEmpty { line += " “\(displayLabel)”" }
                if sensitivity.requiresHandOver {
                    line += " [protected:\(sensitivity.rawValue)]"
                } else if let safeValue {
                    line += " = \(safeValue)"
                }
                if !node.isEnabled { line += " (disabled)" }
                line += refTag

                if outlineLength + line.count + 1 > contentCharacterLimit {
                    cutByLength = true
                    return
                }
                lines.append(line)
                outlineLength += line.count + 1
                nextDepth += 1
                nextParentLabel = rawLabel
            }

            guard depth < budgets.maxTreeDepth else {
                if !node.children.isEmpty { cutByDepth = true }
                return
            }
            for (childIndex, child) in node.children.enumerated() {
                walk(child, depth: nextDepth, path: path + [childIndex], parentLabel: nextParentLabel)
                if cutByLength || cutByNodes { break }
            }
        }

        walk(root, depth: 0, path: [], parentLabel: "")

        if controls.isEmpty && lines.count <= 1 {
            lines.append("  (no accessible controls reported; this app has incomplete Accessibility support)")
        }
        let cutByChildren = raw.wasTruncatedByChildren
        if cutByLength || cutByNodes || cutByDepth || cutByChildren {
            var reasons: [String] = []
            if cutByNodes { reasons.append("node limit \(budgets.maxNodeCount)") }
            if cutByDepth { reasons.append("depth limit \(budgets.maxTreeDepth)") }
            if cutByLength { reasons.append("text limit \(budgets.maxOutlineCharacters)") }
            if cutByChildren { reasons.append("unreadable child subtree") }
            lines.append("… (truncated at \(reasons.joined(separator: ", ")))")
        }

        let coverage = DesktopObservationCoverage(
            hasRoot: true,
            truncatedByNodeLimit: cutByNodes,
            truncatedByDepthLimit: cutByDepth,
            truncatedByTextLimit: cutByLength,
            truncatedByChildLimit: cutByChildren
        )

        return DesktopObservation(
            target: target,
            targetIdentityVerified: raw.app.processID > 0 && !raw.window.windowID.isEmpty,
            generation: generation,
            outline: lines.joined(separator: "\n"),
            controls: controls,
            windowBounds: root.bounds,
            coverage: coverage
        )
    }

    public static func scopedRef(pid: Int32, windowID: String, snapshotID: String, shortRef: String) -> String {
        "nativeax:\(pid):\(windowID):\(snapshotID):\(shortRef)"
    }

    private static func normalizeRole(_ role: String, subrole: String?) -> String {
        if let sub = subrole?.lowercased(), sub.contains("secure") { return "securetextfield" }
        let stripped = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        return stripped.isEmpty ? "element" : stripped.lowercased()
    }

    private static func bestLabel(_ node: RawAXNode) -> String {
        for candidate in [node.title, node.description, node.placeholder] {
            if let candidate {
                let collapsed = collapseWhitespace(candidate, limit: 120)
                if !collapsed.isEmpty { return collapsed }
            }
        }
        return ""
    }

    private static func collapseWhitespace(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count > limit ? String(collapsed.prefix(limit)) : collapsed
    }

    private static func classifySensitivity(_ node: RawAXNode, role: String, label: String) -> DesktopControlSensitivity {
        let lowerRole = role.lowercased()
        let lowerSub = (node.subrole ?? "").lowercased()
        let lowerLabel = label.lowercased()
        if lowerRole.contains("secure") || lowerSub.contains("secure") || lowerLabel.contains("password") || lowerLabel.contains("passcode") {
            return .password
        }
        if lowerLabel.contains("one-time") || lowerLabel.contains("verification code") || lowerLabel.contains("otp") {
            return .otp
        }
        if lowerLabel.contains("card number") || lowerLabel.contains("cvv") || lowerLabel.contains("security code") || lowerLabel.contains("payment") {
            return .payment
        }
        if lowerLabel.contains("captcha") {
            return .captcha
        }
        if node.isProtected {
            return .protectedControl
        }
        return .normal
    }

    private static func supportedOperations(for node: RawAXNode, role: String) -> Set<DesktopControlOperation> {
        var ops: Set<DesktopControlOperation> = []
        if node.actions.contains("AXPress") || role == "button" || role == "checkbox" || role == "radiobutton" || role == "menuitem" || role == "link" || role == "popupbutton" {
            ops.insert(.press)
            ops.insert(.focus)
        }
        if node.isValueSettable || role == "textfield" || role == "textarea" || role == "searchfield" || role == "combobox" || role == "securetextfield" {
            ops.insert(.setValue)
            ops.insert(.focus)
        }
        if role == "scrollarea" {
            ops.insert(.scroll)
        }
        return ops
    }
}
#endif

/// Offline placeholder observer used by `AppModel.offline` so CI tests never touch live macOS AX.
public struct UnavailableDesktopObserver: DesktopObserver {
    public let reason: String

    public init(reason: String = "Offline test environment has no live desktop observer.") {
        self.reason = reason
    }

    public var backendKind: DesktopBackendKind { .nativeAX }
    public var capabilities: DesktopCapabilities { [] }
    public func availability() -> DesktopAvailability { .unavailable(reason: reason) }
    public func openApps() async throws -> [DesktopAppInstance] { throw DesktopError.unsupportedCapability("native AX observation") }
    public func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        throw DesktopError.unsupportedCapability("native AX observation")
    }
}

/// Separate availability report for native Accessibility vs optional legacy `agent-desktop` CLI (Phase 1).
public struct DesktopBackendStatus: Equatable, Sendable {
    public var accessibilityGranted: Bool
    public var nativeAvailability: DesktopAvailability
    public var legacyCLIInstalled: Bool
    public var legacyAvailability: DesktopAvailability

    public init(
        accessibilityGranted: Bool,
        nativeAvailability: DesktopAvailability,
        legacyCLIInstalled: Bool,
        legacyAvailability: DesktopAvailability
    ) {
        self.accessibilityGranted = accessibilityGranted
        self.nativeAvailability = nativeAvailability
        self.legacyCLIInstalled = legacyCLIInstalled
        self.legacyAvailability = legacyAvailability
    }

    /// Native read-only observation works without installing the legacy CLI.
    public var canReadNatively: Bool { nativeAvailability.isReady }
    /// Legacy CLI adapter is installed and trusted.
    public var canUseLegacyCLI: Bool { legacyAvailability.isReady }
    /// At least one backend can read other apps right now.
    public var canReadAnyBackend: Bool { canReadNatively || canUseLegacyCLI }
}
