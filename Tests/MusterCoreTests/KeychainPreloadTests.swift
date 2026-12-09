import Foundation
import MusterCore
import Testing

/// The Keychain can put up a password dialog. Reading it must never happen while the window is
/// being built, so launch reads it off the main thread and the UI waits instead of guessing.
@MainActor
@Suite("Keychain preload", .serialized)
struct KeychainPreloadTests {
    /// A store that takes a while, like a Keychain read behind a dialog.
    final class SlowSecrets: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var reads = 0

        var answersAtOnce: Bool { false }

        func secret(for key: String) -> String? {
            lock.withLock { reads += 1 }
            Thread.sleep(forTimeInterval: 0.3)
            return "sk-slow"
        }

        func setSecret(_ value: String?, for key: String) throws {}
    }

    @Test func launchDoesNotWaitForTheKeychain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        let secrets = SlowSecrets()

        let start = ContinuousClock.now
        let model = AppModel.offline(
            store: store, secrets: secrets, makeProvider: { _, _ in ScriptedProvider([], failure: nil) }
        )
        let launch = ContinuousClock.now - start

        // A synchronous read would take at least 0.3 s for the first key alone.
        #expect(launch < .milliseconds(250))
        #expect(model.keysReady == false)
        // Until the read lands, "no key" is not a conclusion: no missing-key notice yet.
        let agent = try #require(model.agents.first)
        #expect(model.needsKey(agent) == false)

        // The reads land in the background, one 0.3 s read per saved secret. How long they take
        // depends on how busy the machine is (the whole suite runs in parallel), and is not what
        // this test checks: launch not waiting for them is, above. So the deadline only guards
        // against a hang.
        let deadline = ContinuousClock.now + .seconds(30)
        while !model.keysReady, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.keysReady)
        #expect(model.apiKey(for: agent.providerID) == "sk-slow")
        #expect(model.needsKey(agent) == false)
    }

    /// A message sent while the Keychain is still being read waits for the answer; it does not make
    /// the main thread block on a dialog.
    @Test func aTurnWaitsForTheKeysInsteadOfBlocking() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        let secrets = SlowSecrets()
        let provider = ScriptedProvider([[.text("Ready.")]])
        let model = AppModel.offline(
            store: store, secrets: secrets, makeProvider: { _, _ in provider }
        )
        let agent = try #require(model.agents.first)

        let start = ContinuousClock.now
        model.send("hello", to: agent.id)
        let send = ContinuousClock.now - start
        #expect(send < .milliseconds(100))
        #expect(model.isStreaming(agent.id))
        #expect(provider.received.isEmpty)

        await model.waitForReply(agent.id)
        #expect(provider.received.count == 1)
        #expect(model.messages(for: agent.id).last?.content == "Ready.")
        #expect(model.keysReady)
    }
}
