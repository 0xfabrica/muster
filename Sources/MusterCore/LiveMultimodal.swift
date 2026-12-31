import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import CryptoKit
import ImageIO
import ScreenCaptureKit
import Speech
import UniformTypeIdentifiers
#endif

/// Ephemeral, memory-only multimodal capture and playback for Muster Full Live (Spec 0006, ADR 0061):
/// - `SystemLiveScreenCapturer`: throttled ScreenCaptureKit display capture (1–3 fps JPEG,
///   validated SOI `0xFF 0xD8 0xFF`, `<= 150 KB`, never written to disk).
/// - `AVCaptureSessionCameraCapturer`: optional in-memory camera capture (1–2 fps JPEG `<= 100 KB`)
///   feeding Gemini Live video input and/or local Vision hand-pose gesture triggers, releasing the
///   camera hardware immediately on stop/handover/lock/close.
/// - `LivePCM24AudioPlayer`: low-latency 24 kHz mono PCM16 playback for Gemini Live native audio
///   responses with instant barge-in cancellation.

// MARK: Ephemeral Live Screen Frame Capturer

public struct LiveCapturedFrame: Equatable, Sendable {
    public var jpegData: Data
    public var frameHash: String
    public var width: Int
    public var height: Int
    /// Global Quartz display frame (top-left origin, points) corresponding to this image, used to
    /// map screenshot pixel coordinates back to exact screen points on Retina / multi-display Macs.
    public var displayFrame: DesktopRect?
    public var capturedAt: Date

    public init(
        jpegData: Data,
        frameHash: String,
        width: Int,
        height: Int,
        displayFrame: DesktopRect? = nil,
        capturedAt: Date = .now
    ) {
        self.jpegData = jpegData
        self.frameHash = frameHash
        self.width = width
        self.height = height
        self.displayFrame = displayFrame
        self.capturedAt = capturedAt
    }
}

// MARK: Retina & multi-display coordinate mapping (screenshot pixels -> Quartz points)

public enum LiveCoordinateSpace: String, Equatable, Sendable {
    case screenshotPixels = "screenshot_pixels"
    case normalized1000 = "normalized_1000"
    case screenPoints = "screen_points"
}

public enum LiveScreenCoordinateMapper {
    /// Maps model coordinates `(x, y)` into global Quartz display points using the latest captured
    /// frame's `(displayFrame, width, height)`. Prevents Retina/downscale drift when a 1440×900
    /// display is shown to the model as a 1024×640 image.
    /// Screen points may lie on any of `displays`, including one left of or above the main one
    /// (negative coordinates); elsewhere they are clamped to the captured display.
    /// Returns `nil` for a normalized position without a frame: there is nothing to place it on.
    public static func mapToScreenPoints(
        x: Double,
        y: Double,
        space: LiveCoordinateSpace = .screenshotPixels,
        frame: LiveCapturedFrame?,
        displays: [DesktopRect] = []
    ) -> (x: Double, y: Double)? {
        guard x.isFinite, y.isFinite else { return nil }
        if space == .screenPoints, displays.contains(where: {
            x >= $0.x && x < $0.x + $0.width && y >= $0.y && y < $0.y + $0.height
        }) { return (x, y) }
        guard let frame, let display = frame.displayFrame,
              display.width > 0, display.height > 0,
              frame.width > 0, frame.height > 0 else {
            return space == .normalized1000 ? nil : (x, y)
        }
        switch space {
        case .screenPoints:
            return clamp(x: x, y: y, into: display)
        case .normalized1000:
            let nx = max(0, min(x / 1_000.0, 1.0))
            let ny = max(0, min(y / 1_000.0, 1.0))
            return (display.x + nx * display.width, display.y + ny * display.height)
        case .screenshotPixels:
            // If coordinates already fit inside the encoded screenshot dimensions, scale cleanly to display points.
            // If they already exceed screenshot dimensions (e.g. model answered in screen points), clamp directly.
            if x >= 0, y >= 0, x <= Double(frame.width), y <= Double(frame.height) {
                let sx = display.x + (x / Double(frame.width)) * display.width
                let sy = display.y + (y / Double(frame.height)) * display.height
                return clamp(x: sx, y: sy, into: display)
            }
            return clamp(x: x, y: y, into: display)
        }
    }

    /// Which display to show the teammate: the one under most of the frontmost app's window, else
    /// the one with the pointer, else the first. `nil` only when there are no displays.
    static func displayIndex(of displays: [CGRect], frontWindow: CGRect?, pointer: CGPoint?) -> Int? {
        if let frontWindow {
            let covered = displays.map { display -> Double in
                let overlap = display.intersection(frontWindow)
                return overlap.isNull ? 0 : overlap.width * overlap.height
            }
            if let most = covered.max(), most > 0 { return covered.firstIndex(of: most) }
        }
        if let pointer, let index = displays.firstIndex(where: { $0.contains(pointer) }) { return index }
        return displays.isEmpty ? nil : 0
    }

    /// The frontmost app's front window in global Quartz points. Reads bounds only, which needs no
    /// Screen Recording permission.
    static func frontWindowBounds() -> CGRect? {
#if os(macOS)
        guard let processID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              processID != ProcessInfo.processInfo.processIdentifier,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let front = windows.first {
            ($0[kCGWindowOwnerPID as String] as? Int32) == processID && ($0[kCGWindowLayer as String] as? Int) == 0
        }
        return (front?[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
#else
        nil
#endif
    }

    /// Every display in global Quartz points, as `CGEvent` places them.
    static func activeDisplays() -> [DesktopRect] {
#if os(macOS)
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            let bounds = CGDisplayBounds(id)
            return DesktopRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height, displayID: id)
        }
#else
        []
#endif
    }

    private static func clamp(x: Double, y: Double, into display: DesktopRect) -> (x: Double, y: Double) {
        let minX = display.x
        let maxX = display.x + max(0, display.width - 1)
        let minY = display.y
        let maxY = display.y + max(0, display.height - 1)
        return (min(max(x, minX), maxX), min(max(y, minY), maxY))
    }
}

// MARK: In-RAM secure-field pixel masking

#if os(macOS)
public enum LiveScreenMasker {
    /// Paints opaque black rectangles over any known protected / password control rectangles
    /// strictly in memory before JPEG encoding so secret fields never leave the Mac.
    /// Returns `nil` when it cannot paint them: an unmasked image must never take its place.
    public static func maskSensitiveRegions(
        in cgImage: CGImage,
        displayFrame: DesktopRect,
        maskedRects: [DesktopRect]
    ) -> CGImage? {
        guard !maskedRects.isEmpty else { return cgImage }
        guard displayFrame.width > 0, displayFrame.height > 0,
              cgImage.width > 0, cgImage.height > 0 else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))

        let scaleX = Double(width) / displayFrame.width
        let scaleY = Double(height) / displayFrame.height
        for rect in maskedRects {
            // Convert Quartz top-left rect to CGContext bottom-left pixel rect with a 4 px safety pad.
            let localX = (rect.x - displayFrame.x) * scaleX - 4
            let localTopY = (rect.y - displayFrame.y) * scaleY - 4
            let w = rect.width * scaleX + 8
            let h = rect.height * scaleY + 8
            let cgY = Double(height) - localTopY - h
            let box = CGRect(x: localX, y: cgY, width: w, height: h)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            if !box.isNull && !box.isEmpty {
                ctx.fill(box)
            }
        }
        return ctx.makeImage()
    }
}
#endif

// MARK: Change-gated ephemeral screen ring (0 ms latest frame lookup on turn)

/// Thread-safe, memory-only 1-slot latest screen frame cache (change-gated by hash) so
/// non-Realtime vision brains (Claude, GPT-4o, Ollama) get an instant fresh frame on turn without
/// waiting for a new capture round-trip, and wipes immediately on handover/sensitive-app/close.
public final class LiveScreenRing: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: LiveCapturedFrame?
    private var clearCount: UInt64 = 0

    public init() {}

    /// Changes on every `clear()`. Read it before a capture and pass it to `ingest(_:capturedIn:)`.
    public var generation: UInt64 { lock.withLock { clearCount } }

    /// Stores a frame only if the ring was not cleared since its capture began, so a capture that
    /// was in flight when privacy paused never comes back. Returns `false` when it must be dropped.
    public func ingest(_ frame: LiveCapturedFrame, capturedIn generation: UInt64) -> Bool {
        lock.withLock {
            guard clearCount == generation else { return false }
            latest = frame
            return true
        }
    }

    /// Stores `frame` if its hash differs from the currently cached frame. Returns `true` if changed.
    @discardableResult
    public func ingest(_ frame: LiveCapturedFrame) -> Bool {
        lock.withLock {
            if latest?.frameHash == frame.frameHash {
                latest?.capturedAt = frame.capturedAt
                return false
            }
            latest = frame
            return true
        }
    }

    public func latestFrame(maxAge: TimeInterval = 4.0, now: Date = .now) -> LiveCapturedFrame? {
        lock.withLock {
            guard let frame = latest else { return nil }
            let age = now.timeIntervalSince(frame.capturedAt)
            guard age >= 0, age <= maxAge else { return nil }
            return frame
        }
    }

    public func latestGeometry() -> LiveCapturedFrame? {
        lock.withLock { latest }
    }

    public func clear() {
        lock.withLock {
            latest = nil
            clearCount &+= 1
        }
    }
}

// MARK: Non-prompting Live readiness probe (exact TCC status of Muster.app)

public struct LiveReadinessReport: Equatable, Sendable {
    public var microphoneAuthorized: Bool
    public var speechAuthorized: Bool
    public var onDeviceSpeechAvailable: Bool
    public var accessibilityTrusted: Bool
    public var screenRecordingGranted: Bool
    public var cameraAuthorized: Bool

    public init(
        microphoneAuthorized: Bool,
        speechAuthorized: Bool,
        onDeviceSpeechAvailable: Bool,
        accessibilityTrusted: Bool,
        screenRecordingGranted: Bool,
        cameraAuthorized: Bool
    ) {
        self.microphoneAuthorized = microphoneAuthorized
        self.speechAuthorized = speechAuthorized
        self.onDeviceSpeechAvailable = onDeviceSpeechAvailable
        self.accessibilityTrusted = accessibilityTrusted
        self.screenRecordingGranted = screenRecordingGranted
        self.cameraAuthorized = cameraAuthorized
    }

    public var missingForStandardLive: [String] {
        var list: [String] = []
        if !microphoneAuthorized { list.append("Microphone") }
        if !speechAuthorized { list.append("Speech Recognition") }
        if !onDeviceSpeechAvailable { list.append("On-device Dictation/Speech pack") }
        return list
    }

    public var missingForFullLiveDrive: [String] {
        var list = missingForStandardLive
        if !accessibilityTrusted { list.append("Accessibility") }
        if !screenRecordingGranted { list.append("Screen Recording") }
        return list
    }

    /// Queries current macOS authorization statuses WITHOUT triggering any system permission dialogs.
    public static func probeCurrent(locale: Locale = .current) -> LiveReadinessReport {
#if os(macOS)
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        let rec = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer()
        let onDevice = rec?.supportsOnDeviceRecognition == true
        let ax = AXIsProcessTrusted()
        let screen = CGPreflightScreenCaptureAccess()
        let cam = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        return LiveReadinessReport(
            microphoneAuthorized: mic,
            speechAuthorized: speech,
            onDeviceSpeechAvailable: onDevice,
            accessibilityTrusted: ax,
            screenRecordingGranted: screen,
            cameraAuthorized: cam
        )
#else
        LiveReadinessReport(
            microphoneAuthorized: false, speechAuthorized: false, onDeviceSpeechAvailable: false,
            accessibilityTrusted: false, screenRecordingGranted: false, cameraAuthorized: false
        )
#endif
    }
}

public protocol LiveScreenFrameCapturing: Sendable {
    var isAvailable: Bool { get }
    func captureScreenFrame(maxDimension: Int, maxBytes: Int) async -> LiveCapturedFrame?
    func captureScreenFrame(maxDimension: Int, maxBytes: Int, maskedRects: [DesktopRect]) async -> LiveCapturedFrame?
}

public extension LiveScreenFrameCapturing {
    func captureScreenFrame(maxDimension: Int, maxBytes: Int, maskedRects: [DesktopRect]) async -> LiveCapturedFrame? {
        await captureScreenFrame(maxDimension: maxDimension, maxBytes: maxBytes)
    }
}

#if os(macOS)
/// Real macOS 14+ ScreenCaptureKit full-display ephemeral capturer for Full Live (ADR 0061).
/// Strictly memory-only, excludes Muster's own floating HUD if desired, validates JPEG header,
/// and fails closed when Screen Recording permission is absent.
public struct SystemLiveScreenCapturer: LiveScreenFrameCapturing {
    public init() {}

    public var isAvailable: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func captureScreenFrame(
        maxDimension: Int = 1_024,
        maxBytes: Int = GeminiLiveTransport.maxVisionFrameBytes
    ) async -> LiveCapturedFrame? {
        await captureScreenFrame(maxDimension: maxDimension, maxBytes: maxBytes, maskedRects: [])
    }

    public func captureScreenFrame(
        maxDimension: Int = 1_024,
        maxBytes: Int = GeminiLiveTransport.maxVisionFrameBytes,
        maskedRects: [DesktopRect]
    ) async -> LiveCapturedFrame? {
        guard isAvailable else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let index = LiveScreenCoordinateMapper.displayIndex(
                of: content.displays.map(\.frame),
                frontWindow: LiveScreenCoordinateMapper.frontWindowBounds(),
                pointer: CGEvent(source: nil)?.location
            ) else { return nil }
            let display = content.displays[index]
            let displayRect = DesktopRect(
                x: display.frame.origin.x,
                y: display.frame.origin.y,
                width: display.frame.width,
                height: display.frame.height,
                displayID: display.displayID,
                scale: Double(display.width) / max(1.0, display.frame.width)
            )
            // A password manager beside the frontmost app is on screen too: leave every window of
            // it out of the image, including one that opens while this capture runs.
            let sensitive = content.applications.filter {
                LiveSensitiveAppFilter.sensitiveAppName(bundleID: $0.bundleIdentifier, appName: $0.applicationName) != nil
            }
            let filter = SCContentFilter(display: display, excludingApplications: sensitive, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.showsCursor = true
            config.capturesAudio = false
            let longest = max(display.width, display.height)
            let scale = longest > maxDimension ? Double(maxDimension) / Double(longest) : 1.0
            config.width = max(1, Int((Double(display.width) * scale).rounded()))
            config.height = max(1, Int((Double(display.height) * scale).rounded()))

            let rawImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let maskedImage = LiveScreenMasker.maskSensitiveRegions(
                in: rawImage, displayFrame: displayRect, maskedRects: maskedRects
            ), let jpeg = Self.encodeJPEG(cgImage: maskedImage, maxBytes: maxBytes),
                  GeminiLiveTransport.isValidJPEG(jpeg) else {
                return nil
            }
            let hash = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
            return LiveCapturedFrame(
                jpegData: jpeg,
                frameHash: hash,
                width: maskedImage.width,
                height: maskedImage.height,
                displayFrame: displayRect,
                capturedAt: .now
            )
        } catch {
            return nil
        }
    }

    static func encodeJPEG(cgImage: CGImage, maxBytes: Int) -> Data? {
        for quality in [0.68, 0.52, 0.38] {
            let buffer = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { continue }
            let data = buffer as Data
            if data.count <= maxBytes, GeminiLiveTransport.isValidJPEG(data) {
                return data
            }
        }
        return nil
    }
}
#endif

// MARK: Ephemeral In-Memory Camera Capturer (AVCaptureSession)

public enum LiveCameraEvent: Equatable, Sendable {
    case frame(LiveCapturedFrame)
    case gesture(LiveTriggerDetection)
    case permissionDenied(String)
    case error(String)
}

public protocol LiveCameraCapturing: AnyObject, Sendable {
    var isRunning: Bool { get }
    func start(
        fps: Double,
        emitJPEGFrames: Bool,
        detectHandGestures: Bool,
        onEvent: @escaping @Sendable (LiveCameraEvent) -> Void
    ) async throws
    func stop()
}

#if os(macOS)
/// Real macOS `AVCaptureSession` ephemeral camera capturer (ADR 0061).
/// Frames live strictly in RAM (never saved to disk), throttled to 1–2 fps, and hardware capture
/// stops immediately on `stop()`, turning off the Mac's camera indicator LED.
public final class AVCaptureSessionCameraCapturer: NSObject, LiveCameraCapturing, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public static let maxCameraFrameBytes = 100_000

    private let lock = NSLock()
    private let videoQueue = DispatchQueue(label: "app.muster.live.camera", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var session: AVCaptureSession?
    private var onEvent: (@Sendable (LiveCameraEvent) -> Void)?
    private var minFrameInterval: TimeInterval = 0.75
    private var emitJPEGFrames = false
    private var detectHandGestures = false
    private var lastFrameAt: Date = .distantPast
    private var lastGestureAt: Date = .distantPast
    private var _running = false

    public var isRunning: Bool { lock.withLock { _running } }

    public override init() {
        super.init()
    }

    public func start(
        fps: Double = 1.5,
        emitJPEGFrames: Bool,
        detectHandGestures: Bool,
        onEvent: @escaping @Sendable (LiveCameraEvent) -> Void
    ) async throws {
        stop()
        let authorized = await Self.requestCameraAuthorization()
        guard authorized else {
            onEvent(.permissionDenied("Camera permission is denied in System Settings ▸ Privacy & Security ▸ Camera."))
            throw CallError.notAllowed("Camera permission is denied.")
        }
        try Task.checkCancellation()

        guard let device = AVCaptureDevice.default(for: .video) else {
            onEvent(.error("No camera is available on this Mac."))
            throw CallError.unavailable
        }

        let captureSession = AVCaptureSession()
        captureSession.beginConfiguration()
        if captureSession.canSetSessionPreset(.vga640x480) {
            captureSession.sessionPreset = .vga640x480
        } else if captureSession.canSetSessionPreset(.medium) {
            captureSession.sessionPreset = .medium
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            throw CallError.unavailable
        }
        captureSession.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        ]
        output.setSampleBufferDelegate(self, queue: videoQueue)
        guard captureSession.canAddOutput(output) else {
            captureSession.commitConfiguration()
            throw CallError.unavailable
        }
        captureSession.addOutput(output)
        captureSession.commitConfiguration()

        let clampedFPS = max(0.5, min(fps, 2.0))
        lock.withLock {
            self.session = captureSession
            self.onEvent = onEvent
            self.minFrameInterval = 1.0 / clampedFPS
            self.emitJPEGFrames = emitJPEGFrames
            self.detectHandGestures = detectHandGestures
            self.lastFrameAt = .distantPast
            self.lastGestureAt = .distantPast
            self._running = true
        }
        videoQueue.async {
            captureSession.startRunning()
        }
    }

    public func stop() {
        let oldSession = lock.withLock { () -> AVCaptureSession? in
            defer {
                self.session = nil
                self.onEvent = nil
                self._running = false
            }
            return self.session
        }
        if let oldSession {
            videoQueue.async {
                if oldSession.isRunning {
                    oldSession.stopRunning()
                }
                for input in oldSession.inputs {
                    oldSession.removeInput(input)
                }
                for output in oldSession.outputs {
                    oldSession.removeOutput(output)
                }
            }
        }
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = Date()
        let (active, wantsJPEG, wantsGestures, callback) = lock.withLock {
            () -> (Bool, Bool, Bool, (@Sendable (LiveCameraEvent) -> Void)?) in
            guard _running, now.timeIntervalSince(lastFrameAt) >= minFrameInterval else {
                return (false, false, false, nil)
            }
            lastFrameAt = now
            return (true, emitJPEGFrames, detectHandGestures, onEvent)
        }
        guard active, let callback,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0,
              let cgImage = ciContext.createCGImage(ciImage, from: extent) else {
            return
        }

        if wantsGestures, let detected = LiveHandGestureClassifier.detect(in: cgImage) {
            let shouldEmit = lock.withLock { () -> Bool in
                guard now.timeIntervalSince(lastGestureAt) >= 1.2 else { return false }
                lastGestureAt = now
                return true
            }
            if shouldEmit {
                callback(.gesture(detected))
            }
        }

        if wantsJPEG,
           let jpeg = SystemLiveScreenCapturer.encodeJPEG(cgImage: cgImage, maxBytes: Self.maxCameraFrameBytes) {
            let hash = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
            callback(.frame(LiveCapturedFrame(
                jpegData: jpeg,
                frameHash: hash,
                width: cgImage.width,
                height: cgImage.height
            )))
        }
    }

    private static func requestCameraAuthorization() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}
#endif

// MARK: Native Gemini Live 24 kHz PCM16 audio output player with instant barge-in

public protocol LiveAudioOutputPlaying: AnyObject, Sendable {
    func enqueuePCM16(_ data: Data, sampleRate: Double)
    func stopImmediately()
}

#if os(macOS)
/// Plays Gemini Live native 24 kHz mono PCM16 audio responses via `AVAudioEngine` +
/// `AVAudioPlayerNode`, stopping immediately on user barge-in, kill-switch, or close.
public final class LivePCM24AudioPlayer: LiveAudioOutputPlaying, @unchecked Sendable {
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var attached = false
    private var currentSampleRate: Double = 24_000

    public init() {}

    public func enqueuePCM16(_ data: Data, sampleRate: Double = 24_000) {
        guard !data.isEmpty, data.count >= 2 else { return }
        let frameCount = AVAudioFrameCount(data.count / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channelData = buffer.floatChannelData?[0] else { return }

        buffer.frameLength = frameCount
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<Int(frameCount) {
                channelData[i] = Float(samples[i]) / 32768.0
            }
        }

        lock.withLock {
            if !attached || abs(currentSampleRate - sampleRate) > 1 {
                if engine.isRunning { engine.stop() }
                if attached {
                    engine.detach(playerNode)
                }
                engine.attach(playerNode)
                engine.connect(playerNode, to: engine.mainMixerNode, format: format)
                attached = true
                currentSampleRate = sampleRate
            }
            if !engine.isRunning {
                try? engine.start()
            }
            if !playerNode.isPlaying {
                playerNode.play()
            }
            playerNode.scheduleBuffer(buffer)
        }
    }

    public func stopImmediately() {
        lock.withLock {
            if playerNode.isPlaying {
                playerNode.stop()
            }
            if engine.isRunning {
                engine.stop()
            }
        }
    }
}
#endif
