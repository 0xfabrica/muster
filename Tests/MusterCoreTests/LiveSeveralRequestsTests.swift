import Foundation
import Testing
@testable import MusterCore

/// Live over a whole conversation: several requests, spoken replies and taking control in between.
@MainActor
@Suite("Live keeps listening and does every request", .serialized)
struct LiveSeveralRequestsTests {
    /// Answers each request when the test lets it, and remembers what it was asked.
    private final class Brain: ChatProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [AsyncThrowingStream<StreamEvent, Error>.Continuation] = []
        private var _asked: [String] = []
        private var holds: Bool
        init(holds: Bool) { self.holds = holds }
        var asked: [String] { lock.withLock { _asked } }

        func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
            AsyncThrowingStream { continuation in
                let hold = lock.withLock { () -> Bool in
                    _asked.append(turns.last { $0.role == .user }?.content ?? "")
                    if holds { waiting.append(continuation) }
                    return holds
                }
                if !hold { Self.answer(continuation) }
            }
        }
        func answerNext() {
            let next = lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }
            next.map(Self.answer)
        }
        private static func answer(_ continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation) {
            continuation.yield(.text("Hecho."))
            continuation.finish()
        }
        func models() async throws -> [String] { [] }
    }

    /// A voice that never says it finished, as a stuck speech engine would.
    private final class StuckVoice: VoiceSpeaker, @unchecked Sendable {
        func speak(_ text: String, voice: String?) async { try? await Task.sleep(for: .seconds(600)) }
        func stop() {}
        func voices() -> [String] { [] }
    }

    private final class Listener: LiveListening, @unchecked Sendable {
        func start(locale: Locale, endpointingPause: TimeInterval, onEvent: @escaping @Sendable (LiveAudioEvent) -> Void) async throws {}
        func setMuted(_ muted: Bool) {}
        func setOutputDucking(_ active: Bool) {}
        func stop() {}
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    private func start(
        _ brain: Brain, voice: any VoiceSpeaker = FakeVoice(), spoken: Bool = false, fullLive: Bool = false
    ) async throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("muster-several-\(UUID().uuidString)")
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed, makeProvider: { _, _ in brain }, voice: voice
        )
        model.setComputerUse(fullLive)
        model.makeLiveListener = { Listener() }
        let id = try #require(model.agents.first?.id)
        model.startLive(for: id, desktopMode: fullLive ? .drive : nil, permissions: LivePermissions(
            allowSpokenOutput: spoken, allowFullLiveDrive: fullLive
        ))
        #expect(await eventually { model.liveSession?.micState == .listening })
        return model
    }

    private func asked(_ brain: Brain, _ text: String) -> Bool { brain.asked.contains { $0.contains(text) } }

    @Test func liveStillListensAfterEverySpokenReply() async throws {
        let brain = Brain(holds: false)
        let model = try await start(brain, spoken: true)
        for (number, request) in ["busca hoteles en Madrid", "dime qué tiempo hace", "resume mis notas"].enumerated() {
            model.submitLiveUtterance(request)
            #expect(await eventually { brain.asked.count == number + 1 }, "never heard “\(request)”")
            #expect(await eventually { model.liveSession?.workState == .idle && model.liveSession?.micState == .listening && model.liveSpokenOutputText == nil })
        }
        model.stopLive()
    }

    @Test func requestsMadeWhileWorkingWaitTheirTurn() async throws {
        let brain = Brain(holds: true)
        let model = try await start(brain)
        model.submitLiveUtterance("busca hoteles en Madrid")
        #expect(await eventually { brain.asked.count == 1 })
        model.submitLiveUtterance("dime qué tiempo hace")
        model.submitLiveUtterance("resume mis notas")
        try await Task.sleep(for: .milliseconds(50))
        #expect(brain.asked.count == 1, "the first request keeps going")
        #expect(model.liveSession?.queuedInstructions == ["dime qué tiempo hace", "resume mis notas"])

        brain.answerNext()
        #expect(await eventually { brain.asked.count == 2 })
        #expect(asked(brain, "qué tiempo hace"))
        brain.answerNext()
        #expect(await eventually { brain.asked.count == 3 })
        #expect(asked(brain, "mis notas"))
        brain.answerNext()
        #expect(await eventually { model.liveSession?.workState == .idle })
        #expect(model.liveSession?.queuedInstructions.isEmpty == true)
        model.stopLive()
    }

    @Test func aWaitingRequestOutlivesAChatMessageInBetween() async throws {
        let brain = Brain(holds: true)
        let model = try await start(brain, voice: StuckVoice(), spoken: true)
        let id = try #require(model.agents.first?.id)
        model.submitLiveUtterance("busca hoteles en Madrid")
        #expect(await eventually { brain.asked.count == 1 })
        model.submitLiveUtterance("resume mis notas")
        brain.answerNext()
        #expect(await eventually { model.liveSpokenOutputText != nil })
        model.send("hola por el chat", to: id)
        #expect(await eventually { brain.asked.count == 2 })
        // The spoken reply ends while the chat reply is still being written.
        model.liveSpeechTask?.cancel()
        model.toggleLiveMute()
        model.toggleLiveMute()
        #expect(model.liveSession?.queuedInstructions == ["resume mis notas"])
        brain.answerNext()
        #expect(await eventually { asked(brain, "mis notas") })
        model.stopLive()
    }

    @Test func waitingRequestsAlsoRunAfterASpokenReply() async throws {
        let brain = Brain(holds: true)
        let model = try await start(brain, spoken: true)
        model.submitLiveUtterance("busca hoteles en Madrid")
        #expect(await eventually { brain.asked.count == 1 })
        model.submitLiveUtterance("resume mis notas")
        brain.answerNext()
        #expect(await eventually { asked(brain, "mis notas") })
        model.stopLive()
    }

    @Test func aCorrectionStillReplacesAndStopForgetsWhatWaits() async throws {
        let brain = Brain(holds: true)
        let model = try await start(brain)
        model.submitLiveUtterance("busca hoteles en Madrid")
        #expect(await eventually { brain.asked.count == 1 })
        model.submitLiveUtterance("resume mis notas")
        model.submitLiveUtterance("mejor en Barcelona")
        #expect(await eventually { asked(brain, "Barcelona") }, "a correction does not wait")
        #expect(model.liveSession?.queuedInstructions == ["resume mis notas"])

        model.submitLiveUtterance("para")
        #expect(model.liveSession?.queuedInstructions.isEmpty == true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!asked(brain, "mis notas"))
        model.submitLiveUtterance("dime qué tiempo hace")
        #expect(await eventually { asked(brain, "qué tiempo hace") }, "and Live takes the next one")
        model.stopLive()
    }

    @Test func askingAgainAfterTakingControlResumesDrive() async throws {
        let brain = Brain(holds: true)
        let model = try await start(brain, fullLive: true)
        model.triggerDriveKillSwitch(reason: .humanPointerInput)
        #expect(model.liveSession?.isFullLiveDriveActive == false)
        model.submitLiveUtterance("busca hoteles en Madrid")
        #expect(model.liveSession?.isFullLiveDriveActive == true)
        #expect(await eventually { brain.asked.count == 1 })
        model.stopLive()
    }

    @Test func wordsSpokenBeforeTakingControlDoNotResumeDrive() async throws {
        let model = try await start(Brain(holds: true), fullLive: true)
        let before = model.liveMonotonicNanos()
        model.triggerDriveKillSwitch(reason: .humanPointerInput)
        model.submitLiveUtterance("y luego haz clic ahí", speechEndNanos: before)
        #expect(model.liveSession?.isFullLiveDriveActive == false)
        model.stopLive()
    }

    @Test func aVoiceThatNeverFinishesDoesNotLeaveLiveDeaf() async throws {
        let brain = Brain(holds: false)
        let model = try await start(brain, voice: StuckVoice(), spoken: true)
        model.liveSpokenReplyLimit = { _ in .milliseconds(50) }
        model.submitLiveUtterance("busca hoteles en Madrid")
        #expect(await eventually { model.liveSpokenOutputText != nil })
        #expect(await eventually { model.liveSpokenOutputText == nil && model.liveSession?.micState == .listening })
        model.submitLiveUtterance("resume mis notas")
        #expect(await eventually { asked(brain, "mis notas") })
        model.stopLive()
    }

    @Test func muteWorksWhileAReplyIsSpoken() async throws {
        let brain = Brain(holds: false)
        let model = try await start(brain, voice: StuckVoice(), spoken: true)
        model.submitLiveUtterance("busca hoteles en Madrid")
        #expect(await eventually { model.liveSession?.micState == .pausedForSpeechOutput })
        model.toggleLiveMute()
        #expect(model.liveSession?.micState == .muted)
        model.stopLive()
    }
}
