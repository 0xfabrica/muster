import Foundation
#if os(macOS)
import CryptoKit
#endif

/// Typed contracts for Other apps observation, capture, execution and outcomes (ADR 0058).
/// Keeps backend availability separate from `toolURL()` and lets native and legacy backends
/// share one policy boundary without mixing refs across backends.

// MARK: Backend identity, capabilities and availability

public enum DesktopBackendKind: String, Codable, Equatable, Hashable, Sendable {
    case legacyCLI
    case nativeAX
    case fixture
}

public struct DesktopCapabilities: OptionSet, Codable, Equatable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let listApps = DesktopCapabilities(rawValue: 1 << 0)
    public static let observeAX = DesktopCapabilities(rawValue: 1 << 1)
    public static let actAX = DesktopCapabilities(rawValue: 1 << 2)
    public static let captureWindow = DesktopCapabilities(rawValue: 1 << 3)
    public static let physicalInput = DesktopCapabilities(rawValue: 1 << 4)
}

/// Structured readiness for an Other apps backend, independent of whether a CLI binary exists.
public enum DesktopAvailability: Equatable, Sendable {
    case ready(backend: DesktopBackendKind, capabilities: DesktopCapabilities)
    case missingTool(name: String, message: String)
    case missingAccessibilityPermission(message: String)
    case unavailable(reason: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var requiresExternalTool: Bool {
        if case .missingTool = self { return true }
        return false
    }

    public var isMissingAccessibility: Bool {
        if case .missingAccessibilityPermission = self { return true }
        return false
    }

    public var capabilities: DesktopCapabilities {
        if case let .ready(_, capabilities) = self { return capabilities }
        return []
    }

    public var backend: DesktopBackendKind? {
        if case let .ready(backend, _) = self { return backend }
        return nil
    }
}

// MARK: Modes

/// How a teammate may interact with Other apps during a desktop-guided request (ADR 0058).
public enum DesktopMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Explain and point after read consent. Zero mutation across all tools.
    case guide
    /// Show a proposed action and its expected effect. Zero execution and never an approval.
    case preview
    /// Approved Accessibility actions on a verified target without moving the pointer or stealing focus.
    case background
    /// Experimental physical input, explicitly opted into for one foreground session.
    case drive

    public var allowsMutation: Bool {
        switch self {
        case .guide, .preview: false
        case .background, .drive: true
        }
    }

    public var allowsPhysicalInput: Bool {
        self == .drive
    }

    public var displayName: String {
        switch self {
        case .guide: "Guide"
        case .preview: "Preview"
        case .background: "Background"
        case .drive: "Drive"
        }
    }
}

// MARK: Target identity and geometry

/// One running instance of an app on this Mac. Relaunching changes `processID`.
public struct DesktopAppInstance: Codable, Equatable, Hashable, Sendable {
    public var appName: String
    public var bundleID: String?
    public var processID: Int32

    public init(appName: String, bundleID: String? = nil, processID: Int32) {
        self.appName = appName
        self.bundleID = bundleID
        self.processID = processID
    }
}

/// One window (and optional document identity) within an app instance.
public struct DesktopWindowID: Codable, Equatable, Hashable, Sendable {
    public var windowID: String
    public var title: String
    public var documentIdentity: String?

    public init(windowID: String, title: String, documentIdentity: String? = nil) {
        self.windowID = windowID
        self.title = title
        self.documentIdentity = documentIdentity
    }
}

/// Exact target identity bound to a desktop session and its approvals.
public struct DesktopTarget: Codable, Equatable, Hashable, Sendable {
    public var app: DesktopAppInstance
    public var window: DesktopWindowID

    public init(app: DesktopAppInstance, window: DesktopWindowID) {
        self.app = app
        self.window = window
    }
}

/// Screen-space rectangle for a control or window, keeping display identity and backing scale.
public struct DesktopRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var displayID: UInt32?
    public var scale: Double?

    public init(x: Double, y: Double, width: Double, height: Double, displayID: UInt32? = nil, scale: Double? = nil) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.displayID = displayID
        self.scale = scale
    }
}

// MARK: Observations and controls

/// Monotonic generation tying an observation and its refs to one backend and timestamp.
public struct DesktopSnapshotGeneration: Codable, Equatable, Hashable, Sendable {
    public var backend: DesktopBackendKind
    public var snapshotID: String
    public var sequence: Int
    public var capturedAt: Date

    public init(backend: DesktopBackendKind, snapshotID: String, sequence: Int, capturedAt: Date) {
        self.backend = backend
        self.snapshotID = snapshotID
        self.sequence = sequence
        self.capturedAt = capturedAt
    }
}

public enum DesktopControlOperation: String, Codable, Equatable, Hashable, Sendable {
    case press
    case setValue
    case focus
    case shortcut
    case scroll
}

/// Sensitivity classification of a control. Anything other than `.normal` requires handover before
/// reading values, typing or capturing (ADR 0025, ADR 0058).
public enum DesktopControlSensitivity: String, Codable, Equatable, Hashable, Sendable {
    case normal
    case password
    case payment
    case otp
    case captcha
    case protectedControl

    public var requiresHandOver: Bool { self != .normal }
}

/// Typed evidence describing whether activating a control is established as a bounded local UI
/// edit (independent of UI language) or has an unverified / potentially external effect.
public enum DesktopControlEffectEvidence: String, Codable, Equatable, Hashable, Sendable {
    /// Typed AX role/subrole or explicit structural evidence establishes a bounded local UI mutation
    /// (e.g., editing a text field or toggling a checkbox/switch/radio/tab/disclosure/stepper/slider).
    case boundedLocalUI
    /// Effect is not established by typed AX evidence (e.g., an arbitrary button, menu item, or link
    /// in any language). Could trigger send, pay, publish, delete or other external effect; requires
    /// confirmed destination/effect or handover.
    case unverified
}

/// Result of relocating a control across snapshots by stable identity.
public enum DesktopControlMatchResult: Equatable, Sendable {
    case unique(DesktopControl)
    case ambiguous(count: Int)
    case missing
}

/// Typed coverage record for an Accessibility observation. Any truncation or missing root means
/// protected fields beyond the inspected subset cannot be reliably excluded (ADR 0058).
public struct DesktopObservationCoverage: Codable, Equatable, Hashable, Sendable {
    public var hasRoot: Bool
    public var truncatedByNodeLimit: Bool
    public var truncatedByDepthLimit: Bool
    public var truncatedByTextLimit: Bool
    public var truncatedByChildLimit: Bool

    public init(
        hasRoot: Bool = true,
        truncatedByNodeLimit: Bool = false,
        truncatedByDepthLimit: Bool = false,
        truncatedByTextLimit: Bool = false,
        truncatedByChildLimit: Bool = false
    ) {
        self.hasRoot = hasRoot
        self.truncatedByNodeLimit = truncatedByNodeLimit
        self.truncatedByDepthLimit = truncatedByDepthLimit
        self.truncatedByTextLimit = truncatedByTextLimit
        self.truncatedByChildLimit = truncatedByChildLimit
    }

    public static let complete = DesktopObservationCoverage()

    public static let incompleteUnknown = DesktopObservationCoverage(hasRoot: false)

    public var isComplete: Bool {
        hasRoot && !truncatedByNodeLimit && !truncatedByDepthLimit && !truncatedByTextLimit && !truncatedByChildLimit
    }

    public var incompletenessReasons: [String] {
        var reasons: [String] = []
        if !hasRoot { reasons.append("missing accessibility root") }
        if truncatedByNodeLimit { reasons.append("node limit reached") }
        if truncatedByDepthLimit { reasons.append("tree depth limit reached") }
        if truncatedByTextLimit { reasons.append("outline text limit reached") }
        if truncatedByChildLimit { reasons.append("unreadable or truncated child subtree") }
        return reasons
    }
}

/// One observed control within a window snapshot.
/// Values on sensitive controls are stripped at construction so secrets never enter outlines or logs.
public struct DesktopControl: Codable, Equatable, Hashable, Sendable {
    public var ref: String
    public var backendRef: String
    public var role: String
    public var label: String
    public var value: String?
    public var bounds: DesktopRect?
    public var supportedOperations: Set<DesktopControlOperation>
    public var sensitivity: DesktopControlSensitivity
    public var isEnabled: Bool
    /// Optional Accessibility identifier (`kAXIdentifierAttribute`) for stable control relocation.
    public var axIdentifier: String?
    /// Structural child-index path from the window root for disambiguating duplicate labels.
    public var structuralPath: [Int]
    /// 1-based occurrence index among controls with the same role and base label in this window.
    public var occurrenceIndex: Int
    /// Typed, language-independent evidence for whether activating this control stays bounded to local UI.
    public var effectEvidence: DesktopControlEffectEvidence

    public init(
        ref: String,
        backendRef: String,
        role: String,
        label: String,
        value: String? = nil,
        bounds: DesktopRect? = nil,
        supportedOperations: Set<DesktopControlOperation>,
        sensitivity: DesktopControlSensitivity = .normal,
        isEnabled: Bool = true,
        axIdentifier: String? = nil,
        structuralPath: [Int] = [],
        occurrenceIndex: Int = 1,
        effectEvidence: DesktopControlEffectEvidence? = nil
    ) {
        self.ref = ref
        self.backendRef = backendRef
        self.role = role
        self.label = label
        // Enforce sensitivity redaction by construction: sensitive controls never carry values.
        self.value = sensitivity.requiresHandOver ? nil : value
        self.bounds = bounds
        self.supportedOperations = supportedOperations
        self.sensitivity = sensitivity
        self.isEnabled = isEnabled
        self.axIdentifier = axIdentifier
        self.structuralPath = structuralPath
        self.occurrenceIndex = max(1, occurrenceIndex)
        if sensitivity.requiresHandOver {
            self.effectEvidence = .unverified
        } else {
            self.effectEvidence = effectEvidence ?? Self.inferredEffectEvidence(role: role, subrole: nil)
        }
    }

    /// Language-independent classification from typed AX role and standard AppKit subrole only.
    /// Never inspects control labels or localized text: an untyped AXButton is always `.unverified`.
    public static func inferredEffectEvidence(role: String, subrole: String?) -> DesktopControlEffectEvidence {
        let normalizedRole = role.lowercased()
        let boundedRoles: Set<String> = [
            "textfield", "textarea", "searchfield", "combobox",
            "checkbox", "switch", "radiobutton", "tab",
            "disclosuretriangle", "segmentedcontrol", "stepper",
            "slider", "incrementor", "decrementor",
        ]
        if boundedRoles.contains(normalizedRole) {
            return .boundedLocalUI
        }
        if let sub = subrole?.lowercased() {
            let boundedSubroles: Set<String> = [
                "axtoggle", "axswitch", "axtabbutton", "axsortbutton",
                "axdisclosuretriangle", "axincrementor", "axdecrementor",
            ]
            if boundedSubroles.contains(sub) {
                return .boundedLocalUI
            }
        }
        return .unverified
    }

    public var displayDescription: String {
        label.isEmpty ? role : "\(role) “\(label)”"
    }

    /// Compares stable control identity across snapshots without relying on ephemeral short refs (`e1`).
    public func matchesStableIdentity(of other: DesktopControl) -> Bool {
        guard role.lowercased() == other.role.lowercased(),
              sensitivity == other.sensitivity else { return false }
        if let lhsID = axIdentifier, !lhsID.isEmpty,
           let rhsID = other.axIdentifier, !rhsID.isEmpty {
            return lhsID == rhsID
        }
        if !structuralPath.isEmpty && !other.structuralPath.isEmpty {
            return structuralPath == other.structuralPath && label == other.label
        }
        guard label == other.label, occurrenceIndex == other.occurrenceIndex else {
            return false
        }
        if let lhsBounds = bounds, let rhsBounds = other.bounds {
            // Allow minor layout shifts while rejecting a completely different control elsewhere in the window.
            let dx = abs(lhsBounds.x - rhsBounds.x)
            let dy = abs(lhsBounds.y - rhsBounds.y)
            return dx <= 48 && dy <= 48
        }
        return true
    }
}

/// One typed observation of a specific app instance and window at a snapshot generation.
public struct DesktopObservation: Equatable, Sendable {
    public var target: DesktopTarget
    /// True only when the backend directly observed and verified `target` (process instance and window).
    /// Legacy adapters that lack window/process identity report `false`.
    public var targetIdentityVerified: Bool
    public var generation: DesktopSnapshotGeneration
    public var outline: String
    public var controls: [String: DesktopControl]
    /// Observed screen-space bounds of the target window, when reported by the backend.
    public var windowBounds: DesktopRect?
    /// Typed Accessibility coverage; incomplete observations cannot guarantee protected-field exclusion.
    public var coverage: DesktopObservationCoverage

    public init(
        target: DesktopTarget,
        targetIdentityVerified: Bool = true,
        generation: DesktopSnapshotGeneration,
        outline: String,
        controls: [String: DesktopControl],
        windowBounds: DesktopRect? = nil,
        coverage: DesktopObservationCoverage = .complete
    ) {
        self.target = target
        self.targetIdentityVerified = targetIdentityVerified
        self.generation = generation
        self.outline = outline
        self.controls = controls
        self.windowBounds = windowBounds
        self.coverage = coverage
    }

    public func control(for rawRef: String) -> DesktopControl? {
        let normalized = rawRef.trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
        return controls[normalized]
    }

    /// Relocates `prior` by stable identity, distinguishing unique match, ambiguity and absence.
    public func matchControl(for prior: DesktopControl) -> DesktopControlMatchResult {
        let matches = controls.values.filter { $0.matchesStableIdentity(of: prior) }
        if matches.count == 1 { return .unique(matches[0]) }
        if matches.count > 1 { return .ambiguous(count: matches.count) }
        return .missing
    }

    /// Locates the unique control in this observation matching `prior`'s stable identity.
    /// Returns nil when 0 or >1 controls match (fail closed on ambiguity or ref reordering).
    public func findMatchingControl(for prior: DesktopControl) -> DesktopControl? {
        if case let .unique(match) = matchControl(for: prior) { return match }
        return nil
    }

    /// All controls in this observation classified as sensitive (password, OTP, payment, CAPTCHA, protected).
    public var sensitiveControls: [DesktopControl] {
        controls.values.filter { $0.sensitivity.requiresHandOver }
    }

    /// Projects this observation onto the legacy `DesktopWindow` representation.
    public var legacyWindow: DesktopWindow {
        DesktopWindow(
            app: target.app.appName,
            snapshotID: generation.snapshotID,
            outline: outline,
            controls: controls.mapValues(\.displayDescription)
        )
    }
}

// MARK: Expected effect, operations and outcomes

public enum DesktopEffectKind: String, Codable, Equatable, Hashable, Sendable {
    case readOnly
    case localUIEdit
    case navigation
    case externalEffect
    case unknown
}

/// What a proposed desktop operation is expected to do, used for approval binding and verification.
public struct DesktopExpectedEffect: Codable, Equatable, Hashable, Sendable {
    public var kind: DesktopEffectKind
    public var summary: String
    public var destination: String?
    public var expectedValue: String?
    public var requiresPostObservationVerification: Bool

    public init(
        kind: DesktopEffectKind,
        summary: String,
        destination: String? = nil,
        expectedValue: String? = nil,
        requiresPostObservationVerification: Bool = true
    ) {
        self.kind = kind
        self.summary = summary
        self.destination = destination
        self.expectedValue = expectedValue
        self.requiresPostObservationVerification = requiresPostObservationVerification
    }
}

public enum DesktopOperationKind: Equatable, Hashable, Sendable {
    case press(ref: String)
    case setValue(ref: String, text: String)
    case shortcut(keys: String)

    public var targetRef: String? {
        switch self {
        case let .press(ref), let .setValue(ref, _):
            ref.trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
        case .shortcut:
            nil
        }
    }

    public var requiredControlOperation: DesktopControlOperation? {
        switch self {
        case .press: .press
        case .setValue: .setValue
        case .shortcut: nil
        }
    }
}

/// One proposed action scoped to a session, target and snapshot generation.
public struct DesktopOperationRequest: Equatable, Sendable {
    public var sessionID: UUID
    public var target: DesktopTarget
    public var generation: DesktopSnapshotGeneration
    public var operation: DesktopOperationKind
    public var expectedEffect: DesktopExpectedEffect
    public var reason: String?
    /// Optional native `AXConfirm` submit after `setValue` (e.g. browser address bar / search input).
    public var submit: Bool

    public init(
        sessionID: UUID,
        target: DesktopTarget,
        generation: DesktopSnapshotGeneration,
        operation: DesktopOperationKind,
        expectedEffect: DesktopExpectedEffect,
        reason: String? = nil,
        submit: Bool = false
    ) {
        self.sessionID = sessionID
        self.target = target
        self.generation = generation
        self.operation = operation
        self.expectedEffect = expectedEffect
        self.reason = reason
        self.submit = submit
    }

    /// Canonical SHA-256 digest binding target, generation, operation and expected effect payload.
    public var payloadDigest: String {
        var components: [String] = [
            sessionID.uuidString,
            target.app.appName,
            target.app.bundleID ?? "",
            String(target.app.processID),
            target.window.windowID,
            target.window.title,
            target.window.documentIdentity ?? "",
            generation.backend.rawValue,
            generation.snapshotID,
            String(generation.sequence),
            expectedEffect.kind.rawValue,
            expectedEffect.summary,
            expectedEffect.destination ?? "",
            submit ? "submit=1" : "submit=0",
            expectedEffect.expectedValue ?? "",
        ]
        switch operation {
        case let .press(ref):
            components += ["press", ref.trimmingCharacters(in: CharacterSet(charactersIn: " []@"))]
        case let .setValue(ref, text):
            components += ["setValue", ref.trimmingCharacters(in: CharacterSet(charactersIn: " []@")), text]
        case let .shortcut(keys):
            components += ["shortcut", keys.trimmingCharacters(in: .whitespaces).lowercased()]
        }
        let joined = components.joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Every distinct result a desktop policy check or execution can produce (ADR 0058).
public enum DesktopOutcome: Equatable, Sendable {
    /// Dispatched and confirmed against the expected effect.
    case verified(detail: String, postObservation: DesktopObservation?)
    /// Refused by policy, mode, budget or mismatched/denied approval. Zero dispatch.
    case denied(reason: String)
    /// Stopped or expired before or during execution.
    case cancelled(reason: String, mayHaveCompleted: Bool)
    /// Observation expired, generation mismatched, target changed or ref disappeared. Zero dispatch.
    case stale(reason: String)
    /// Action was dispatched but the result could not be verified. Never blindly retried.
    case unknown(reason: String, mayHaveCompleted: Bool)
    /// Sensitive control or unverified external effect requires the person to take over.
    case handOverRequired(reason: String, appName: String)
    /// Preview mode computed what would happen without executing anything.
    case previewed(summary: String, bounds: DesktopRect?, conditional: Bool)
    /// Requested capability or mode is not supported by this backend; failed closed.
    case unsupported(capability: String, reason: String)
}

/// Result of a non-mutating desktop step (observation or capture): either a value or a typed blocking outcome.
public enum DesktopStepResult<Value: Equatable & Sendable>: Equatable, Sendable {
    case value(Value)
    case blocked(DesktopOutcome)

    public var value: Value? {
        if case let .value(v) = self { return v }
        return nil
    }

    public var outcome: DesktopOutcome? {
        if case let .blocked(o) = self { return o }
        return nil
    }
}

// MARK: Window capture contracts & typed consent metadata

/// Whether a capture covers a bounded crop or the full authorized window.
/// Approving a `.crop` never expands to `.fullWindow` (ADR 0058).
public enum DesktopCaptureKind: String, Codable, Equatable, Hashable, Sendable {
    case crop
    case fullWindow
}

/// Typed, rendered consent details carried on `Activity` so every approval surface (chat card,
/// sidebar attention strip, NotchIsland) shows the exact authorized action, window/document,
/// scope, provider identity and duration without losing context (ADR 0058).
public struct DesktopConsentDetail: Codable, Equatable, Hashable, Sendable {
    public enum Purpose: String, Codable, Equatable, Hashable, Sendable {
        case readWindow
        case captureCrop
        case captureFullWindow
        case sendCaptureToProvider
    }

    public var purpose: Purpose
    public var appName: String
    public var windowTitle: String?
    public var documentIdentity: String?
    public var scopeSummary: String
    public var providerName: String?
    public var providerHost: String?
    public var durationSummary: String

    public init(
        purpose: Purpose,
        appName: String,
        windowTitle: String? = nil,
        documentIdentity: String? = nil,
        scopeSummary: String,
        providerName: String? = nil,
        providerHost: String? = nil,
        durationSummary: String
    ) {
        self.purpose = purpose
        self.appName = appName
        self.windowTitle = windowTitle
        self.documentIdentity = documentIdentity
        self.scopeSummary = scopeSummary
        self.providerName = providerName
        self.providerHost = providerHost
        self.durationSummary = durationSummary
    }

    public var targetLine: String {
        var parts = [appName]
        if let title = windowTitle, !title.isEmpty,
           title.caseInsensitiveCompare(appName) != .orderedSame {
            parts.append(title)
        }
        if let doc = documentIdentity, !doc.isEmpty {
            parts.append(doc)
        }
        return parts.joined(separator: " — ")
    }

    public var providerLine: String? {
        guard let providerName, !providerName.isEmpty else { return nil }
        if let providerHost, !providerHost.isEmpty {
            return "\(providerName) (\(providerHost))"
        }
        return providerName
    }

    public func cardTitle(waiting: Bool) -> String {
        switch purpose {
        case .readWindow:
            return (waiting ? "Wants to read " : "Read ") + appName
        case .captureCrop:
            return (waiting ? "Wants to capture a region of " : "Captured a region of ") + appName
        case .captureFullWindow:
            return (waiting ? "Wants to capture the full window of " : "Captured the full window of ") + appName
        case .sendCaptureToProvider:
            let dest = providerName ?? "a remote model"
            return waiting ? "Wants to send \(appName) capture to \(dest)" : "Sent \(appName) capture to \(dest)"
        }
    }

    public var attentionSummary: String {
        switch purpose {
        case .readWindow:
            "Read \(targetLine) · \(scopeSummary) · \(durationSummary)"
        case .captureCrop:
            "Capture \(scopeSummary.lowercased()) of \(targetLine) · \(durationSummary)"
        case .captureFullWindow:
            "Capture full window of \(targetLine) · \(durationSummary)"
        case .sendCaptureToProvider:
            "Send \(scopeSummary.lowercased()) of \(targetLine) to \(providerLine ?? "remote model") · \(durationSummary)"
        }
    }

    public var islandSummary: String { attentionSummary }
}

public enum DesktopCaptureScope: Equatable, Hashable, Sendable {
    case windowCrop(target: DesktopTarget, rect: DesktopRect)
    case windowFull(target: DesktopTarget)

    public var target: DesktopTarget {
        switch self {
        case let .windowCrop(target, _), let .windowFull(target): target
        }
    }

    public var kind: DesktopCaptureKind {
        switch self {
        case .windowCrop: .crop
        case .windowFull: .fullWindow
        }
    }

    public var cropRect: DesktopRect? {
        if case let .windowCrop(_, rect) = self { return rect }
        return nil
    }
}

public struct DesktopCaptureRequest: Equatable, Sendable {
    /// Unique one-shot request identity bound to a single capture and (if remote) transfer consent.
    public var requestID: UUID
    public var sessionID: UUID
    /// Answer/session generation binding this capture to one answer turn.
    public var answerGeneration: UInt64
    public var scope: DesktopCaptureScope
    public var maxDimension: Int
    public var maxBytes: Int
    /// Named remote provider if the image would leave the Mac; nil for local-only use.
    public var remoteProvider: String?
    /// Stable provider configuration ID when sending remotely.
    public var remoteProviderID: UUID?
    /// Stable normalized endpoint host when sending remotely.
    public var remoteProviderHost: String?
    /// Observed screen-space bounds of the target window for unambiguous public-API matching.
    public var expectedWindowBounds: DesktopRect?

    public init(
        requestID: UUID = UUID(),
        sessionID: UUID,
        answerGeneration: UInt64 = 0,
        scope: DesktopCaptureScope,
        maxDimension: Int,
        maxBytes: Int,
        remoteProvider: String? = nil,
        remoteProviderID: UUID? = nil,
        remoteProviderHost: String? = nil,
        expectedWindowBounds: DesktopRect? = nil
    ) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.answerGeneration = answerGeneration
        self.scope = scope
        self.maxDimension = maxDimension
        self.maxBytes = maxBytes
        self.remoteProvider = remoteProvider
        self.remoteProviderID = remoteProviderID
        self.remoteProviderHost = remoteProviderHost
        self.expectedWindowBounds = expectedWindowBounds
    }
}

public struct DesktopCaptureResult: Equatable, Sendable {
    public var target: DesktopTarget
    public var mediaType: String
    public var bytes: Data
    public var width: Int
    public var height: Int
    public var capturedAt: Date
    public var frameHash: String

    public init(
        target: DesktopTarget,
        mediaType: String,
        bytes: Data,
        width: Int,
        height: Int,
        capturedAt: Date,
        frameHash: String
    ) {
        self.target = target
        self.mediaType = mediaType
        self.bytes = bytes
        self.width = width
        self.height = height
        self.capturedAt = capturedAt
        self.frameHash = frameHash
    }
}

/// One-shot authorization reservation bound to a single capture request, answer generation,
/// target window/document, exact scope (crop or full window), and optional named provider configuration.
public struct DesktopCaptureGrant: Equatable, Sendable {
    public var requestID: UUID
    public var answerGeneration: UInt64
    public var scope: DesktopCaptureScope
    public var remoteTransferGranted: Bool
    public var remoteProvider: String?
    public var remoteProviderID: UUID?
    public var remoteProviderHost: String?

    public init(
        requestID: UUID,
        answerGeneration: UInt64 = 0,
        scope: DesktopCaptureScope,
        remoteTransferGranted: Bool = false,
        remoteProvider: String? = nil,
        remoteProviderID: UUID? = nil,
        remoteProviderHost: String? = nil
    ) {
        self.requestID = requestID
        self.answerGeneration = answerGeneration
        self.scope = scope
        self.remoteTransferGranted = remoteTransferGranted
        self.remoteProvider = remoteProvider
        self.remoteProviderID = remoteProviderID
        self.remoteProviderHost = remoteProviderHost
    }

    public func authorizes(_ request: DesktopCaptureRequest) -> Bool {
        guard requestID == request.requestID,
              answerGeneration == request.answerGeneration,
              scope == request.scope else {
            return false
        }
        if let provider = request.remoteProvider {
            guard remoteTransferGranted,
                  remoteProvider == provider else {
                return false
            }
            if let providerID = request.remoteProviderID {
                guard remoteProviderID == providerID else { return false }
            }
            if let providerHost = request.remoteProviderHost {
                guard remoteProviderHost?.lowercased() == providerHost.lowercased() else { return false }
            }
        }
        return true
    }
}

/// One-shot per-request capture and remote-transfer reservations.
/// "One capture" means strictly ONE capture and (if remote) ONE transfer for that exact requestID,
/// answer generation, window/document, scope, and provider configuration. Consumed atomically
/// before asynchronous capture work begins and cleared on denial, error, rebind, cancellation,
/// or handover. A read grant covers neither (ADR 0058).
public struct DesktopCaptureConsent: Equatable, Sendable {
    public var pendingGrants: [UUID: DesktopCaptureGrant]
    public var consumedRequestIDs: Set<UUID>

    public init(
        pendingGrants: [UUID: DesktopCaptureGrant] = [:],
        consumedRequestIDs: Set<UUID> = []
    ) {
        self.pendingGrants = pendingGrants
        self.consumedRequestIDs = consumedRequestIDs
    }

    public mutating func revokeAllPending() {
        pendingGrants.removeAll()
    }

    public func authorizes(_ request: DesktopCaptureRequest) -> Bool {
        guard !consumedRequestIDs.contains(request.requestID),
              let grant = pendingGrants[request.requestID] else {
            return false
        }
        return grant.authorizes(request)
    }
}

// MARK: Backend protocols and fail-closed defaults

public protocol DesktopObserver: Sendable {
    var backendKind: DesktopBackendKind { get }
    var capabilities: DesktopCapabilities { get }
    func availability() -> DesktopAvailability
    func openApps() async throws -> [DesktopAppInstance]
    /// Resolves process, window and document metadata WITHOUT reading window contents, so window
    /// consent can be checked before any unauthorized window is read (ADR 0058).
    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget?
    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation
}

public extension DesktopObserver {
    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? { nil }
}

public protocol DesktopCapturer: Sendable {
    var supportsCapture: Bool { get }
    func capture(_ request: DesktopCaptureRequest) async throws -> DesktopCaptureResult
}

public struct DesktopExecutionReport: Equatable, Sendable {
    public var dispatched: Bool
    /// True only when the backend returned structured confirmation evidence (never inferred from free text).
    public var effectVerified: Bool
    public var detail: String

    public init(dispatched: Bool, effectVerified: Bool, detail: String) {
        self.dispatched = dispatched
        self.effectVerified = effectVerified
        self.detail = detail
    }
}

public protocol DesktopExecutor: Sendable {
    var backendKind: DesktopBackendKind { get }
    var supportedModes: Set<DesktopMode> { get }
    func execute(
        _ request: DesktopOperationRequest,
        control: DesktopControl?,
        mode: DesktopMode
    ) async throws -> DesktopExecutionReport
}

/// Default capturer that fails closed when capture is not available.
public struct UnavailableDesktopCapturer: DesktopCapturer {
    public init() {}
    public var supportsCapture: Bool { false }
    public func capture(_ request: DesktopCaptureRequest) async throws -> DesktopCaptureResult {
        throw DesktopError.unsupportedCapability("window capture")
    }
}

/// Default executor that fails closed on any execution attempt.
public struct ReadOnlyDesktopExecutor: DesktopExecutor {
    public let backendKind: DesktopBackendKind
    public var supportedModes: Set<DesktopMode> { [] }

    public init(backendKind: DesktopBackendKind = .nativeAX) {
        self.backendKind = backendKind
    }

    public func execute(
        _ request: DesktopOperationRequest,
        control: DesktopControl?,
        mode: DesktopMode
    ) async throws -> DesktopExecutionReport {
        throw DesktopError.unsupportedCapability("\(mode.displayName) execution")
    }
}

// MARK: Legacy CLI adapter

/// Adapts any existing `DesktopReader` (such as `AgentDesktop`) to the typed observation and
/// execution protocols so the legacy backend stays working for rollback (ADR 0058).
public final class LegacyDesktopAdapter: DesktopObserver, DesktopExecutor, @unchecked Sendable {
    private let reader: any DesktopReader
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var nextSequence = 0

    public init(reader: any DesktopReader, clock: @escaping @Sendable () -> Date = { .now }) {
        self.reader = reader
        self.clock = clock
    }

    public var backendKind: DesktopBackendKind { reader.backendKind }
    public var capabilities: DesktopCapabilities { reader.capabilities }
    public var supportedModes: Set<DesktopMode> {
        capabilities.contains(.actAX) ? [.background] : []
    }

    public func availability() -> DesktopAvailability { reader.availability() }

    public func openApps() async throws -> [DesktopAppInstance] {
        let names = try await reader.openApps()
        return names.map { DesktopAppInstance(appName: $0, bundleID: nil, processID: 0) }
    }

    public func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        let window = try await reader.look(at: app)
        let sequence = lock.withLock {
            nextSequence += 1
            return nextSequence
        }
        // The legacy CLI does not report process IDs, window IDs or document identities, so it
        // must never echo `preferredTarget` as observed identity.
        let target = DesktopTarget(
            app: DesktopAppInstance(appName: window.app, bundleID: nil, processID: 0),
            window: DesktopWindowID(windowID: "legacy-unverified:\(window.app.lowercased())", title: window.app)
        )
        let generation = DesktopSnapshotGeneration(
            backend: backendKind,
            snapshotID: window.snapshotID,
            sequence: sequence,
            capturedAt: clock()
        )
        var controls: [String: DesktopControl] = [:]
        for (ref, description) in window.controls {
            let (role, label) = Self.parseControlDescription(description)
            let sensitivity = Self.inferSensitivity(role: role, label: label)
            let ops = Self.inferOperations(role: role)
            controls[ref] = DesktopControl(
                ref: ref,
                backendRef: window.qualified(ref),
                role: role,
                label: label,
                value: nil,
                bounds: nil,
                supportedOperations: ops,
                sensitivity: sensitivity,
                isEnabled: true
            )
        }
        return DesktopObservation(
            target: target,
            targetIdentityVerified: false,
            generation: generation,
            outline: window.outline,
            controls: controls,
            coverage: .incompleteUnknown
        )
    }

    public func execute(
        _ request: DesktopOperationRequest,
        control: DesktopControl?,
        mode: DesktopMode
    ) async throws -> DesktopExecutionReport {
        guard supportedModes.contains(mode) else {
            throw DesktopError.unsupportedCapability("\(mode.displayName) mode on legacy CLI backend")
        }
        let action: DesktopAction
        switch request.operation {
        case .press:
            guard let control else { throw DesktopError.failed("Missing control for press.") }
            action = .click(ref: control.backendRef)
        case let .setValue(_, text):
            guard let control else { throw DesktopError.failed("Missing control for setValue.") }
            action = .type(ref: control.backendRef, text: text)
        case let .shortcut(keys):
            action = .press(app: request.target.app.appName, keys: keys)
        }
        let detail = try await reader.act(action)
        // Legacy CLI returns an unstructured string; never claim verified effect from free text.
        return DesktopExecutionReport(dispatched: true, effectVerified: false, detail: detail)
    }

    private static func parseControlDescription(_ description: String) -> (role: String, label: String) {
        if let open = description.firstIndex(of: "“"), let close = description.lastIndex(of: "”"), open < close {
            let role = description[..<open].trimmingCharacters(in: .whitespaces)
            let label = String(description[description.index(after: open)..<close])
            return (role.isEmpty ? "element" : role, label)
        }
        return (description, "")
    }

    private static func inferSensitivity(role: String, label: String) -> DesktopControlSensitivity {
        let lowerRole = role.lowercased()
        let lowerLabel = label.lowercased()
        if lowerRole.contains("secure") || lowerLabel.contains("password") || lowerLabel.contains("passcode") {
            return .password
        }
        if lowerLabel.contains("one-time") || lowerLabel.contains("otp") || lowerLabel.contains("verification code") {
            return .otp
        }
        if lowerLabel.contains("card number") || lowerLabel.contains("cvv") || lowerLabel.contains("security code") {
            return .payment
        }
        if lowerLabel.contains("captcha") {
            return .captcha
        }
        return .normal
    }

    private static func inferOperations(role: String) -> Set<DesktopControlOperation> {
        let lower = role.lowercased()
        if lower.contains("textfield") || lower.contains("textarea") || lower.contains("combobox") || lower.contains("searchfield") {
            return [.focus, .setValue, .press]
        }
        return [.press, .focus]
    }
}
