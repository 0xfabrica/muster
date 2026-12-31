import Foundation
#if os(macOS)
import AppKit
import CryptoKit
import ScreenCaptureKit
#endif

/// On-demand ScreenCaptureKit vision capture for Other apps (Phase 5, ADR 0058).
/// Captures ONLY the authorized window, crops before encoding, enforces dimension/byte/count caps,
/// skips unchanged frames, blocks capture during takeover or over sensitive regions, keeps bytes
/// transient (never persisted or forwarded to a different provider) and treats findings as advisory only.

// MARK: Typed tool result with transient images

/// Typed result of a tool call allowing transient images alongside text without persisting image
/// bytes into `ChatMessage`, `state.json`, logs, memories or handoffs (Phase 5).
public struct ToolExecutionResult: Equatable, Sendable {
    public var text: String
    public var transientImages: [TurnImage]
    /// Exact provider name authorized to receive `transientImages`, or nil for local-only use.
    public var authorizedProviderName: String?
    /// Stable provider configuration ID authorized to receive `transientImages`.
    public var authorizedProviderID: UUID?
    /// Stable normalized endpoint host authorized to receive `transientImages`.
    public var authorizedProviderHost: String?
    /// Crew-wide takeover epoch at the time capture was authorized; if a handover or takeover
    /// occurs before the image is transmitted, it must be stripped rather than sent.
    public var captureTakeoverEpoch: UInt64?

    public init(
        text: String,
        transientImages: [TurnImage] = [],
        authorizedProviderName: String? = nil,
        authorizedProviderID: UUID? = nil,
        authorizedProviderHost: String? = nil,
        captureTakeoverEpoch: UInt64? = nil
    ) {
        self.text = text
        self.transientImages = transientImages
        self.authorizedProviderName = authorizedProviderName
        self.authorizedProviderID = authorizedProviderID
        self.authorizedProviderHost = authorizedProviderHost
        self.captureTakeoverEpoch = captureTakeoverEpoch
    }

    public static func text(_ value: String) -> ToolExecutionResult {
        ToolExecutionResult(text: value)
    }
}

// MARK: Vision metrics and advisory finding

/// Per-run comparison metrics measuring vision overhead against AX alone (Phase 5).
public struct DesktopVisionMetrics: Equatable, Sendable {
    public var imagesCaptured: Int
    public var totalBytes: Int
    public var skippedUnchangedFrames: Int
    public var captureLatencySeconds: TimeInterval
    public var estimatedVisionTokens: Int

    public init(
        imagesCaptured: Int = 0,
        totalBytes: Int = 0,
        skippedUnchangedFrames: Int = 0,
        captureLatencySeconds: TimeInterval = 0,
        estimatedVisionTokens: Int = 0
    ) {
        self.imagesCaptured = imagesCaptured
        self.totalBytes = totalBytes
        self.skippedUnchangedFrames = skippedUnchangedFrames
        self.captureLatencySeconds = captureLatencySeconds
        self.estimatedVisionTokens = estimatedVisionTokens
    }

    /// Rough tile-based vision token estimate (matches standard 512px tile pricing).
    public static func estimateTokens(width: Int, height: Int) -> Int {
        let tilesX = max(1, (width + 511) / 512)
        let tilesY = max(1, (height + 511) / 512)
        return 85 + (tilesX * tilesY * 170)
    }
}

/// Visual findings are strictly advisory: pixels alone can never authorize a Background action.
public struct DesktopVisualFinding: Equatable, Sendable {
    public let isAdvisoryOnly: Bool = true
    public var target: DesktopTarget
    public var summary: String
    public var capturedAt: Date

    public init(target: DesktopTarget, summary: String, capturedAt: Date) {
        self.target = target
        self.summary = summary
        self.capturedAt = capturedAt
    }
}

// MARK: Provider capability & policy guard

/// Metadata of a candidate on-screen window reported by `ScreenCaptureKit` for unambiguous matching.
public struct CaptureWindowCandidate: Equatable, Sendable {
    public var windowID: UInt32
    public var processID: Int32
    public var title: String
    public var frame: DesktopRect

    public init(windowID: UInt32, processID: Int32, title: String, frame: DesktopRect) {
        self.windowID = windowID
        self.processID = processID
        self.title = title
        self.frame = frame
    }
}

public enum DesktopVisionPolicy {
    public static let supportedMediaTypes: Set<String> = ["image/png", "image/jpeg", "image/webp"]

    /// Selects the UNIQUE matching `ScreenCaptureKit` window using only documented public metadata
    /// (PID, numeric CGWindowID when present, exact title, and observed frame). Fails closed (`nil`)
    /// when 0 or more than 1 window matches ambiguously (never uses private APIs).
    public static func selectUniqueWindowCandidate(
        from candidates: [CaptureWindowCandidate],
        for target: DesktopTarget,
        expectedBounds: DesktopRect? = nil,
        frameTolerance: Double = 4.0
    ) -> CaptureWindowCandidate? {
        guard target.app.processID > 0 else { return nil }
        let sameProcess = candidates.filter { $0.processID == target.app.processID }
        guard !sameProcess.isEmpty else { return nil }

        if let numericID = UInt32(target.window.windowID) {
            let exactID = sameProcess.filter { $0.windowID == numericID }
            return exactID.count == 1 ? exactID[0] : nil
        }

        var narrowed = sameProcess.filter { $0.title == target.window.title }
        if let expectedBounds {
            narrowed = narrowed.filter { candidate in
                abs(candidate.frame.x - expectedBounds.x) <= frameTolerance
                    && abs(candidate.frame.y - expectedBounds.y) <= frameTolerance
                    && abs(candidate.frame.width - expectedBounds.width) <= frameTolerance
                    && abs(candidate.frame.height - expectedBounds.height) <= frameTolerance
            }
        }
        guard narrowed.count == 1 else { return nil }
        return narrowed[0]
    }

    /// Verifies that `config` actually supports vision AND matches the separately consented remote
    /// provider by stable ID, endpoint host, and name (never display name alone when ID/host are bound).
    public static func canTransmitImage(
        to config: ProviderConfig,
        mediaType: String,
        consentedRemoteProvider: String?,
        consentedProviderID: UUID? = nil,
        consentedProviderHost: String? = nil
    ) -> Bool {
        guard config.seesPictures else { return false }
        guard supportedMediaTypes.contains(mediaType.lowercased()) else { return false }
        guard let consentedRemoteProvider, consentedRemoteProvider == config.name else { return false }
        if let consentedProviderID {
            guard config.id == consentedProviderID else { return false }
        }
        if let consentedProviderHost {
            guard config.baseURL.host()?.lowercased() == consentedProviderHost.lowercased() else { return false }
        }
        return true
    }

    /// Maximum finite coordinate magnitude accepted for crop geometry before any integer conversion.
    public static let maxSafeCoordinate: Double = 1_000_000

    /// Safely converts a finite coordinate within `[-maxSafeCoordinate, maxSafeCoordinate]` to an `Int`
    /// without risking a Swift numeric conversion trap.
    public static func safeRoundedInt(_ value: Double) -> Int? {
        guard value.isFinite, abs(value) <= maxSafeCoordinate else { return nil }
        return Int(exactly: value.rounded())
    }

    /// Formats a validated crop rectangle with both size and position for consent UI surfaces.
    public static func describeCropScope(_ rect: DesktopRect) -> String? {
        guard let x = safeRoundedInt(rect.x),
              let y = safeRoundedInt(rect.y),
              let w = safeRoundedInt(rect.width),
              let h = safeRoundedInt(rect.height),
              w > 0, h > 0 else {
            return nil
        }
        return "Crop \(w)×\(h) at (\(x), \(y))"
    }

    /// Validates whether `scope` safely excludes all protected controls in `observation`.
    /// Returns a denial reason when blocked, or `nil` when safe to capture.
    /// Fails closed whenever AX inspection is incomplete (missing root or truncated by node, depth,
    /// text or child limits), when exclusion is uncertain (missing bounds on a protected control),
    /// or when crop coordinates are malformed, out of safe numeric range, or outside the window.
    public static func validateProtectedExclusion(
        scope: DesktopCaptureScope,
        observation: DesktopObservation
    ) -> String? {
        guard observation.targetIdentityVerified, observation.target == scope.target else {
            return "Capture blocked: no fresh verified Accessibility observation for the target window."
        }
        guard observation.coverage.isComplete else {
            let details = observation.coverage.incompletenessReasons.joined(separator: ", ")
            return "Capture blocked: Accessibility inspection of this window was incomplete (\(details)); protected controls cannot be reliably excluded."
        }
        if case let .windowCrop(_, cropRect) = scope {
            guard cropRect.x.isFinite, cropRect.y.isFinite,
                  cropRect.width.isFinite, cropRect.height.isFinite,
                  abs(cropRect.x) <= maxSafeCoordinate,
                  abs(cropRect.y) <= maxSafeCoordinate,
                  cropRect.width > 0, cropRect.height > 0,
                  cropRect.width <= maxSafeCoordinate,
                  cropRect.height <= maxSafeCoordinate else {
                return "Capture rejected: crop coordinates must be finite, within valid screen range, and have positive width and height."
            }
            if let windowBounds = observation.windowBounds {
                guard cropRect.x >= windowBounds.x - 0.5,
                      cropRect.y >= windowBounds.y - 0.5,
                      cropRect.x + cropRect.width <= windowBounds.x + windowBounds.width + 0.5,
                      cropRect.y + cropRect.height <= windowBounds.y + windowBounds.height + 0.5 else {
                    return "Capture rejected: requested crop lies outside the authorized window."
                }
            }
        }
        let sensitive = observation.sensitiveControls
        guard !sensitive.isEmpty else { return nil }
        switch scope {
        case .windowFull:
            return "Capture blocked: window contains protected controls (\(sensitive.map(\.displayDescription).joined(separator: ", "))) that cannot be captured."
        case let .windowCrop(_, cropRect):
            for control in sensitive {
                guard let protectedBounds = control.bounds else {
                    return "Capture blocked: protected control \(control.displayDescription) has unknown screen bounds; exclusion cannot be guaranteed."
                }
                if DesktopOverlayGeometry.intersects(cropRect, protectedBounds) {
                    return "Capture blocked: requested crop overlaps protected control \(control.displayDescription)."
                }
            }
            return nil
        }
    }

    /// Clamps a requested crop rectangle strictly inside the authorized window's own local bounds
    /// so no surrounding-window content can ever leak into the crop.
    public static func clampedCropRect(_ crop: DesktopRect, withinWindowBounds windowBounds: DesktopRect) -> DesktopRect? {
        let minX = max(crop.x, windowBounds.x)
        let minY = max(crop.y, windowBounds.y)
        let maxX = min(crop.x + crop.width, windowBounds.x + windowBounds.width)
        let maxY = min(crop.y + crop.height, windowBounds.y + windowBounds.height)
        let width = maxX - minX
        let height = maxY - minY
        guard width > 0, height > 0 else { return nil }
        return DesktopRect(
            x: minX, y: minY, width: width, height: height,
            displayID: windowBounds.displayID, scale: windowBounds.scale
        )
    }

    /// Returns true if any sensitive control region overlaps the capture region.
    public static func overlapsSensitiveRegion(
        captureRect: DesktopRect,
        sensitiveRegions: [DesktopRect]
    ) -> Bool {
        sensitiveRegions.contains { DesktopOverlayGeometry.intersects(captureRect, $0) }
    }
}

// MARK: ScreenCaptureKit bridge abstraction

/// Raw captured window image prior to policy checks, deduplication and encoding caps.
public struct RawWindowCapture: Equatable, Sendable {
    public var target: DesktopTarget
    public var windowBounds: DesktopRect
    public var capturedRect: DesktopRect
    public var width: Int
    public var height: Int
    public var mediaType: String
    public var bytes: Data

    public init(
        target: DesktopTarget,
        windowBounds: DesktopRect,
        capturedRect: DesktopRect,
        width: Int,
        height: Int,
        mediaType: String = "image/png",
        bytes: Data
    ) {
        self.target = target
        self.windowBounds = windowBounds
        self.capturedRect = capturedRect
        self.width = width
        self.height = height
        self.mediaType = mediaType
        self.bytes = bytes
    }
}

/// Low-level capture bridge so `ScreenCaptureKit` stays isolated and offline tests never prompt
/// for macOS Screen Recording permission.
public protocol ScreenCaptureBridge: Sendable {
    var isAvailable: Bool { get }
    func captureWindow(
        target: DesktopTarget,
        cropRect: DesktopRect?,
        expectedWindowBounds: DesktopRect?,
        maxDimension: Int,
        maxBytes: Int
    ) async throws -> RawWindowCapture
    func captureWindow(
        target: DesktopTarget,
        cropRect: DesktopRect?,
        maxDimension: Int,
        maxBytes: Int
    ) async throws -> RawWindowCapture
}

public extension ScreenCaptureBridge {
    func captureWindow(
        target: DesktopTarget,
        cropRect: DesktopRect?,
        expectedWindowBounds: DesktopRect?,
        maxDimension: Int,
        maxBytes: Int
    ) async throws -> RawWindowCapture {
        try await captureWindow(
            target: target,
            cropRect: cropRect,
            maxDimension: maxDimension,
            maxBytes: maxBytes
        )
    }

    func captureWindow(
        target: DesktopTarget,
        cropRect: DesktopRect?,
        maxDimension: Int,
        maxBytes: Int
    ) async throws -> RawWindowCapture {
        try await captureWindow(
            target: target,
            cropRect: cropRect,
            expectedWindowBounds: nil,
            maxDimension: maxDimension,
            maxBytes: maxBytes
        )
    }
}

#if os(macOS)
/// Real macOS 14+ ScreenCaptureKit window-only capturer (`SCContentFilter(desktopIndependentWindow:)`).
/// Never captures the full desktop or surrounding windows, and fails closed when window matching is ambiguous.
public struct SystemScreenCaptureBridge: ScreenCaptureBridge {
    public init() {}

    public var isAvailable: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func captureWindow(
        target: DesktopTarget,
        cropRect: DesktopRect?,
        expectedWindowBounds: DesktopRect?,
        maxDimension: Int,
        maxBytes: Int
    ) async throws -> RawWindowCapture {
        guard isAvailable else {
            throw DesktopError.failed("Screen Recording permission is not granted for Muster.")
        }
        guard target.app.processID > 0 else {
            throw DesktopError.failed("Cannot capture window without a verified process ID.")
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let candidates = content.windows.compactMap { win -> (SCWindow, CaptureWindowCandidate)? in
            guard let pid = win.owningApplication?.processID else { return nil }
            let frame = win.frame
            let candidate = CaptureWindowCandidate(
                windowID: win.windowID,
                processID: pid,
                title: win.title ?? "",
                frame: DesktopRect(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
            )
            return (win, candidate)
        }
        guard let matched = DesktopVisionPolicy.selectUniqueWindowCandidate(
            from: candidates.map(\.1),
            for: target,
            expectedBounds: expectedWindowBounds
        ),
              let scWindow = candidates.first(where: { $0.1.windowID == matched.windowID })?.0 else {
            throw DesktopError.failed("Refused capture: authorized window “\(target.window.title)” could not be uniquely matched.")
        }

        let winFrame = scWindow.frame
        let winBounds = DesktopRect(x: winFrame.origin.x, y: winFrame.origin.y, width: winFrame.width, height: winFrame.height)

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.capturesAudio = false

        let effectiveRect: DesktopRect
        if let cropRect {
            guard let clamped = DesktopVisionPolicy.clampedCropRect(cropRect, withinWindowBounds: winBounds) else {
                throw DesktopError.failed("Requested crop lies outside the authorized window.")
            }
            // Source rect in SCStreamConfiguration is relative to the window origin.
            config.sourceRect = CGRect(
                x: clamped.x - winBounds.x,
                y: clamped.y - winBounds.y,
                width: clamped.width,
                height: clamped.height
            )
            effectiveRect = clamped
        } else {
            effectiveRect = winBounds
        }

        let longest = max(effectiveRect.width, effectiveRect.height)
        let scaleFactor = longest > Double(maxDimension) ? Double(maxDimension) / longest : 1.0
        let outW = max(1, Int((effectiveRect.width * scaleFactor).rounded()))
        let outH = max(1, Int((effectiveRect.height * scaleFactor).rounded()))
        config.width = outW
        config.height = outH

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        let pngData = rep.representation(using: .png, properties: [:])
        let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78])

        let chosen: (mediaType: String, data: Data)
        if let pngData, pngData.count <= maxBytes {
            chosen = ("image/png", pngData)
        } else if let jpegData, jpegData.count <= maxBytes {
            chosen = ("image/jpeg", jpegData)
        } else {
            throw DesktopError.failed("Captured window image exceeded \(maxBytes) byte cap.")
        }

        return RawWindowCapture(
            target: target,
            windowBounds: winBounds,
            capturedRect: effectiveRect,
            width: cgImage.width,
            height: cgImage.height,
            mediaType: chosen.mediaType,
            bytes: chosen.data
        )
    }
}
#endif

/// Result of a guarded on-demand vision capture.
public enum DesktopVisionCaptureStatus: Equatable, Sendable {
    case captured(DesktopCaptureResult)
    case skippedUnchanged(frameHash: String)
}

/// Guarded `DesktopCapturer` enforcing crop-first containment, sensitive-region blocking,
/// unchanged-frame deduplication and metrics tracking (Phase 5).
public final class GuardedDesktopCapturer: DesktopCapturer, @unchecked Sendable {
    private let bridge: any ScreenCaptureBridge
    private let clock: @Sendable () -> Date
    private let sensitiveRegionsProvider: @Sendable (DesktopTarget) -> [DesktopRect]
    private let lock = NSLock()
    private var lastFrameHashes: [DesktopTarget: String] = [:]
    private var _metrics = DesktopVisionMetrics()

    public init(
        bridge: any ScreenCaptureBridge,
        clock: @escaping @Sendable () -> Date = { .now },
        sensitiveRegions: @escaping @Sendable (DesktopTarget) -> [DesktopRect] = { _ in [] }
    ) {
        self.bridge = bridge
        self.clock = clock
        self.sensitiveRegionsProvider = sensitiveRegions
    }

    public var supportsCapture: Bool { bridge.isAvailable }
    public var metrics: DesktopVisionMetrics { lock.withLock { _metrics } }

    /// Captures and deduplicates against the last frame hash for the authorized window.
    public func captureIfChanged(_ request: DesktopCaptureRequest) async throws -> DesktopVisionCaptureStatus {
        guard supportsCapture else {
            throw DesktopError.unsupportedCapability("window capture")
        }
        let target = request.scope.target
        let requestedCrop: DesktopRect? = switch request.scope {
        case let .windowCrop(_, rect): rect
        case .windowFull: nil
        }

        // Block capture if sensitive regions cannot be safely excluded.
        let sensitive = sensitiveRegionsProvider(target)
        if let requestedCrop {
            if DesktopVisionPolicy.overlapsSensitiveRegion(captureRect: requestedCrop, sensitiveRegions: sensitive) {
                throw DesktopError.failed("Capture blocked: sensitive region overlaps requested crop.")
            }
        } else if !sensitive.isEmpty {
            throw DesktopError.failed("Capture blocked: window contains sensitive regions that cannot be excluded from a full-window capture.")
        }

        let start = clock()
        let raw = try await bridge.captureWindow(
            target: target,
            cropRect: requestedCrop,
            expectedWindowBounds: request.expectedWindowBounds,
            maxDimension: request.maxDimension,
            maxBytes: request.maxBytes
        )
        let elapsed = max(0, clock().timeIntervalSince(start))

        // Verify no surrounding-window content leaked outside authorized window bounds.
        guard raw.target == target,
              raw.capturedRect.x >= raw.windowBounds.x - 0.5,
              raw.capturedRect.y >= raw.windowBounds.y - 0.5,
              raw.capturedRect.x + raw.capturedRect.width <= raw.windowBounds.x + raw.windowBounds.width + 0.5,
              raw.capturedRect.y + raw.capturedRect.height <= raw.windowBounds.y + raw.windowBounds.height + 0.5 else {
            throw DesktopError.failed("Capture rejected: image bounds extended outside the authorized window.")
        }

        // Verify sensitive regions against the actual captured rectangle too.
        if DesktopVisionPolicy.overlapsSensitiveRegion(captureRect: raw.capturedRect, sensitiveRegions: sensitive) {
            throw DesktopError.failed("Capture blocked: sensitive region overlaps captured window area.")
        }

        guard max(raw.width, raw.height) <= request.maxDimension else {
            throw DesktopError.failed("Captured image dimension \(max(raw.width, raw.height)) exceeds cap \(request.maxDimension).")
        }
        guard raw.bytes.count <= request.maxBytes else {
            throw DesktopError.failed("Captured image size \(raw.bytes.count) B exceeds cap \(request.maxBytes) B.")
        }
        guard DesktopVisionPolicy.supportedMediaTypes.contains(raw.mediaType.lowercased()) else {
            throw DesktopError.failed("Unsupported image media type \(raw.mediaType).")
        }

        let frameHash = SHA256.hash(data: raw.bytes).map { String(format: "%02x", $0) }.joined()
        let isUnchanged = lock.withLock { () -> Bool in
            if lastFrameHashes[target] == frameHash {
                _metrics.skippedUnchangedFrames += 1
                _metrics.captureLatencySeconds += elapsed
                return true
            }
            lastFrameHashes[target] = frameHash
            _metrics.imagesCaptured += 1
            _metrics.totalBytes += raw.bytes.count
            _metrics.captureLatencySeconds += elapsed
            _metrics.estimatedVisionTokens += DesktopVisionMetrics.estimateTokens(width: raw.width, height: raw.height)
            return false
        }
        if isUnchanged {
            return .skippedUnchanged(frameHash: frameHash)
        }

        return .captured(DesktopCaptureResult(
            target: target,
            mediaType: raw.mediaType,
            bytes: raw.bytes,
            width: raw.width,
            height: raw.height,
            capturedAt: clock(),
            frameHash: frameHash
        ))
    }

    public func capture(_ request: DesktopCaptureRequest) async throws -> DesktopCaptureResult {
        switch try await captureIfChanged(request) {
        case let .captured(result):
            return result
        case let .skippedUnchanged(hash):
            throw DesktopError.failed("Unchanged frame (\(hash.prefix(8))): skipped duplicate capture.")
        }
    }

    /// Clears transient deduplication hashes on session end or emergency stop.
    public func clearTransientState() {
        lock.withLock { lastFrameHashes.removeAll() }
    }
}
