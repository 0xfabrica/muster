import MusterCore
import Foundation
import Testing

/// Talks to a real endpoint over the network. Off unless you point it at one:
/// MUSTER_LIVE_URL=https://api.x.ai/v1 MUSTER_LIVE_KEY=… MUSTER_LIVE_MODEL=grok-4 ./scripts/test.sh
@Suite("Live provider", .enabled(if: ProcessInfo.processInfo.environment["MUSTER_LIVE_URL"] != nil))
struct LiveProviderTests {
    @Test func streamsSomething() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url = try #require(environment["MUSTER_LIVE_URL"].flatMap(URL.init(string:)))
        let provider = OpenAICompatibleProvider(baseURL: url, apiKey: environment["MUSTER_LIVE_KEY"])

        var text = ""
        var deltas = 0
        for try await event in provider.stream(
            model: environment["MUSTER_LIVE_MODEL"] ?? "grok-4",
            turns: [ChatTurn(role: .user, content: "Say hello in five words.")]
        ) {
            if case let .text(delta) = event {
                text += delta
                deltas += 1
            }
        }
        #expect(!text.isEmpty)
        #expect(deltas > 1, "Expected the reply in several pieces, got one")
    }
}
