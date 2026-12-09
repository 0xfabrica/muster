import Foundation
@testable import MusterCore
import Testing

/// Hears what the test scripts, one turn per call, then waits until it is stopped.
final class ScriptedListener: CallListening, @unchecked Sendable {
    private let lock = NSLock()
    private var turns: [String]
    private var stopped = false
    private(set) var stops = 0

    init(_ turns: [String]) { self.turns = turns }

    func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
        level(0.5)
        if let next = lock.withLock({ turns.isEmpty ? nil : turns.removeFirst() }) { return next }
        while !lock.withLock({ stopped }) { try? await Task.sleep(for: .milliseconds(10)) }
        lock.withLock { stopped = false }
        return nil
    }

    func stop() {
        lock.withLock {
            stopped = true
            stops += 1
        }
    }
}

/// A call: listen, send, say the answer, listen again (ADR 0042).
@MainActor
@Suite("Calls", .serialized)
struct CallTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func model(_ provider: ScriptedProvider, voice: FakeVoice) -> AppModel {
        AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, voice: voice
        )
    }

    @Test func whatIsSaidIsSentAndTheAnswerIsSaidBack() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("**Two** check-ins today.")]])
        let voice = FakeVoice()
        let model = model(provider, voice: voice)
        let agent = try #require(model.agents.first)
        let listener = ScriptedListener(["how many check-ins today?"])
        model.makeListener = { listener }

        model.startCall(with: agent.id)
        await eventually { voice.spoken.count == 1 && model.call?.phase == .listening }

        let asked = try #require(model.messages(for: agent.id).first { $0.role == .user })
        #expect(asked.content == "how many check-ins today?")
        // The teammate is told it was said aloud; the bubble shows only the words.
        #expect(asked.context?.contains("Said aloud in a call") == true)
        #expect(voice.spoken.first?.text == "Two check-ins today.")

        model.endCall()
        #expect(model.call == nil)
        #expect(listener.stops > 0)
    }

    @Test func mutingStopsListeningUntilUnmuted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(ScriptedProvider([]), voice: FakeVoice())
        let agent = try #require(model.agents.first)
        let listener = ScriptedListener([])
        model.makeListener = { listener }
        model.startCall(with: agent.id)
        await eventually { model.callLevel > 0 }

        model.toggleCallMute()
        #expect(model.call?.muted == true)
        #expect(model.call?.status == "Muted")
        #expect(listener.stops == 1)
        model.toggleCallMute()
        #expect(model.call?.muted == false)
        model.endCall()
        // Nothing was heard, so nothing was sent.
        #expect(model.messages(for: agent.id).allSatisfy { $0.role != .user })
    }

    @Test func aRefusedMicrophoneEndsTheCallWithAReason() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        final class Refused: CallListening, @unchecked Sendable {
            func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
                throw CallError.notAllowed("the microphone")
            }
            func stop() {}
        }
        let model = model(ScriptedProvider([]), voice: FakeVoice())
        let agent = try #require(model.agents.first)
        model.makeListener = { Refused() }
        model.startCall(with: agent.id)
        await eventually { model.call == nil }
        let notice = try #require(model.messages(for: agent.id).last)
        #expect(notice.isError)
        #expect(notice.content.contains("Privacy & Security"))
    }
}
