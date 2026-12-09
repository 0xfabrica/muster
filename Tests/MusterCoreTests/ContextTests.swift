import Foundation
@testable import MusterCore
import Testing

/// The context budget as a pure function, with a made-up window (ADR 0039).
@Suite("Context budget")
struct ContextBudgetTests {
    func action(_ share: Double, micro: Bool = false, compacted: Bool = false) -> ContextAction {
        ContextBudget.action(tokens: Int(share * 100_000), window: 100_000, microcompacted: micro, compacted: compacted)
    }

    @Test func unknownModelsUseTheConservativeWindow() {
        #expect(ContextWindows.window(for: "some-new-model") == ContextWindows.fallback)
        #expect(ContextWindows.window(for: "claude-opus-5-5") == 200_000)
        // A router's vendor prefix does not hide the family.
        #expect(ContextWindows.window(for: "anthropic/claude-sonnet-5-5") == 200_000)
    }

    @Test func underSeventyPercentSends() {
        #expect(action(0.5) == .send)
        #expect(action(0.69) == .send)
    }

    @Test func seventyPercentWarnsOnce() {
        guard case .warn = action(0.72) else { Issue.record("expected a warning"); return }
        #expect(ContextUse(tokens: 72, window: 100).level == ContextBudget.warnAt)
        #expect(ContextUse(tokens: 50, window: 100).level == 0)
    }

    @Test func seventyFivePercentMicrocompactsBeforeSending() {
        #expect(action(0.78) == .microcompact)
        guard case .warn = action(0.78, micro: true) else { Issue.record("expected a warning after"); return }
    }

    @Test func eightyFivePercentCompactsBeforeSending() {
        #expect(action(0.9) == .compact)
    }

    @Test func twoThresholdsApplyTheHigherOne() {
        // Past both: compact first, and only if it is still past 75% clear results too.
        #expect(action(0.9) == .compact)
        #expect(action(0.8, compacted: true) == .microcompact)
    }

    @Test func neverSendsAboveTheCeiling() {
        guard case .refuse = action(0.97, micro: true, compacted: true) else {
            Issue.record("a prompt past the ceiling must not be sent")
            return
        }
    }

    @Test func theProvidersCountWinsMovedByTheEstimate() {
        #expect(ContextBudget.tokens(estimate: 1_000, last: nil) == 1_000)
        #expect(ContextBudget.tokens(estimate: 1_300, last: (input: 5_000, estimate: 1_000)) == 5_300)
    }

    @Test func microcompactionKeepsToolCallPairs() {
        var turns = [ChatTurn(role: .system, content: "rules"), ChatTurn(role: .user, content: "go")]
        let calls = (0..<16).map { ToolCall(id: "c\($0)", name: "read_file", arguments: #"{"path":"f\#($0)"}"#) }
        turns.append(ChatTurn(role: .assistant, content: nil, toolCalls: calls))
        for call in calls { turns.append(.toolResult(for: call, String(repeating: "x", count: 1_000))) }
        let (lighter, cleared) = Microcompaction.apply(turns)
        #expect(cleared == 16 - Microcompaction.keepResults)
        #expect(lighter.count == turns.count)
        // Every result still answers its call; only the text of the oldest changed.
        #expect(lighter.compactMap(\.toolCallID) == turns.compactMap(\.toolCallID))
        #expect(lighter[3].content?.hasPrefix("[Muster cleared an old tool result: 1000 characters, from read_file") == true)
        #expect(lighter.last?.content == turns.last?.content)
        // Clearing twice clears nothing more.
        #expect(Microcompaction.apply(lighter).cleared == 0)
    }

    @Test func digestMentionsTheAskDecisionsFilesAndOpenWork() {
        let edit = ToolCall(id: "e", name: "edit_file", arguments: #"{"path":"Sources/Form.swift","old_text":"a","new_text":"b"}"#)
        let turns = [
            ChatTurn(role: .user, content: "Fix the booking form"),
            ChatTurn(role: .assistant, content: nil, toolCalls: [edit]),
            .toolResult(for: edit, "Edited."),
            ChatTurn(role: .assistant, content: "[I wrote the file notes.md. Result: Saved 5 bytes.]"),
            ChatTurn(role: .user, content: "and keep the dates"),
            ChatTurn(role: .assistant, content: "Dates now survive a price change; tests next."),
        ]
        let header = Compaction.header(of: turns, plan: "[My plan: 1 of 2 done]", jobs: ["j-3f2a"])
        #expect(header.contains("[The person] Fix the booking form / and keep the dates"))
        #expect(header.contains("[Decisions] [My plan: 1 of 2 done]"))
        #expect(header.contains("[Files] Sources/Form.swift, notes.md"))
        #expect(header.contains("[Open] You last said: Dates now survive a price change; tests next."))
        #expect(header.contains("Jobs still running: j-3f2a"))
    }
}

/// The budget in the harness: what the provider is sent, and what the person sees.
@MainActor
@Suite("Context in the harness", .serialized)
struct HarnessContextTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func model(_ provider: ScriptedProvider, in folder: URL) -> AppModel {
        AppModel.offline(
            store: StateStore(fileURL: folder.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }
        )
    }

    /// Fourteen reads in one step, each 2,000 characters.
    func reads() -> [StreamEvent] {
        (0..<14).map { call("read_file", #"{"path":"f\#($0).md"}"#, id: "r\($0)") }
    }

    @Test func seventyFivePercentClearsOldResultsBeforeTheNextRequest() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // What the first request weighs, measured on its own.
        let calibration = ScriptedProvider([[.text("ok")]])
        let probe = model(calibration, in: directory.appendingPathComponent("probe"))
        let probeAgent = try #require(probe.agents.first)
        probe.send("go", to: probeAgent.id)
        await probe.waitForReply(probeAgent.id)
        let first = try #require(calibration.received.first)
        let base = PromptMakeup.measure(turns: first.turns, tools: first.tools).sum

        let provider = ScriptedProvider([reads(), [.text("Read them all.")]])
        let model = model(provider, in: directory)
        let agent = try #require(model.agents.first)
        let space = model.workspace(for: agent.id)
        try space.prepare()
        for index in 0..<14 { _ = try space.write("f\(index).md", String(repeating: "y", count: 1_990)) }
        // The second request lands near 80% of this window: past 75, short of 85.
        model.contextWindow = { _ in Int(Double(base + 7_300) / 0.80) }
        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        let second = try #require(provider.received.last)
        let cleared = second.turns.filter { ($0.content ?? "").hasPrefix("[Muster cleared an old tool result") }
        #expect(cleared.count == 2)
        #expect(second.turns.filter { $0.role == .tool }.count == 14)
        #expect(model.messages(for: agent.id).contains { $0.contextNote?.kind == .cleared })
        let use = try #require(model.contextUse[agent.id])
        #expect(use.share < ContextBudget.microcompactAt)
    }

    @Test func aPromptPastTheCeilingIsNeverSent() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("never")]])
        let model = model(provider, in: directory)
        let agent = try #require(model.agents.first)
        model.contextWindow = { _ in 100 }
        model.send("hello", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received.isEmpty)
        let notice = try #require(model.messages(for: agent.id).last)
        #expect(notice.isError)
        #expect(notice.content.contains("Compact now"))
        #expect(model.contextWarning(for: agent.id) != nil)
    }

    @Test func compactNowHandsTheModelASummaryInsteadOfTheConversation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("The villa is booked.")], [.text("Yes, Friday.")]])
        let model = model(provider, in: directory)
        let agent = try #require(model.agents.first)
        model.send("Book the villa for the offsite", to: agent.id)
        await model.waitForReply(agent.id)

        model.compactNow(agent.id)
        let note = try #require(model.messages(for: agent.id).last?.contextNote)
        #expect(note.kind == .rewritten)
        #expect(note.count == 2)
        // The messages stay on screen.
        #expect(model.messages(for: agent.id).count == 3)

        model.send("Is it Friday?", to: agent.id)
        await model.waitForReply(agent.id)
        let turns = try #require(provider.received.last?.turns)
        let summary = try #require(turns.first { ($0.content ?? "").hasPrefix("[Muster harness] The conversation so far") })
        #expect(summary.content?.contains("[The person] Book the villa for the offsite") == true)
        // The old messages reach the model only through the summary.
        #expect(!turns.contains { $0.content == "Book the villa for the offsite" })
        #expect(turns.last?.content == "Is it Friday?")
    }

    @Test func aClosedWarningStaysClosedUntilTheNextThreshold() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("never")]])
        let model = model(provider, in: directory)
        let agent = try #require(model.agents.first)
        model.contextWindow = { _ in 100 }
        model.send("hello", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(model.contextWarning(for: agent.id) != nil)
        model.dismissContextWarning(for: agent.id)
        #expect(model.contextWarning(for: agent.id) == nil)
    }

    @Test func brainSwitchImpactMeasuresActiveChatAndDropsAfterCompact() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let longReply = String(repeating: "Detailed analysis of landing page conversion funnel. ", count: 40)
        let provider = ScriptedProvider([[.text(longReply)]])
        let model = model(provider, in: directory)
        let agent = try #require(model.agents.first)

        let empty = model.brainSwitchImpact(for: agent.id)
        #expect(!empty.isSignificant)
        #expect(!empty.canCompact)

        model.send("Audit our conversion funnel in full detail.", to: agent.id)
        await model.waitForReply(agent.id)

        let beforeCompact = model.brainSwitchImpact(for: agent.id)
        #expect(beforeCompact.isSignificant)
        #expect(!beforeCompact.isRoom)
        #expect(beforeCompact.canCompact)
        #expect(beforeCompact.tokens > 200)

        model.compactNow(agent.id)
        let afterCompact = model.brainSwitchImpact(for: agent.id)
        #expect(afterCompact.tokens < beforeCompact.tokens)
        #expect(!afterCompact.canCompact)
    }

    @Test func brainSwitchImpactMeasuresRoomAndFallsBackFromEmptyPrivateChat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let longReply = String(repeating: "Room review notes covering architecture and edge cases. ", count: 30)
        let provider = ScriptedProvider([[.text(longReply)]])
        let model = model(provider, in: directory)
        let agent = try #require(model.agents.first)
        let room = model.addRoom(name: "Office", memberIDs: [agent.id])

        #expect(!model.brainSwitchImpact(for: agent.id, in: room.id).isSignificant)

        model.post("Review the new landing page.", to: room.id)
        await model.waitForRoom(room.id)

        let inRoom = model.brainSwitchImpact(for: agent.id, in: room.id)
        #expect(inRoom.isSignificant)
        #expect(inRoom.isRoom)
        #expect(inRoom.canCompact)
        #expect(inRoom.tokens > 150)

        // When editing a teammate whose private chat is empty, report its heaviest active room.
        let fallback = model.brainSwitchImpact(for: agent.id)
        #expect(fallback == inRoom)

        model.compactRoom(room.id)
        let compacted = model.brainSwitchImpact(for: agent.id, in: room.id)
        #expect(compacted.tokens < inRoom.tokens)
        #expect(!compacted.canCompact)
    }
}
