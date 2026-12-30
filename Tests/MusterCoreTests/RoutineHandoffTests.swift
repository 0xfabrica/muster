import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Routine handoffs")
struct RoutineHandoffTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    private func transfer(_ response: String, invalid: Bool = false) async throws -> (AppModel, UUID, UUID, Routine, ChatMessage) {
        try store.save(AppState.demo())
        let lead = ScriptedProvider(text: "Ready")
        let writer = ScriptedProvider([
            [call("schedule_routine", #"{"title":"Post ideas","time":"09:00","days":["weekdays"],"instructions":"Draft a post"}"#)],
            [call("schedule_routine", invalid ? #"{"time":"32:40"}"# :
                #"{"title":"Reply ideas","time":"11:00","instructions":"Review feedback"}"#)],
            [.text(response)]
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "OpenAI" ? writer : lead
        }.offeringEveryTool()
        let sender = try #require(model.agents.first { $0.name == "Lead" })
        let target = try #require(model.agents.first { $0.name == "Fleet" })
        let original = model.addRoutine(for: sender.id, title: "Weekly", instructions: "Review feedback.", schedule: .daily(hour: 8))
        let request = ToolCall(id: "transfer", name: "ask_teammate",
            arguments: #"{"teammate":"Fleet","message":"Take over the weekly report using two daily schedules.","replace_routine_ids":["\#(original.id)"]}"#)
        _ = await model.askTeammate(request, from: sender, depth: 0)
        let card = try #require(model.messages(for: sender.id).last(where: { $0.handoff != nil }))
        return (model, sender.id, target.id, original, card)
    }

    @Test func commitsBothSchedulesAndLinksTheTwoHistories() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, sender, target, original, card) = try await transfer("Ready.\nOutcome: done")
        let change = try #require(card.handoff?.routineHandoff)
        #expect(change.paused == ["Weekly"])
        #expect(change.scheduled.count == 2)
        #expect(model.routine(original.id)?.enabled == false)
        let new = model.routines(of: target)
        #expect(new.contains { $0.title == "Post ideas" && $0.enabled && $0.dryRun && $0.schedule == .daily(hour: 9, weekdays: Schedule.workdays) })
        #expect(new.contains { $0.title == "Reply ideas" && $0.enabled && $0.schedule == .daily(hour: 11) })
        #expect(model.routineProposals.isEmpty)
        let incoming = try #require(model.messages(for: target).first { $0.handoffOriginID == card.id })
        #expect(incoming.author == sender)
        #expect(incoming.content == card.handoff?.request)
        #expect(model.exchangeCard(card.id, from: sender, to: target) == card)
        #expect(model.exchangeCard(card.id, from: sender, to: UUID()) == nil)
        model.flushSave()
        let restored = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        #expect(restored.exchangeCard(card.id, from: sender, to: target)?.handoff?.routineHandoff == change)
        #expect(restored.routine(original.id)?.enabled == false)
        #expect(restored.routines(of: target) == new)
    }

    @Test func blockedOrPartialTakeoverLeavesTheOriginalAlone() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        for invalid in [false, true] {
            let (model, _, target, original, card) = try await transfer(
                invalid ? "Ready.\nOutcome: done" : "Missing input.\nOutcome: blocked — missing a brief", invalid: invalid)
            #expect(model.routine(original.id) == original)
            #expect(!model.routines(of: target).contains { $0.title == "Post ideas" || $0.title == "Reply ideas" })
            #expect(card.handoff?.routineHandoff?.problem != nil)
            #expect(model.routineProposals.isEmpty)
        }
    }

    @Test func editsAreScopedAndNeverPromoteARehearsal() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let lead = model.agents[0]
        let other = model.agents[1]
        let original = model.addRoutine(for: lead.id, title: "Weekly", instructions: "Review.", schedule: .daily(hour: 8, weekdays: [2]))
        func edit(_ fields: String, as agent: Agent) -> String {
            model.useRoutines(ToolCall(id: "edit", name: "update_routine",
                arguments: #"{"id":"\#(original.id)",\#(fields)}"#), as: agent)
        }
        #expect(edit(#""enabled":false"#, as: other).hasPrefix("Error:"))
        #expect(edit(#""time":"99:60""#, as: lead).hasPrefix("Error:"))
        #expect(model.routine(original.id) == original)
        _ = edit(#""enabled":false,"time":"10:30","instructions":"Draft a post.""#, as: lead)
        let edited = try #require(model.routine(original.id))
        #expect(edited.schedule == .daily(hour: 10, minute: 30, weekdays: [2]))
        #expect(!edited.enabled && edited.dryRun)
        _ = edit(#""enabled":true,"dryRun":false"#, as: lead)
        #expect(model.routine(original.id)?.dryRun == true)
        #expect(model.routine(original.id)?.enabled == true)
    }

    @Test(arguments: [false, true])
    func heldTakeoverWaitsForApprovalBeforeChangingSchedules(approve: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let originalPlaceholder = Locked<UUID?>(nil)
        let lead = ScriptedProvider([
            [call("ask_teammate", #"{"teammate":"Fleet","message":"Take over weekly X posts.","replace_routine_ids":[]}"#)],
            [.text("Done.")]
        ])
        let writer = ScriptedProvider([
            [call("schedule_routine", #"{"title":"Daily post","time":"09:00","days":["weekdays"],"instructions":"Draft one daily X post."}"#)],
            [.text("Prepared the daily schedule.\nOutcome: done")]
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "OpenAI" ? writer : lead
        }.offeringEveryTool()
        let sender = try #require(model.agents.first { $0.name == "Lead" })
        var target = try #require(model.agents.first { $0.name == "Fleet" })
        target.holdsWork = true
        model.updateAgent(target)
        let original = model.addRoutine(for: sender.id, title: "Weekly X", instructions: "Draft weekly posts.", schedule: .daily(hour: 9, weekdays: [2]))
        originalPlaceholder.value = original.id

        let request = ToolCall(
            id: "held-transfer",
            name: "ask_teammate",
            arguments: #"{"teammate":"Fleet","message":"Take over weekly X posts.","replace_routine_ids":["\#(original.id)"]}"#
        )
        let task = Task { await model.askTeammate(request, from: sender, depth: 0) }
        await eventually { model.isWaitingForApproval(sender.id) }

        // While held, the original is still enabled and the proposed replacement is not yet scheduled.
        #expect(model.routine(original.id)?.enabled == true)
        #expect(!model.routines(of: target.id).contains { $0.title == "Daily post" })

        let card = try #require(model.messages(for: sender.id).last { $0.handoff != nil })
        model.resolveApproval(card.id, approve: approve)
        _ = await task.value

        let settled = try #require(model.message(card.id, in: sender.id)?.handoff)
        if approve {
            #expect(settled.hold == .passed)
            #expect(settled.routineHandoff?.problem == nil)
            #expect(model.routine(original.id)?.enabled == false)
            #expect(model.routines(of: target.id).contains { $0.title == "Daily post" && $0.enabled })
        } else {
            #expect(settled.hold == .kept)
            #expect(settled.routineHandoff?.problem != nil)
            #expect(model.routine(original.id)?.enabled == true)
            #expect(!model.routines(of: target.id).contains { $0.title == "Daily post" })
        }
        #expect(model.routineProposals.isEmpty)
    }

    @Test func duplicateReplacementTitlesLeaveOriginalScheduleActive() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let writer = ScriptedProvider([
            [call("schedule_routine", #"{"title":"Daily post","time":"09:00","instructions":"Draft a post"}"#)],
            [call("schedule_routine", #"{"title":"daily post","time":"11:00","instructions":"Draft a reply"}"#)],
            [.text("Ready.\nOutcome: done")]
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "OpenAI" ? writer : ScriptedProvider(text: "ok")
        }.offeringEveryTool()
        let sender = try #require(model.agents.first { $0.name == "Lead" })
        let target = try #require(model.agents.first { $0.name == "Fleet" })
        let original = model.addRoutine(for: sender.id, title: "Weekly", instructions: "Review.", schedule: .daily(hour: 8))
        let request = ToolCall(
            id: "dup-transfer",
            name: "ask_teammate",
            arguments: #"{"teammate":"Fleet","message":"Take over.","replace_routine_ids":["\#(original.id)"]}"#
        )
        _ = await model.askTeammate(request, from: sender, depth: 0)
        #expect(model.routine(original.id)?.enabled == true)
        #expect(!model.routines(of: target.id).contains { $0.title.lowercased() == "daily post" })
        let card = try #require(model.messages(for: sender.id).last { $0.handoff != nil })
        #expect(card.handoff?.routineHandoff?.problem != nil)
    }

    @Test func mcpBridgeExposesRoutineAndDraftToolsOnlyDuringActiveOwnTurn() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let project = directory.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        var agent = try #require(model.agents.first)
        agent.providerID = LocalBrain.codex.providerID
        agent.model = LocalBrain.codex.defaultModel
        agent.fullAccess = true
        agent.project = project.path
        model.updateAgent(agent)

        // Outside an active turn, bridge work tools stay hidden.
        #expect(!model.bridgeToolSpecs(for: agent.id).contains { $0.name == "muster_schedule_routine" })
        #expect(!model.bridgeToolSpecs(for: agent.id).contains { $0.name == "muster_draft_message" })

        // During an active turn in `.own` access, routine + draft tools are offered and executable.
        model.currentTimeline[agent.id] = (UUID(), 0)
        defer { model.currentTimeline[agent.id] = nil }
        let names = Set(model.bridgeToolSpecs(for: agent.id).map(\.name))
        #expect(names.contains("muster_list_routines"))
        #expect(names.contains("muster_schedule_routine"))
        #expect(names.contains("muster_update_routine"))
        #expect(names.contains("muster_cancel_routine"))
        #expect(names.contains("muster_draft_message"))

        let scheduled = await model.performBridgeTool(
            callingID: agent.id,
            name: "muster_schedule_routine",
            arguments: [
                "title": .string("Morning X replies"),
                "time": .string("11:00"),
                "days": .array([.string("weekdays")]),
                "instructions": .string("Draft three replies for review."),
            ]
        )
        #expect(!scheduled.isError)
        let routine = try #require(model.routines(of: agent.id).first { $0.title == "Morning X replies" })
        #expect(routine.enabled)

        let paused = await model.performBridgeTool(
            callingID: agent.id,
            name: "muster_update_routine",
            arguments: ["id": .string(routine.id.uuidString), "enabled": .bool(false)]
        )
        #expect(!paused.isError)
        #expect(model.routine(routine.id)?.enabled == false)

        let drafted = await model.performBridgeTool(
            callingID: agent.id,
            name: "muster_draft_message",
            arguments: [
                "channel": .string("X"),
                "reply_to_url": .string("https://x.com/sample/status/42"),
                "source_excerpt": .string("How do you hand over tasks?"),
                "body": .string("Pass the full brief and pause the old schedule."),
            ]
        )
        #expect(!drafted.isError)
        let message = try #require(model.messages(for: agent.id).last { $0.draft != nil })
        #expect(message.draft?.isXDraft == true)
        #expect(message.draft?.replyToPost?.link?.absoluteString == "https://x.com/sample/status/42")

        // Dry-run rehearsal hides and refuses mutating bridge tools.
        model.activeDryRunRoutine[agent.id] = routine.id
        defer { model.activeDryRunRoutine[agent.id] = nil }
        #expect(!model.bridgeToolSpecs(for: agent.id).contains { $0.name == "muster_schedule_routine" })
        let blocked = await model.performBridgeTool(
            callingID: agent.id,
            name: "muster_update_routine",
            arguments: ["id": .string(routine.id.uuidString), "enabled": .bool(true)]
        )
        #expect(blocked.isError)
    }
}
