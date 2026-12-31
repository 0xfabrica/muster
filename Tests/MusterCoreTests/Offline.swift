import Foundation
@testable import MusterCore
import Testing

/// Tests never leave the Mac. `AppModel`'s own defaults are the real ways out (brains, connectors,
/// web, sign-ins, Google, voices, Telegram, Slack, mail), so every test builds its model here:
/// the same parameters, but each way out a test does not hand in fails the test and names where
/// it was going. Connectors are the exception: the demo crew carries some, and a teammate that
/// reaches one finds it with no tools.
///
/// Why: a voice test with an empty key once called the real OpenAI when the key preload won a
/// race, and the live call crashed the suite only when `AppModel` changed shape. A call nobody
/// meant to make should fail loudly, not pass.
/// `scripts/test-offline.sh` checks the same from outside, for anything this does not cover.
extension AppModel {
    static func offline(
        store: StateStore,
        secrets: any SecretStore,
        makeProvider: @escaping ProviderFactory = { config, _ in Offline.Provider(name: config.name, url: config.baseURL) },
        readWeb: @escaping WebReading = { url in throw Offline.leaving("read_web", url) },
        clock: @escaping @Sendable () -> Date = { .now },
        makeConnectorClient: @escaping ConnectorClientFactory = { _, _ in FakeMCPClient(tools: []) },
        oauthFetch: @escaping HTTPFetch = { request in throw Offline.leaving("oauthFetch", request.url) },
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        macApps: any MacAppsBridge = SystemMacApps(),
        voice: any VoiceSpeaker = MacVoice(),
        speechFetch: @escaping @Sendable (URLRequest) async throws -> Data = { request in
            throw Offline.leaving("speechFetch", request.url)
        },
        telegramFetch: @escaping @Sendable (URLRequest) async throws -> Data = { request in
            throw Offline.leaving("telegramFetch", request.url)
        },
        slackFetch: @escaping @Sendable (URLRequest) async throws -> Data = { request in
            throw Offline.leaving("slackFetch", request.url)
        },
        imageFetch: @escaping @Sendable (URLRequest) async throws -> Data = { request in
            throw Offline.leaving("imageFetch", request.url)
        },
        makeSocket: @escaping @Sendable () -> any ChatSocket = { Offline.Socket() },
        audio: any AudioPlaying = MacAudioPlayer(),
        google: (any GoogleAPI)? = nil,
        googleFor: (@Sendable (GoogleAccount) -> any GoogleAPI)? = nil,
        desktop: any DesktopReader = AgentDesktop(),
        nativeDesktopObserver: any DesktopObserver = UnavailableDesktopObserver(),
        nativeDesktopExecutor: (any DesktopExecutor)? = nil,
        desktopCapturer: (any DesktopCapturer)? = nil,
        desktopWaitUntil: DesktopDeadlineWait? = nil,
        firstLaunchBrains: [LocalBrain] = [],
        sendMail: @escaping MailSending = { account, _, _, _ in throw Offline.leaving("sendMail", URL(string: "smtp://\(account.host)")) },
        fetchGitHubPR: @escaping GitHubPR.Fetching = { ref in throw Offline.leaving("fetchGitHubPR", ref.url) },
        fetchGitHubPRStatus: @escaping GitHubPR.StatusFetching = { ref in throw Offline.leaving("fetchGitHubPRStatus", ref.url) },
        xFetch: @escaping HTTPFetch = { request in throw Offline.leaving("xFetch", request.url) }
    ) -> AppModel {
        let resolvedExecutor: any DesktopExecutor = nativeDesktopExecutor
            ?? (nativeDesktopObserver as? any DesktopExecutor)
            ?? ReadOnlyDesktopExecutor(backendKind: nativeDesktopObserver.backendKind)
        let resolvedCapturer: any DesktopCapturer = desktopCapturer
            ?? (nativeDesktopObserver as? any DesktopCapturer)
            ?? UnavailableDesktopCapturer()
        let model = AppModel(
            store: store, secrets: secrets, makeProvider: makeProvider, readWeb: readWeb, clock: clock,
            makeConnectorClient: makeConnectorClient, oauthFetch: oauthFetch, pause: pause, macApps: macApps,
            voice: voice, speechFetch: speechFetch, telegramFetch: telegramFetch, slackFetch: slackFetch,
            imageFetch: imageFetch,
            makeSocket: makeSocket, audio: audio, google: google, googleFor: googleFor, desktop: desktop,
            nativeDesktopObserver: nativeDesktopObserver,
            nativeDesktopExecutor: resolvedExecutor,
            desktopCapturer: resolvedCapturer,
            desktopWaitUntil: desktopWaitUntil,
            firstLaunchBrains: firstLaunchBrains, sendMail: sendMail, fetchGitHubPR: fetchGitHubPR,
            fetchGitHubPRStatus: fetchGitHubPRStatus, xFetch: xFetch
        )
        model.liveLatencySource = .simulated
        model.fullLivePostActionSettleNanoseconds = 0
        model.makeLiveListener = { Offline.LiveListener() }
        model.liveAppLauncher = Offline.AppLauncher()
        model.makeLiveRealtimeTransport = { _ in Offline.RealtimeTransport() }
        model.makeRemoteTransport = { _ in Offline.RemoteServer() }
        model.scanRemoteHostKey = { throw Offline.leaving("scanRemoteHostKey", URL(string: "ssh://\($0.host)")) }
        return model
    }

    /// The folder on this Mac of a teammate that works here, as nearly every test's does.
    func workspace(for agentID: UUID) -> Workspace {
        guard let space = localWorkspace(for: agentID) else { fatalError("This teammate works in a remote workspace.") }
        return space
    }
}

enum Offline {
    struct Left: Error, CustomStringConvertible {
        let description: String
    }

    /// Fails the running test and hands back the error the call throws.
    static func leaving(_ way: String, _ url: URL?) -> Left {
        let left = Left(description: "\(way) tried to leave the Mac for \(url?.absoluteString ?? "an unknown address"); hand the test a fake")
        Issue.record("\(left.description)")
        return left
    }

    /// A brain the test did not script: any call to it fails the test.
    struct Provider: ChatProvider {
        let name: String
        let url: URL?

        func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
            let left = Offline.leaving("the \(name) brain (\(model))", url)
            return AsyncThrowingStream { $0.finish(throwing: left) }
        }
    }

    struct RemoteServer: RemoteTransport {
        func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
            throw Offline.leaving("a remote workspace", nil)
        }
    }

    struct Socket: ChatSocket {
        func connect(to url: URL) async throws { throw Offline.leaving("makeSocket", url) }
        func receive() async throws -> String { throw Offline.leaving("makeSocket", nil) }
        func send(_ text: String) async throws { throw Offline.leaving("makeSocket", nil) }
        func close() {}
    }

    final class LiveListener: LiveListening, @unchecked Sendable {
        func start(locale: Locale, endpointingPause: TimeInterval, onEvent: @escaping @Sendable (LiveAudioEvent) -> Void) async throws {
            throw CallError.unavailable
        }
        func setMuted(_ muted: Bool) {}
        func setOutputDucking(_ active: Bool) {}
        func stop() {}
    }

    struct AppLauncher: LiveAppLaunching {
        func installedApps() -> [InstalledAppRecord] { [] }
        func frontmostApp() -> DesktopAppInstance? { nil }
        func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
            .notFound(query: query)
        }
    }

    final class RealtimeTransport: LiveRealtimeTransport, @unchecked Sendable {
        var isConnected: Bool { false }
        func connect(
            endpointHost: String,
            model: String,
            apiKey: String,
            instructions: String,
            enableAudioInput: Bool,
            enableVisionFrames: Bool,
            onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
        ) async throws {
            throw Offline.leaving("LiveRealtimeTransport", URL(string: "wss://\(endpointHost)/realtime"))
        }
        func sendUserText(_ text: String) async throws {
            throw Offline.leaving("LiveRealtimeTransport", nil)
        }
        func cancelActiveResponse() async {}
        func disconnect() {}
    }
}

/// Synthetic CallListening fake for deterministic push-to-talk tests (Phase 3).
final class SyntheticPushToTalkListener: CallListening, @unchecked Sendable {
    private let lock = NSLock()
    private var response: Result<String?, any Error>
    private var continuation: CheckedContinuation<String?, any Error>?
    private var _stoppedCount = 0
    private var waitForStop: Bool

    init(transcript: String? = nil, error: (any Error)? = nil, waitForStop: Bool = true) {
        if let error {
            self.response = .failure(error)
        } else {
            self.response = .success(transcript)
        }
        self.waitForStop = waitForStop
    }

    var stoppedCount: Int { lock.withLock { _stoppedCount } }

    func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
        level(0.42)
        if !lock.withLock({ waitForStop }) {
            return try lock.withLock { response }.get()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let immediate: Result<String?, any Error>? = lock.withLock {
                    if _stoppedCount > 0 {
                        return response
                    }
                    continuation = cont
                    return nil
                }
                if let immediate { cont.resume(with: immediate) }
            }
        } onCancel: {
            let pending: CheckedContinuation<String?, any Error>? = lock.withLock {
                let c = continuation
                continuation = nil
                return c
            }
            pending?.resume(throwing: CancellationError())
        }
    }

    func stop() {
        let (pending, res) = lock.withLock { () -> (CheckedContinuation<String?, any Error>?, Result<String?, any Error>) in
            _stoppedCount += 1
            let c = continuation
            continuation = nil
            return (c, response)
        }
        pending?.resume(with: res)
    }
}

extension Trait where Self == ConditionTrait {
    /// About something only a Mac has: its shell and fence, its Keychain and browser, or the little servers for
    /// this Mac alone. On Linux it says that it was skipped.
    static var needsAMac: Self {
        #if os(macOS)
        .enabled(if: true)
        #else
        .disabled("It needs a Mac")
        #endif
    }
}
