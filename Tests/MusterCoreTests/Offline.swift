import Foundation
import MusterCore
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
        makeSocket: @escaping @Sendable () -> any ChatSocket = { Offline.Socket() },
        audio: any AudioPlaying = MacAudioPlayer(),
        google: (any GoogleAPI)? = nil,
        googleFor: (@Sendable (GoogleAccount) -> any GoogleAPI)? = nil,
        desktop: any DesktopReader = AgentDesktop(),
        firstLaunchBrains: [LocalBrain] = [],
        sendMail: @escaping MailSending = { account, _, _, _ in throw Offline.leaving("sendMail", URL(string: "smtp://\(account.host)")) },
        fetchGitHubPR: @escaping GitHubPR.Fetching = { ref in throw Offline.leaving("fetchGitHubPR", ref.url) },
        fetchGitHubPRStatus: @escaping GitHubPR.StatusFetching = { ref in throw Offline.leaving("fetchGitHubPRStatus", ref.url) }
    ) -> AppModel {
        AppModel(
            store: store, secrets: secrets, makeProvider: makeProvider, readWeb: readWeb, clock: clock,
            makeConnectorClient: makeConnectorClient, oauthFetch: oauthFetch, pause: pause, macApps: macApps,
            voice: voice, speechFetch: speechFetch, telegramFetch: telegramFetch, slackFetch: slackFetch,
            makeSocket: makeSocket, audio: audio, google: google, googleFor: googleFor, desktop: desktop,
            firstLaunchBrains: firstLaunchBrains, sendMail: sendMail, fetchGitHubPR: fetchGitHubPR,
            fetchGitHubPRStatus: fetchGitHubPRStatus
        )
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

    struct Socket: ChatSocket {
        func connect(to url: URL) async throws { throw Offline.leaving("makeSocket", url) }
        func receive() async throws -> String { throw Offline.leaving("makeSocket", nil) }
        func send(_ text: String) async throws { throw Offline.leaving("makeSocket", nil) }
        func close() {}
    }
}
