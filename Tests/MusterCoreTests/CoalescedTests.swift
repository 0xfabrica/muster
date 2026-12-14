import Foundation
import MusterCore
import Testing

@Suite("Coalesced stream")
struct CoalescedTests {
    static func source(_ events: [StreamEvent], gap: Duration = .zero, failing: Error? = nil) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task.detached {
                for event in events {
                    continuation.yield(event)
                    if gap > .zero { try? await Task.sleep(for: gap) }
                }
                continuation.finish(throwing: failing)
            }
        }
    }

    @Test func wordsAreJoinedAndNothingElseMovesOrIsLost() async throws {
        let call = ToolCall(id: "1", name: "read_file", arguments: "{}")
        let events: [StreamEvent] = [.thinking("hm"), .text("a"), .text("b"), .toolCall(call), .text("c"), .text("d")]
        var got: [StreamEvent] = []
        for try await event in Coalesced(Self.source(events), every: .milliseconds(200)) { got.append(event) }
        // Words before the call stay before it, words after stay after.
        let call_ = try #require(got.firstIndex(of: .toolCall(call)))
        let before = got[..<call_].compactMap { if case let .text(t) = $0 { t } else { nil } }.joined()
        let after = got[(call_ + 1)...].compactMap { if case let .text(t) = $0 { t } else { nil } }.joined()
        #expect(before == "ab" && after == "cd")
        #expect(got.count <= 5)
    }

    @Test func aSlowReaderTakesWhatPiledUpInOnePiece() async throws {
        let words = (0..<200).map { StreamEvent.text("w\($0) ") }
        var pieces = 0
        var text = ""
        let start = ContinuousClock.now
        for try await event in Coalesced(Self.source(words, gap: .milliseconds(1)), every: .milliseconds(10)) {
            if case let .text(piece) = event { text += piece; pieces += 1 }
            // A window busy drawing.
            try await Task.sleep(for: .milliseconds(60))
        }
        let elapsed = ContinuousClock.now - start
        #expect(text == words.map { if case let .text(t) = $0 { t } else { "" } }.joined())
        // Under heavy CI load each 1 ms producer sleep stretches, so bound by elapsed time too.
        let maxPieces = max(20, Int(elapsed / .milliseconds(50)) + 2)
        #expect(pieces < words.count / 4)
        #expect(pieces <= maxPieces)
    }

    @Test func aQuickReaderGetsWordsAtMostEveryInterval() async throws {
        // 100 words over about half a second, read by a window that takes 8 ms to draw each
        // piece and comes straight back for more.
        let source = AsyncThrowingStream<StreamEvent, Error> { continuation in
            Task {
                for index in 0..<100 {
                    continuation.yield(.text("w\(index) "))
                    try? await Task.sleep(for: .milliseconds(5))
                }
                continuation.finish()
            }
        }
        var pieces = 0
        var text = ""
        let start = ContinuousClock.now
        for try await event in Coalesced.stream(source, every: .milliseconds(50)) {
            if case let .text(piece) = event { pieces += 1; text += piece }
            try await Task.sleep(for: .milliseconds(8))
        }
        let elapsed = ContinuousClock.now - start
        #expect(text == (0..<100).map { "w\($0) " }.joined())
        // Held for 50 ms per piece, bounded against actual elapsed time so busy CI runners do not flake.
        let maxPieces = max(20, Int(elapsed / .milliseconds(50)) + 3)
        #expect(pieces < 50)
        #expect(pieces <= maxPieces)
    }

    @Test func aFailureComesAfterTheWordsBeforeIt() async throws {
        struct Broke: Error {}
        var text = ""
        await #expect(throws: Broke.self) {
            for try await event in Coalesced(Self.source([.text("half "), .text("an answer")], failing: Broke())) {
                if case let .text(piece) = event { text += piece }
            }
        }
        #expect(text == "half an answer")
    }
}

@Suite("Coalesced stress", .enabled(if: ProcessInfo.processInfo.environment["MUSTER_STRESS"] == "1"))
struct CoalescedStressTests {
    @Test func manyShortStreamsAllEnd() async throws {
        let call = ToolCall(id: "1", name: "x", arguments: "{}")
        try await withThrowingTaskGroup(of: Int.self) { group in
            for round in 0..<4_000 {
                group.addTask {
                    let events: [StreamEvent] = round % 3 == 0 ? [.text("a")] : round % 3 == 1 ? [.toolCall(call)] : [.text("a"), .toolCall(call), .text("b")]
                    var count = 0
                    for try await _ in Coalesced(CoalescedTests.source(events)) { count += 1 }
                    return count
                }
            }
            for try await _ in group {}
        }
    }
}
