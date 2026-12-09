import Foundation
import MusterCore
import Testing

/// Fails the first calls with the given errors, then answers.
final class FlakyProvider: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [Error]
    private let answer: String
    private(set) var turnCounts: [Int] = []

    init(failures: [Error], answer: String = "Here you go.") {
        self.failures = failures
        self.answer = answer
    }

    var calls: Int { lock.withLock { turnCounts.count } }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let failure: Error? = lock.withLock {
            turnCounts.append(turns.count)
            return failures.isEmpty ? nil : failures.removeFirst()
        }
        let answer = answer
        return AsyncThrowingStream { continuation in
            if let failure { continuation.finish(throwing: failure); return }
            continuation.yield(.text(answer))
            continuation.finish()
        }
    }
}

/// Holds its first answer open until the test lets it go, so the person can write meanwhile.
final class HeldProvider: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var received: [[ChatTurn]] = []

    var calls: Int { lock.withLock { received.count } }

    func release() {
        let gate: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            defer { self.gate = nil }
            return self.gate
        }
        gate?.resume()
    }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let first: Bool = lock.withLock {
            received.append(turns)
            return received.count == 1
        }
        return AsyncThrowingStream { continuation in
            Task {
                if first {
                    await withCheckedContinuation { gate in
                        let open: Bool = self.lock.withLock {
                            if self.released { return true }
                            self.gate = gate
                            return false
                        }
                        if open { gate.resume() }
                    }
                    continuation.yield(.text("Checking the deposits."))
                } else {
                    continuation.yield(.text("And the cleaning fee is 120 €."))
                }
                continuation.finish()
            }
        }
    }
}

@MainActor
@Suite("Resilience", .serialized)
struct ResilienceTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func model(_ provider: any ChatProvider) -> AppModel {
        AppModel.offline(
            store: store, secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            pause: { _ in }
        )
    }

    @Test func aPassingHiccupIsRetriedQuietly() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = FlakyProvider(failures: [
            ProviderError.http(status: 503, body: "overloaded"),
            URLError(.networkConnectionLost),
        ])
        let model = model(provider)
        let lead = try #require(model.agents.first)

        model.send("hola", to: lead.id)
        await model.waitForReply(lead.id)

        #expect(provider.calls == 3)
        #expect(model.messages(for: lead.id).map(\.content) == ["hola", "Here you go."])
        #expect(!model.messages(for: lead.id).contains { $0.isError })
    }

    @Test func problemsThatWillNotPassSayWhatToDo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let refused = FlakyProvider(failures: [ProviderError.http(status: 401, body: #"{"error":"invalid api key"}"#)])
        let model = model(refused)
        let lead = try #require(model.agents.first)
        model.send("hola", to: lead.id)
        await model.waitForReply(lead.id)
        #expect(refused.calls == 1)
        let error = try #require(model.messages(for: lead.id).last { $0.isError }?.content)
        #expect(error.contains("key"))
        #expect(error.contains("Settings"))

        #expect(ProviderProblem(URLError(.notConnectedToInternet)) == .offline)
        #expect(ProviderProblem(ProviderError.http(status: 429, body: "")) == .rateLimited)
        #expect(ProviderProblem(ProviderError.http(status: 404, body: "model not found")) == .badModel)
        #expect(ProviderProblem(ProviderError.http(status: 400, body: "The model gpt-6.1-luna is not available on your plan")) == .badModel)
        #expect(ProviderProblem(ProviderError.http(status: 400, body: "This model's maximum context length is 128000 tokens")) == .contextTooLong)
        #expect(ProviderProblem.rateLimited.isPassing && !ProviderProblem.unauthorized.isPassing)
    }

    @Test func anOverflowingConversationIsTrimmedAndTriedOnce() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let lead = try #require(state.agents.first)
        state.updateConversation(for: lead.id) { conversation in
            for index in 0..<30 {
                conversation.messages.append(ChatMessage(role: .user, content: "question \(index)"))
                conversation.messages.append(ChatMessage(role: .assistant, content: "answer \(index)"))
            }
        }
        try store.save(state)
        let provider = FlakyProvider(failures: [ProviderError.http(status: 400, body: "This model's maximum context length is 8192 tokens")])
        let model = model(provider)

        model.send("one more", to: lead.id)
        await model.waitForReply(lead.id)

        #expect(provider.calls == 2)
        #expect(provider.turnCounts[1] < provider.turnCounts[0])
        #expect(model.messages(for: lead.id).last?.content == "Here you go.")
    }

    @Test func writingWhileATeammateWorksJoinsTheNextStep() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = HeldProvider()
        let model = model(provider)
        let lead = try #require(model.agents.first)

        model.send("check the deposits", to: lead.id)
        // Let the first call start, then write again before it answers.
        while provider.calls == 0 { await Task.yield() }
        model.send("and the cleaning fee?", to: lead.id)
        #expect(model.messages(for: lead.id).contains { $0.content == "and the cleaning fee?" })
        provider.release()
        await model.waitForReply(lead.id)

        // The second message got its own answer, with the first exchange in view.
        #expect(provider.calls == 2)
        let second = try #require(provider.received.last)
        #expect(second.contains { $0.content == "and the cleaning fee?" })
        #expect(second.contains { $0.content == "Checking the deposits." })
        #expect(model.messages(for: lead.id).last?.content == "And the cleaning fee is 120 €.")
    }

    @Test func longOutputKeepsItsHeadAndTailAndSaysWhatWasLeftOut() {
        let text = String(repeating: "a", count: 100) + String(repeating: "b", count: 100) + String(repeating: "c", count: 100)
        let kept = Retention.headTail(text, limit: 120)
        #expect(kept.hasPrefix(String(repeating: "a", count: 60)))
        #expect(kept.hasSuffix(String(repeating: "c", count: 60)))
        #expect(kept.contains("180 characters left out"))
        #expect(Retention.headTail("short", limit: 120) == "short")
    }
}

@MainActor
@Suite("Backup brain")
struct BackupBrainTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func model(_ scripts: [String: ScriptedProvider]) throws -> (AppModel, Agent) {
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { config, _ in scripts[config.name] ?? ScriptedProvider(text: "ok") })
        return (model, try #require(model.agents.first { $0.name == "Markets" }))
    }

    @Test func theBackupAnswersWhenTheBrainFailsForGood() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let broken = ScriptedProvider(failure: ProviderError.http(status: 401, body: "invalid key"))
        let backup = ScriptedProvider(text: "Week to Friday is fine.")
        let (model, markets) = try model(["DeepSeek": broken, "OpenAI": backup])
        var changed = markets
        changed.backupProviderID = model.providers.first { $0.name == "OpenAI" }?.id
        changed.backupModel = "gpt-5-mini"
        model.updateAgent(changed)

        model.send("how's the week?", to: markets.id)
        await model.waitForReply(markets.id)

        let messages = model.messages(for: markets.id)
        #expect(messages.last?.content == "Week to Friday is fine.")
        #expect(messages.contains { $0.activity?.kind == .backup && $0.activity?.subject.contains("OpenAI") == true })
        #expect(!messages.contains { $0.isError })
        #expect(backup.received.first?.model == "gpt-5-mini")
    }

    @Test func withoutABackupTheFailureStays() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let broken = ScriptedProvider(failure: ProviderError.http(status: 401, body: "invalid key"))
        let (model, markets) = try model(["DeepSeek": broken])
        model.send("how's the week?", to: markets.id)
        await model.waitForReply(markets.id)
        #expect(model.messages(for: markets.id).last?.isError == true)
    }
}
