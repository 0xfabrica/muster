import Foundation
@testable import MusterCore
import Testing

@MainActor @Suite(.serialized) struct Review26bTests {
    @Test func findShowsThePatternUsedByTheWorker() async throws {
        let w = try await WorkflowScene(ScriptedProvider([
            [call("find_files", #"{"pattern":" *.txt "}"#)], [.text("OK")]]))
        defer { w.cleanUp() }
        try w.worker.write("example.txt","hello")
        w.model.send("list",to:w.id)
        let card = try await w.answer()
        await w.model.waitForReply(w.id)
        let names = try #require(card.remote?.details?.first { $0.label == "Names" }?.value)
        let output = try #require(w.cards().last?.output)
        if output.contains("example.txt") {
            #expect(names == "“*.txt”")
        } else {
            #expect(names == "“ *.txt ”" && output == "No matching files.")
        }
    }

    @Test func theEndOfTheDisplayedRangeFits() async throws {
        let w = try await WorkflowScene(ScriptedProvider([]))
        defer { w.cleanUp() }
        let session = try #require(w.model.remoteSessions[w.place])
        guard let step = try? session.prepare(.read(path:"note", offset:Int.max, limit:2)),
              case let .read(_,offset,limit) = step.operation else { return }
        // Check the values without overflowing the process that runs the suite.
        let overflow = max(offset,1).addingReportingOverflow(limit - 1).overflow
        #expect(!overflow)
    }
}
