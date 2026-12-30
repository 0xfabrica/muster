import Foundation
@testable import MusterCore
import Testing

private func isStop(_ outcome: RepeatTracker.Outcome) -> Bool {
    if case .stop = outcome { return true }
    return false
}

@Suite("Repeat tracker")
struct RepeatTrackerTests {
    let call = ToolCall(id: "c1", name: "list_files", arguments: #"{"path":"build"}"#)

    @Test func remindersComeAtThreeAndFive() {
        var tracker = RepeatTracker()
        #expect(tracker.observe(call, result: "same") == .none)
        #expect(tracker.observe(call, result: "same") == .none)
        guard case let .reminder(first) = tracker.observe(call, result: "same") else {
            Issue.record("expected a reminder at three")
            return
        }
        #expect(first.contains("same arguments 3 times"))
        #expect(tracker.observe(call, result: "same") == .none)
        guard case let .reminder(second) = tracker.observe(call, result: "same") else {
            Issue.record("expected a reminder at five")
            return
        }
        #expect(second.contains("5 times with the same arguments"))
    }

    @Test func theSameCallAndAnswerSixTimesStops() {
        var tracker = RepeatTracker()
        for _ in 0..<5 { _ = tracker.observe(call, result: "same") }
        guard case let .stop(text) = tracker.observe(call, result: "same") else {
            Issue.record("expected the loop guard to stop")
            return
        }
        #expect(text.contains("same input 6 times"))
        #expect(text.contains("list_files"))
    }

    @Test func aChangingAnswerIsNotAStuckLoop() {
        var tracker = RepeatTracker()
        for answer in 0..<6 {
            #expect(!isStop(tracker.observe(call, result: "build log line \(answer)")))
        }
        // The sixth answer was new, so the identical-call guard did not fire.
        #expect(!isStop(tracker.observe(call, result: "build log line 6")))
    }

    @Test func argumentsThatDifferOnlyByDigitsGetMoreRoom() {
        var tracker = RepeatTracker()
        for index in 0..<24 {
            let page = ToolCall(id: "p\(index)", name: "read_file", arguments: #"{"path":"part-\#(index).txt"}"#)
            #expect(!isStop(tracker.observe(page, result: "Nothing there.")))
        }
        let page = ToolCall(id: "p24", name: "read_file", arguments: #"{"path":"part-24.txt"}"#)
        guard case let .stop(text) = tracker.observe(page, result: "Nothing there.") else {
            Issue.record("expected the similar-shape guard to stop")
            return
        }
        #expect(text.contains("nearly the same input 25 times"))
    }

    @Test func aSequenceThatKeepsFindingNewThingsNeverStops() {
        var pages = RepeatTracker()
        var polls = RepeatTracker()
        for index in 0..<60 {
            let page = ToolCall(id: "p\(index)", name: "read_file", arguments: #"{"path":"part-\#(index).txt"}"#)
            #expect(!isStop(pages.observe(page, result: "page \(index)")))
            #expect(!isStop(polls.observe(call, result: "line \(index)")))
        }
    }

    @Test func onlyTheUnchangedAnswersCountTowardsAStop() {
        var tracker = RepeatTracker()
        for answer in ["10%", "20%", "30%", "40%", "50%", "50%", "50%", "50%", "50%"] {
            #expect(!isStop(tracker.observe(call, result: answer)))
        }
        #expect(isStop(tracker.observe(call, result: "50%")))
    }

    @Test func talkingToThePersonIsNeverARepetition() {
        let ask = ToolCall(id: "a1", name: "ask_choices", arguments: #"{"question":"?"}"#)
        var tracker = RepeatTracker()
        for _ in 0..<10 {
            #expect(tracker.observe(ask, result: "asked") == .none)
        }
    }
}

@MainActor
@Suite("Loop guard in the harness", .serialized)
struct LoopGuardHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func sixUnchangedCallsEndTheAnswerWithoutASeventhRequest() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        try store.save(AppState.initial())
        let same = #"{"path":"build"}"#
        var rounds: [[StreamEvent]] = (0..<6).map { index in
            [call("list_files", same, id: "call_\(index)")]
        }
        rounds.append([.text("I should not get here.")])
        let provider = ScriptedProvider(rounds)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 6)
        let last = try #require(model.messages(for: agent.id).last)
        #expect(last.content.contains("same input 6 times"))
        #expect(!model.isStreaming(agent.id))
    }
}
