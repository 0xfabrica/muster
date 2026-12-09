import Foundation
import MusterCore
import Testing

@MainActor
@Suite("An answer's timeline")
struct TimelineTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func anAnswerLaysOutItsBrainCallsToolsAndHandoffs() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let lead = ScriptedProvider([
            [.text("Checking with Fleet. "), ask("Fleet", "Invoices still bouncing?"), .usage(TokenUsage(input: 900, output: 40))],
            [.text("Fleet says 2."), .usage(TokenUsage(input: 1000, output: 10))],
        ])
        let fleet = ScriptedProvider([[.text("2 invoices."), .usage(TokenUsage(input: 300, output: 5))]])
        let providers: [String: any ChatProvider] = ["Anthropic": lead, "OpenAI": fleet]
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            providers[config.name] ?? ScriptedProvider(text: "ok")
        }
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        let fleetID = try #require(model.agents.first { $0.name == "Fleet" }?.id)

        model.send("invoices?", to: leadID)
        await model.waitForReply(leadID)

        let timeline = try #require(model.timelines.timelines.last)
        #expect(timeline.agentID == leadID)
        #expect(timeline.end != nil)
        // Lead's call, the handoff, Fleet's call inside it, and Lead's last call, in the order they started.
        #expect(timeline.spans.map(\.kind) == [.brain, .handoff, .brain, .brain])
        #expect(timeline.spans.map(\.depth) == [0, 0, 1, 0])
        #expect(timeline.spans[1].title == "Ask Fleet")
        #expect(timeline.spans[2].agentID == fleetID)
        #expect(timeline.spans.allSatisfy { $0.end != nil })
        #expect(timeline.spans[0].firstWord != nil)
        #expect(timeline.usage == TokenUsage(input: 2200, output: 55))
        // Every reply it wrote, on either side, opens it.
        let last = try #require(model.messages(for: leadID).last)
        #expect(model.timelines.timeline(containing: last.id)?.id == timeline.id)
        let fleetReply = try #require(model.messages(for: fleetID).last)
        #expect(model.timelines.timeline(containing: fleetReply.id)?.id == timeline.id)
        // The person's own message is not part of the answer.
        let asked = try #require(model.messages(for: leadID).last { $0.role == .user })
        #expect(model.timelines.timeline(containing: asked.id) == nil)
    }

    @Test func aToolCallIsABarWithWhatItWasAbout() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.toolCall(ToolCall(id: "r", name: "read_file", arguments: #"{"path":"notes/plan.md"}"#))],
            [.text("Read it.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("read the plan", to: agent.id)
        await model.waitForReply(agent.id)

        let timeline = try #require(model.timelines.timelines.last)
        #expect(timeline.spans.map(\.kind) == [.brain, .tool, .brain])
        #expect(timeline.spans[1].title == "read_file")
        #expect(timeline.spans[1].detail == "plan.md")
    }

    @Test func theSlowestStepLeavesOutTheTimeSpentWaitingForThePerson() {
        var log = TimelineLog()
        let agent = UUID()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let id = log.begin(agentID: agent, at: t0)
        let brain = log.open(.brain, in: id, agentID: agent, depth: 0, title: "M", at: t0)
        log.close(brain, in: id, at: t0.addingTimeInterval(4))
        // A command that waited 20 s for an OK and then ran for 1 s.
        let command = log.open(.tool, in: id, agentID: agent, depth: 0, title: "run_command", at: t0.addingTimeInterval(4))
        let wait = log.open(.waiting, in: id, agentID: agent, depth: 0, title: "Your OK", at: t0.addingTimeInterval(4))
        log.close(wait, in: id, at: t0.addingTimeInterval(24))
        log.close(command, in: id, at: t0.addingTimeInterval(25))
        log.finish(id, at: t0.addingTimeInterval(25))

        let timeline = try! #require(log.timeline(id))
        let now = t0.addingTimeInterval(30)
        #expect(timeline.working(timeline.spans[1], now: now) == 1)
        #expect(timeline.slowest(now: now)?.id == brain)
        #expect(timeline.duration(now: now) == 25)
        #expect(timeline.time(in: .tool, now: now) == 21)
    }

    @Test func onlyTheLatestAnswersAreKept() {
        var log = TimelineLog()
        let first = log.begin(agentID: UUID(), at: .now)
        for _ in 0..<TimelineLog.kept { _ = log.begin(agentID: UUID(), at: .now) }
        #expect(log.timelines.count == TimelineLog.kept)
        #expect(log.timeline(first) == nil)
    }

    @Test func aToolCallIsKnownByItsSubject() {
        #expect(TimelineLog.detail(of: ToolCall(id: "a", name: "run_command", arguments: #"{"command":"swift build\nswift test","reason":"x"}"#)) == "swift build")
        #expect(TimelineLog.detail(of: ToolCall(id: "a", name: "update_plan", arguments: #"{"steps":[]}"#)) == "")
    }
}
