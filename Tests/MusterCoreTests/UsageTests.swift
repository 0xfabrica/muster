import Foundation
import MusterCore
import Testing

@Suite("Where the tokens go")
struct UsageTests {
    @Test func theProvidersCountArrivesAtTheEndOfAStream() {
        // OpenAI's names, with the cache and reasoning details.
        let openAI = #"data: {"choices":[],"usage":{"prompt_tokens":1200,"completion_tokens":300,"prompt_tokens_details":{"cached_tokens":1000},"completion_tokens_details":{"reasoning_tokens":120}}}"#
        #expect(ServerSentEvents.parse(openAI) == [.usage(TokenUsage(input: 1200, output: 300, cached: 1000, reasoning: 120))])
        // DeepSeek's own name for the cached part.
        let deepSeek = #"data: {"choices":[],"usage":{"prompt_tokens":800,"completion_tokens":50,"prompt_cache_hit_tokens":600}}"#
        #expect(ServerSentEvents.parse(deepSeek) == [.usage(TokenUsage(input: 800, output: 50, cached: 600, reasoning: 0))])
    }

    @Test func aRequestIsMeasuredBySection() {
        let turns = [
            ChatTurn(role: .system, content: String(repeating: "i", count: 400)),
            ChatTurn(role: .user, content: String(repeating: "u", count: 200)),
            ChatTurn(role: .tool, content: String(repeating: "t", count: 800)),
        ]
        let makeup = PromptMakeup.measure(turns: turns, tools: [])
        #expect(makeup.instructions == 100)
        #expect(makeup.conversation == 50)
        #expect(makeup.toolResults == 200)
        #expect(makeup.tools == 0)
        // Scaled to what the provider counted, the shares keep their proportions.
        let real = makeup.scaled(to: 700)
        #expect(real.instructions + real.conversation + real.toolResults + real.tools == 700)
        #expect(real.toolResults == 400)
    }

    @Test func theLedgerAddsUpByDayTeammateBrainAndKind() {
        var ledger = UsageLedger()
        let agent = UUID(), provider = UUID()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let use = TokenUsage(input: 1000, output: 200, cached: 400, reasoning: 50)
        let makeup = PromptMakeup(instructions: 300, tools: 200, conversation: 400, toolResults: 100)
        ledger.add(use, makeup: makeup, agentID: agent, providerID: provider, model: "m", kind: .chat, at: day)
        ledger.add(use, makeup: makeup, agentID: agent, providerID: provider, model: "m", kind: .chat, at: day.addingTimeInterval(60))
        ledger.add(use, makeup: makeup, agentID: agent, providerID: provider, model: "m", kind: .routine, at: day)
        #expect(ledger.entries.count == 2)
        let total = ledger.total(since: day.addingTimeInterval(-86_400))
        #expect(total.usage == TokenUsage(input: 3000, output: 600, cached: 1200, reasoning: 150))
        #expect(total.requests == 3)
        #expect(total.makeup.instructions == 900)
        // Entries older than the kept window go.
        ledger.prune(keepingDays: 30, now: day.addingTimeInterval(40 * 86_400))
        #expect(ledger.entries.isEmpty)
    }
}

@Suite("Reasoning is kept whole")
struct CoalescedReasoningTests {
    @Test func everyPieceOfReasoningArrives() async throws {
        let source = AsyncThrowingStream<StreamEvent, Error> { continuation in
            for piece in ["Let ", "me ", "think."] { continuation.yield(.thinking(piece)) }
            continuation.yield(.text("Done"))
            continuation.finish()
        }
        var reasoning = ""
        for try await event in Coalesced.stream(source) {
            if case let .thinking(said) = event { reasoning += said }
        }
        #expect(reasoning == "Let me think.")
    }
}

@MainActor
@Suite("Counting a teammate's answers", .serialized)
struct UsageRecordingTests {
    @Test func anAnswerIsCountedForItsTeammateBrainAndKind() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("Hello."), .usage(TokenUsage(input: 900, output: 40, cached: 300, reasoning: 0))]])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)
        model.send("hi", to: agent.id)
        await model.waitForReply(agent.id)

        let entry = try #require(model.usage.entries.first)
        #expect(entry.agentID == agent.id && entry.providerID == agent.providerID && entry.kind == .chat)
        #expect(entry.usage == TokenUsage(input: 900, output: 40, cached: 300, reasoning: 0))
        // The input is split by what was sent, and adds up to the provider's count.
        #expect(entry.makeup.instructions > 0)
        #expect(entry.makeup.instructions + entry.makeup.tools + entry.makeup.conversation + entry.makeup.toolResults == 900)
    }
}
