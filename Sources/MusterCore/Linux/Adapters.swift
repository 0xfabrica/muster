#if !os(macOS)
import Foundation

// What the engine gets on a system without the Mac's frameworks. Nothing here does anything: each says no
// the way the real one does when macOS does not allow it, so the engine needs no second path (ADR 0078).

/// Why a thing that needs a Mac does not work here.
struct NeedsMac: LocalizedError {
    let what: String
    var errorDescription: String? { "\(what) needs a Mac. Muster Server does not have it." }
}

public final class SystemMacApps: MacAppsBridge {
    public init() {}
    public func access(_ app: MacApp) -> MacAppAccess { .denied }
    public func requestAccess(_ app: MacApp) async -> Bool { false }
    public func events(from start: Date, to end: Date) async throws -> [CalendarEvent] { throw MacAppsError.noAccess(.calendar) }
    public func addEvent(_ event: CalendarEvent, notes: String?) async throws { throw MacAppsError.noAccess(.calendar) }
    public func reminders(includeDone: Bool) async throws -> [ReminderItem] { throw MacAppsError.noAccess(.reminders) }
    public func addReminder(_ reminder: ReminderItem) async throws { throw MacAppsError.noAccess(.reminders) }
    public func contacts(matching query: String) async throws -> [ContactCard] { throw MacAppsError.noAccess(.contacts) }
}

public final class MacVoice: VoiceSpeaker {
    public init() {}
    public func speak(_ text: String, voice: String?) async {}
    public func stop() {}
    public func voices() -> [String] { [] }
}

public final class MacAudioPlayer: AudioPlaying {
    public init() {}
    public func play(_ data: Data) async throws { throw NeedsMac(what: "Sound") }
    public func stop() {}
}

public final class SpeechListener: CallListening {
    public init() {}
    public func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? { throw NeedsMac(what: "Listening") }
    public func stop() {}
}

public final class ContinuousSpeechListener: LiveListening {
    public init() {}
    public func start(locale: Locale, endpointingPause: TimeInterval, onEvent: @escaping @Sendable (LiveAudioEvent) -> Void) async throws {
        throw NeedsMac(what: "Listening")
    }
    public func setMuted(_ muted: Bool) {}
    public func setOutputDucking(_ active: Bool) {}
    public func stop() {}
}

public final class LivePCM24AudioPlayer: LiveAudioOutputPlaying {
    public init() {}
    public func enqueuePCM16(_ data: Data, sampleRate: Double) {}
    public func stopImmediately() {}
}

public final class SoundAnalysisSnapDetector: LiveSoundTriggerDetecting {
    public init() {}
    public func stop() {}
}

public struct SystemLiveScreenCapturer: LiveScreenFrameCapturing {
    public init() {}
    public var isAvailable: Bool { false }
    public func captureScreenFrame(maxDimension: Int, maxBytes: Int) async -> LiveCapturedFrame? { nil }
}

public final class AVCaptureSessionCameraCapturer: LiveCameraCapturing {
    public init() {}
    public var isRunning: Bool { false }
    public func start(
        fps: Double, emitJPEGFrames: Bool, detectHandGestures: Bool, onEvent: @escaping @Sendable (LiveCameraEvent) -> Void
    ) async throws { throw NeedsMac(what: "The camera") }
    public func stop() {}
}

public struct WorkspaceAppLauncher: LiveAppLaunching {
    public init() {}
    public func installedApps() -> [InstalledAppRecord] { [] }
    public func frontmostApp() -> DesktopAppInstance? { nil }
    public func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
        .failed(reason: NeedsMac(what: "Opening apps").localizedDescription)
    }
}

public typealias NativeAXObserver = UnavailableDesktopObserver
public typealias CGEventDriveInputSink = UnavailableDriveInputSink

extension UnavailableDriveInputSink {
    static func currentCursorPoint() -> (x: Double, y: Double)? { nil }
}

public struct SystemAXActionBridge: AXActionBridge {
    public init() {}
    public func performPress(target: DesktopTarget, control: DesktopControl, timeout: TimeInterval) async throws -> DesktopExecutionReport {
        throw DesktopError.notTrusted
    }
    public func performSetValue(
        target: DesktopTarget, control: DesktopControl, text: String, timeout: TimeInterval
    ) async throws -> DesktopExecutionReport { throw DesktopError.notTrusted }
}

public struct SystemScreenCaptureBridge: ScreenCaptureBridge {
    public init() {}
    public var isAvailable: Bool { false }
    public func captureWindow(
        target: DesktopTarget, cropRect: DesktopRect?, expectedWindowBounds: DesktopRect?, maxDimension: Int, maxBytes: Int
    ) async throws -> RawWindowCapture { throw DesktopError.unsupportedCapability("window capture") }
}

/// There is no Keychain here. A server is given a store of its own (`FileSecretStore`).
public struct KeychainSecretStore: SecretStore {
    public init(service: String = "") {}
    public func secret(for key: String) -> String? { nil }
    public func setSecret(_ value: String?, for key: String) throws { throw NeedsMac(what: "The Keychain") }
}

// The little servers for this Mac alone: the calendar feed, routine webhooks, the browser coming back from a
// sign-in and the tools lent to a coding CLI. None of them listens here.

public final class WebhookServer: Sendable {
    public let port: UInt16 = 0
    public func stop() {}
    public static func start(
        port: UInt16, handler: @escaping @Sendable (_ method: String, _ path: String, _ body: String) async -> WebhookReply
    ) async throws -> WebhookServer { throw NeedsMac(what: "A webhook") }
}

public final class CalendarFeedServer: Sendable {
    public let port: UInt16 = 0
    public func stop() {}
    public static func start(port: UInt16, path: String, body: @escaping @Sendable () async -> String) async throws -> CalendarFeedServer {
        throw NeedsMac(what: "The calendar feed")
    }
}

public final class LoopbackReceiver: Sendable {
    public let redirect = URL(string: "http://127.0.0.1")!
    public static func start(path: String = "/callback") async throws -> LoopbackReceiver { throw NeedsMac(what: "Signing in") }
    public func waitForCallback(timeout: TimeInterval = 300) async throws -> URL { throw NeedsMac(what: "Signing in") }
}

public final class MusterMCPBridge: Sendable {
    public typealias ToolLister = @Sendable (UUID) async -> [ToolSpec]
    public typealias ToolCaller = @Sendable (UUID, String, [String: JSONValue]) async -> (text: String, isError: Bool)
    public static func start(listTools: @escaping ToolLister, callTool: @escaping ToolCaller) async throws -> MusterMCPBridge {
        throw NeedsMac(what: "A coding tool of the person's")
    }
    public func stop() {}
    public func endpoint(for agentID: UUID) -> MCPBridgeEndpoint { MCPBridgeEndpoint(url: URL(string: "http://127.0.0.1")!, token: "") }
}

/// A server signs in nowhere. Its workspaces are beside it, behind a socket (`SocketTransport`).
struct OpenSSHTransport: RemoteTransport {
    let endpoint: RemoteEndpoint
    let hostKey: RemoteHostKey
    let publicLine: String
    let privateText: @Sendable () -> String?

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data { throw RemoteError.notSetUp }
    static func scan(_ endpoint: RemoteEndpoint) async throws -> RemoteHostKey { throw RemoteError.notSetUp }
}

/// Writing to a program or a client that has gone is an error to handle. On Linux it also ends the process,
/// unless it says that it does not want to hear of it.
enum BrokenPipes {
    static let areOnlyErrors: Void = { _ = signal(SIGPIPE, SIG_IGN) }()
}
#endif
