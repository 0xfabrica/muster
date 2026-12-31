import Foundation
@testable import MusterCore
import Testing

// MARK: - Shared helpers

/// `update_plan` arguments in the shape its tool description asks for.
private func planArguments(_ tasks: [(String, String)]) -> String {
    let items = tasks.map { #"{"text":"\#($0.0)","status":"\#($0.1)"}"# }.joined(separator: ",")
    return "{\"tasks\":[" + items + "]}"
}

private func planJSON(_ tasks: [String]) -> String {
    "{\"tasks\":[" + tasks.joined(separator: ",") + "]}"
}

private func task(_ text: String, _ status: String? = nil) -> String {
    guard let status else { return #"{"text":"\#(text)"}"# }
    return #"{"text":"\#(text)","status":"\#(status)"}"#
}

@MainActor
private func harnessModel(_ provider: any ChatProvider, store: StateStore) -> AppModel {
    AppModel.offline(
        store: store, secrets: MemorySecrets.keyed,
        makeProvider: { _, _ in provider },
        pause: { _ in }
    )
}

// MARK: - Plan

@Suite("Plan")
struct PlanTests {
    @Test func decodesTheStatusesItKnows() throws {
        let plan = try Plan.decode(from: planJSON([
            task("Read the logs", "pending"),
            task("Change the parser", "in_progress"),
            task("Run the tests", "completed"),
            task("Ship it", "done"),
        ]))
        #expect(plan.items.map(\.status) == [.pending, .inProgress, .completed, .completed])
        #expect(plan.items.map(\.text) == ["Read the logs", "Change the parser", "Run the tests", "Ship it"])
    }

    @Test func treatsInProgressWrittenWithASpaceAsTheSame() throws {
        let plan = try Plan.decode(from: planJSON([task("Change the parser", "in progress")]))
        #expect(plan.items.first?.status == .inProgress)
    }

    @Test func aTaskWithoutAStatusIsPending() throws {
        let plan = try Plan.decode(from: planJSON([task("Read the logs")]))
        #expect(plan.items.first?.status == .pending)
    }

    @Test func rejectsArgumentsThatAreNotAPlan() {
        #expect(throws: PlanError.invalidJSON) { _ = try Plan.decode(from: "not a plan") }
        #expect(throws: PlanError.invalidJSON) { _ = try Plan.decode(from: #"{"tasks":"nope"}"#) }
    }

    @Test func rejectsAPlanWithNoTasks() {
        #expect(throws: PlanError.empty) { _ = try Plan.decode(from: #"{"tasks":[]}"#) }
    }

    @Test func rejectsATaskWithNoText() {
        #expect(throws: PlanError.emptyText) { _ = try Plan.decode(from: planJSON([task("   ")])) }
    }

    @Test func rejectsADuplicateTask() {
        let arguments = planJSON([task("Read the logs"), task("read the logs")])
        #expect(throws: PlanError.duplicate("read the logs")) { _ = try Plan.decode(from: arguments) }
    }

    @Test func rejectsAPlanWithTooManyTasks() {
        let tasks = (1...(Plan.maxItems + 1)).map { task("Step \($0)") }
        #expect(throws: PlanError.tooMany(Plan.maxItems + 1)) { _ = try Plan.decode(from: planJSON(tasks)) }
    }

    @Test func rejectsATaskThatIsTooLong() {
        let long = String(repeating: "a", count: Plan.maxText + 1)
        #expect(throws: PlanError.tooLong(long)) { _ = try Plan.decode(from: planJSON([task(long)])) }
    }

    @Test func rejectsAnUnknownStatus() {
        #expect(throws: PlanError.unknownStatus("blocked")) {
            _ = try Plan.decode(from: planJSON([task("Read the logs", "blocked")]))
        }
    }

    @Test func summarySaysWhatIsDoneAndWhatIsNext() {
        let plan = Plan(items: [
            Plan.Item(text: "Read the logs", status: .completed),
            Plan.Item(text: "Change the parser", status: .inProgress),
            Plan.Item(text: "Run the tests"),
        ])
        #expect(plan.completedCount == 1)
        #expect(plan.current?.text == "Change the parser")
        #expect(!plan.isFinished)
        #expect(plan.summary == "1 of 3 done — now: Change the parser")
        #expect(Plan(items: [Plan.Item(text: "Read the logs", status: .completed)]).summary == "all 1 done")
        #expect(Plan(items: []).summary == "empty")
    }

    @Test func transcriptReadsAsAChecklist() {
        let plan = Plan(items: [
            Plan.Item(text: "Read the logs", status: .completed),
            Plan.Item(text: "Change the parser", status: .inProgress),
            Plan.Item(text: "Run the tests"),
        ])
        #expect(plan.transcript.components(separatedBy: "\n") == [
            "[My plan: 1 of 3 done — now: Change the parser]",
            "1. [x] Read the logs",
            "2. [>] Change the parser",
            "3. [ ] Run the tests",
        ])
    }

    /// A newer finished plan retires an older unfinished one, so a stale list stops steering turns.
    @Test func aFinishedNewestPlanRetiresAnOlderOne() {
        let unfinished = Plan(items: [Plan.Item(text: "Still going", status: .inProgress)])
        let finished = Plan(items: [Plan.Item(text: "All done", status: .completed)])
        let messages = [
            ChatMessage(role: .assistant, content: "", plan: unfinished),
            ChatMessage(role: .user, content: "no plan here"),
            ChatMessage(role: .assistant, content: "", plan: finished),
        ]
        #expect(Plan.latest(in: messages) == nil)
        #expect(Plan.newest(in: messages) == finished)
        #expect(Plan.latest(in: [ChatMessage(role: .assistant, content: "", plan: unfinished)]) == unfinished)
        #expect(Plan.latest(in: [ChatMessage(role: .user, content: "no plan here")]) == nil)
        #expect(Plan.newest(in: []) == nil)
    }

    @Test func standingShortensAPlanThatWouldNotFit() {
        let short = Plan(items: [Plan.Item(text: "Read the logs", status: .inProgress)])
        #expect(short.standing == short.transcript)

        let long = Plan(items: (1...Plan.maxItems).map { _ in
            Plan.Item(text: String(repeating: "a", count: Plan.maxText))
        })
        #expect(long.transcript.count > 1_200)
        #expect(long.standing.hasSuffix("… (plan shortened)"))
        #expect(long.standing.count < long.transcript.count)
    }

    @Test func turnsShowAPlanCardAsAssistantText() {
        let plan = Plan(items: [Plan.Item(text: "Read the logs", status: .inProgress)])
        let conversation = Conversation(agentID: UUID(), messages: [
            ChatMessage(role: .user, content: "check the logs"),
            ChatMessage(role: .assistant, content: "", plan: plan),
        ])

        let turns = conversation.turns(instructions: "")

        #expect(turns.count == 2)
        #expect(turns[1].role == .assistant)
        #expect(turns[1].content == plan.transcript)
        #expect(turns[1].content?.contains("[My plan:") == true)
    }
}

// MARK: - Plan persistence

@Suite("Plan persistence", .serialized)
struct PlanPersistenceTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aPlanCardSurvivesSaveAndLoad() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let agent = try #require(state.agents.first)
        let plan = Plan(items: [
            Plan.Item(text: "Read the logs", status: .completed),
            Plan.Item(text: "Change the parser", status: .inProgress),
        ])
        state.updateConversation(for: agent.id) {
            $0.messages.append(ChatMessage(role: .user, content: "fix the parser"))
            $0.messages.append(ChatMessage(role: .assistant, content: "", plan: plan))
        }
        try store.save(state)

        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(raw.contains("\"plan\""))

        let loaded = try store.load()
        let saved = try #require(loaded)
        #expect(saved.conversation(for: agent.id).messages.last?.plan == plan)
    }

    @Test func aStateWrittenBeforePlansStillDecodes() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let agent = try #require(state.agents.first)
        state.updateConversation(for: agent.id) {
            $0.messages.append(ChatMessage(role: .user, content: "fix the parser"))
            $0.messages.append(ChatMessage(role: .assistant, content: "", plan: Plan(items: [Plan.Item(text: "Read the logs")])))
            $0.messages.append(ChatMessage(role: .assistant, content: "Done."))
        }
        try store.save(state)

        let data = try Data(contentsOf: store.fileURL)
        let object = try JSONSerialization.jsonObject(with: data)
        var json = try #require(object as? [String: Any])
        var conversations = try #require(json["conversations"] as? [[String: Any]])
        for index in conversations.indices {
            var messages = try #require(conversations[index]["messages"] as? [[String: Any]])
            for message in messages.indices { messages[message].removeValue(forKey: "plan") }
            conversations[index]["messages"] = messages
        }
        json["conversations"] = conversations

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(AppState.self, from: JSONSerialization.data(withJSONObject: json))
        let messages = old.conversation(for: agent.id).messages
        #expect(messages.count == 3)
        #expect(messages.allSatisfy { $0.plan == nil })
        #expect(messages.last?.content == "Done.")
    }
}

// MARK: - update_plan in the harness

@MainActor
@Suite("Plan tool", .serialized)
struct PlanToolTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func onePlanCallWritesOneCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("update_plan", planArguments([("Read the logs", "in_progress")]))],
            [.text("On it.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("check the logs", to: agent.id)
        await model.waitForReply(agent.id)

        let cards = model.messages(for: agent.id).filter { $0.plan != nil }
        #expect(cards.count == 1)
        #expect(cards.first?.plan?.items.map(\.text) == ["Read the logs"])

        let secondCall = try #require(provider.received.last)
        let result = try #require(secondCall.turns.last { $0.role == .tool }?.content)
        #expect(result == "Updated plan: 0 of 1 done — now: Read the logs.")
        #expect(model.messages(for: agent.id).last?.content == "On it.")
    }

    @Test func aSecondPlanInTheSameAnswerUpdatesTheSameCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = planArguments([("Read the logs", "pending")])
        let second = planArguments([("Read the logs", "completed"), ("Change the parser", "in_progress")])
        let provider = ScriptedProvider([
            [call("update_plan", first, id: "call_1"), call("update_plan", second, id: "call_2")],
            [.text("Done.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("fix the parser", to: agent.id)
        await model.waitForReply(agent.id)

        let cards = model.messages(for: agent.id).filter { $0.plan != nil }
        #expect(cards.count == 1)
        #expect(cards.first?.plan?.items.map(\.text) == ["Read the logs", "Change the parser"])
        #expect(cards.first?.plan?.items.first?.status == .completed)

        let secondCall = try #require(provider.received.last)
        let results = secondCall.turns.filter { $0.role == .tool }.map(\.content)
        #expect(results.count == 2)
        #expect(results.allSatisfy { $0?.hasPrefix("Updated plan:") == true })
    }

    @Test func aPlanInALaterTurnGetsItsOwnCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("update_plan", planArguments([("Start", "in_progress")]))],
            [.text("Started.")],
            [call("update_plan", planArguments([("Start", "completed")]), id: "call_2")],
            [.text("Finished.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("first job", to: agent.id)
        await model.waitForReply(agent.id)
        model.send("second job", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 4)
        let cards = model.messages(for: agent.id).filter { $0.plan != nil }
        #expect(cards.count == 2)
        // The earlier card stays as a record; the newer one is the plan in front of the model.
        #expect(cards.first?.plan?.items.first?.status == .inProgress)
        #expect(cards.last?.plan?.items.first?.status == .completed)
    }

    @Test func badPlanArgumentsAreAnErrorAndWriteNoCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("update_plan", #"{"tasks":[]}"#)],
            [.text("Sorry.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("make a plan", to: agent.id)
        await model.waitForReply(agent.id)

        let secondCall = try #require(provider.received.last)
        let result = try #require(secondCall.turns.last { $0.role == .tool }?.content)
        #expect(result.hasPrefix("Error:"))
        #expect(result.contains("at least one task"))
        #expect(model.messages(for: agent.id).filter { $0.plan != nil }.isEmpty)
    }

    @Test func anUnfinishedPlanIsPutInFrontOfTheModelAtEveryStep() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let agent = try #require(state.agents.first)
        let plan = Plan(items: [Plan.Item(text: "Read the logs", status: .inProgress)])
        state.updateConversation(for: agent.id) {
            $0.messages.append(ChatMessage(role: .user, content: "check the logs"))
            $0.messages.append(ChatMessage(role: .assistant, content: "", plan: plan))
        }
        try store.save(state)
        let provider = ScriptedProvider(text: "On it.")
        let model = harnessModel(provider, store: store)

        model.send("carry on", to: agent.id)
        await model.waitForReply(agent.id)

        let firstCall = try #require(provider.received.first)
        let standing = firstCall.turns.first {
            $0.role == .user && $0.content?.hasPrefix("[Muster harness] [My plan:") == true
        }
        #expect(standing != nil)
        #expect(standing?.content?.contains("Read the logs") == true)
    }
}

// MARK: - Round budget

@MainActor
@Suite("Harness budget", .serialized)
struct HarnessBudgetTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// A model that calls one tool every step, with arguments that differ so the repeat guard stays quiet.
    func scriptedRounds(_ count: Int) -> ScriptedProvider {
        // Vary the path by letter, not only by digits: same-shaped calls now trip the loop guard
        // (ADR 0063) before the budget tests can reach their cap.
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let rounds: [[StreamEvent]] = (0..<count).map { index in
            [call("list_files", #"{"path":"f\#(letters[index])"}"#, id: "call_\(index)")]
        }
        return ScriptedProvider(rounds)
    }

    func containsNote(_ turns: [ChatTurn], _ text: String) -> Bool {
        turns.contains { $0.role == .user && ($0.content ?? "").contains(text) }
    }

    @Test func aChatContinuesOnceAutomaticallyThenStopsAtItsHardCap() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let maximumRounds = AppModel.maximumRounds(for: AppModel.chatRounds)
        let provider = scriptedRounds(maximumRounds)
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == maximumRounds)
        let last = try #require(model.messages(for: agent.id).last)
        #expect(last.content.contains("step limit"))
        #expect(last.content.contains("continued once automatically"))
        #expect(last.choice?.options == ["Continue"])
        #expect(last.choice?.question.contains("both step budgets") == true)

        // Two steps left and one: the model is told to wrap up before the usual budget ends.
        let twoLeft = try #require(provider.received.dropFirst(AppModel.chatRounds - 2).first)
        #expect(containsNote(twoLeft.turns, "Step \(AppModel.chatRounds - 2) of \(AppModel.chatRounds): 2 steps left"))
        let oneLeft = try #require(provider.received.dropFirst(AppModel.chatRounds - 1).first)
        #expect(containsNote(oneLeft.turns, "Step \(AppModel.chatRounds - 1) of \(AppModel.chatRounds): one step left"))
        let continuation = try #require(provider.received.dropFirst(AppModel.chatRounds).first)
        #expect(containsNote(continuation.turns, "usual \(AppModel.chatRounds)-step budget is reached"))

        // Before the final two steps of each budget, no wrap-up note has gone out.
        let before = try #require(provider.received.dropFirst(AppModel.chatRounds - 3).first)
        #expect(!containsNote(before.turns, "left in this answer"))
        let automaticTwoLeft = try #require(provider.received.dropFirst(maximumRounds - 2).first)
        #expect(containsNote(automaticTwoLeft.turns, "Automatic continuation step \(AppModel.chatRounds - 2) of \(AppModel.chatRounds): 2 steps left"))
    }

    @Test func aProjectJobContinuesOnceAutomaticallyThenStopsAtItsHardCap() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let maximumRounds = AppModel.maximumRounds(for: AppModel.projectRounds)
        let provider = scriptedRounds(maximumRounds)
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)
        model.setProject(project, for: agent.id)

        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(AppModel.projectRounds > AppModel.chatRounds)
        #expect(provider.received.count == maximumRounds)
        let last = try #require(model.messages(for: agent.id).last)
        #expect(last.content.contains("step limit"))
        #expect(last.content.contains("continued once automatically"))
        #expect(last.choice?.options == ["Continue"])
        let continuation = try #require(provider.received.dropFirst(AppModel.projectRounds).first)
        #expect(containsNote(continuation.turns, "usual \(AppModel.projectRounds)-step budget is reached"))

        let twoLeft = try #require(provider.received.dropFirst(AppModel.projectRounds - 2).first)
        #expect(containsNote(twoLeft.turns, "Step \(AppModel.projectRounds - 2) of \(AppModel.projectRounds): 2 steps left"))
        let automaticTwoLeft = try #require(provider.received.dropFirst(maximumRounds - 2).first)
        #expect(containsNote(automaticTwoLeft.turns, "Automatic continuation step \(AppModel.projectRounds - 2) of \(AppModel.projectRounds): 2 steps left"))
    }
}

// MARK: - Standing plan

@MainActor
@Suite("Standing plan in the harness", .serialized)
struct StandingPlanTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// A finished newest plan retires an older unfinished one: the model is not steered by work it
    /// already closed. The card itself still reads back as history, just not as standing guidance.
    @Test func aFinishedPlanIsNotPutBackInFrontOfTheModel() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("update_plan", planArguments([("Read the logs", "in_progress")]))],
            [.text("Looking.")],
            [call("update_plan", planArguments([("Read the logs", "completed")]), id: "call_2")],
            [.text("Done.")],
            [.text("Okay.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("read the logs", to: agent.id)
        await model.waitForReply(agent.id)
        model.send("anything else?", to: agent.id)
        await model.waitForReply(agent.id)
        model.send("and now?", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 5)
        let thirdCall = provider.received[4]
        #expect(!thirdCall.turns.contains { ($0.content ?? "").hasPrefix("[Muster harness] [My plan:") })
        // The plan card is ordinary history now, so it still reaches the model as a turn.
        #expect(thirdCall.turns.contains { $0.role == .assistant && ($0.content ?? "").contains("[My plan:") })
    }
}

// MARK: - Guards and nudges

@MainActor
@Suite("Harness guards", .serialized)
struct HarnessGuardTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func containsNote(_ turns: [ChatTurn], _ text: String) -> Bool {
        turns.contains { ($0.content ?? "").contains(text) }
    }

    func makeProject() throws -> URL {
        let url = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try "// package".write(to: url.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "let price = 10\n".write(to: url.appendingPathComponent("Price.swift"), atomically: true, encoding: .utf8)
        return url
    }

    @Test func threeIdenticalCallsGetANudge() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let same = #"{"path":"build"}"#
        let provider = ScriptedProvider([
            [call("list_files", same, id: "call_1")],
            [call("list_files", same, id: "call_2")],
            [call("list_files", same, id: "call_3")],
            [.text("Done.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        let nextStep = try #require(provider.received.dropFirst(3).first)
        #expect(containsNote(nextStep.turns, "same arguments 3 times"))
        #expect(containsNote(nextStep.turns, "list_files"))
    }

    @Test func fiveIdenticalCallsGetASecondNudge() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let same = #"{"path":"build"}"#
        var rounds: [[StreamEvent]] = (0..<5).map { index in
            [call("list_files", same, id: "call_\(index)")]
        }
        rounds.append([.text("Done.")])
        let provider = ScriptedProvider(rounds)
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        let nextStep = try #require(provider.received.dropFirst(5).first)
        #expect(containsNote(nextStep.turns, "5 times with the same arguments"))
    }

    @Test func differentArgumentsDoNotGetANudge() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("list_files", #"{"path":"a"}"#, id: "call_1")],
            [call("list_files", #"{"path":"b"}"#, id: "call_2")],
            [call("list_files", #"{"path":"c"}"#, id: "call_3")],
            [.text("Done.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        let allTurns = provider.received.flatMap { $0.turns }
        #expect(!allTurns.contains { ($0.content ?? "").contains("same arguments") })
    }

    @Test func anUnknownToolNamesTheOnesThatExist() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("nope", "{}")],
            [.text("Sorry.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)

        model.send("try something", to: agent.id)
        await model.waitForReply(agent.id)

        let secondCall = try #require(provider.received.last)
        let result = try #require(secondCall.turns.last { $0.role == .tool }?.content)
        #expect(result.hasPrefix("Error:"))
        #expect(result.contains("Available tools:"))
        #expect(result.contains("read_file"))
        #expect(result.contains("update_plan"))
    }

    @Test func aChangedFileWithoutACheckGetsOneNudge() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try makeProject()
        let provider = ScriptedProvider([
            [call("edit_file", #"{"path":"Price.swift","old_text":"= 10","new_text":"= 12"}"#)],
            [.text("Raised the price.")],
            [.text("All set.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)
        model.setProject(project, for: agent.id)

        model.send("raise the price to 12", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 3)
        let everyTurn = provider.received.flatMap { $0.turns }
        let nudges = everyTurn.filter { ($0.content ?? "").contains("have not run the project check since") }
        #expect(nudges.count == 1)
        #expect(nudges.first?.role == .user)
        #expect(nudges.first?.content?.contains("swift build") == true)
        #expect(model.messages(for: agent.id).last?.content == "All set.")
        let price = try String(contentsOf: project.appendingPathComponent("Price.swift"), encoding: .utf8)
        #expect(price == "let price = 12\n")
    }

    @Test func aReadOnlyAnswerIsNotNudged() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try makeProject()
        let provider = ScriptedProvider([
            [call("read_file", #"{"path":"Price.swift"}"#)],
            [.text("It reads 10.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)
        model.setProject(project, for: agent.id)

        model.send("what is the price?", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 2)
        let everyTurn = provider.received.flatMap { $0.turns }
        #expect(!everyTurn.contains { ($0.content ?? "").contains("have not run the project check since") })
        #expect(model.messages(for: agent.id).last?.content == "It reads 10.")
    }

    /// Running something else is not evidence: only the project's own check may retire the nudge,
    /// or `ls` after an edit would let a teammate call a broken change done.
    @Test func anUnrelatedCommandDoesNotSilenceTheNudge() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try makeProject()
        let provider = ScriptedProvider([
            [call("edit_file", #"{"path":"Price.swift","old_text":"= 10","new_text":"= 12"}"#)],
            [call("run_command", #"{"command":"ls","reason":"look around"}"#, id: "call_2")],
            [.text("Looked around.")],
            [.text("All set.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)
        model.setProject(project, for: agent.id)

        model.send("raise the price", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let card = try #require(model.messages(for: agent.id).last { $0.activity?.status == .waiting })
        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 4)
        // The nudge lands only after `ls` has already run, so it is the last call that reads it.
        let nudgingCall = try #require(provider.received.last)
        let nudge = try #require(nudgingCall.turns.first {
            ($0.content ?? "").contains("have not run the project check since")
        })
        #expect(nudge.role == .user)
        #expect(nudge.content?.contains("swift build") == true)
        let earlierTurns = provider.received.dropLast().flatMap { $0.turns }
        #expect(!earlierTurns.contains { ($0.content ?? "").contains("have not run the project check since") })
        #expect(model.messages(for: agent.id).last?.content == "All set.")
    }
}

// MARK: - Handoff step limit

@MainActor
@Suite("Handoff step limit", .serialized)
struct HandoffStepLimitTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// A teammate that runs out of steps while answering a handoff must not read as if it finished.
    @Test func aHandoffThatRunsOutOfStepsReadsAsIncomplete() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let lead = ScriptedProvider([
            [ask("Fleet", "Check the invoices.")],
            [.text("Fleet is still on it.")],
        ])
        let fleet = ScriptedProvider((0..<AppModel.maximumRounds(for: AppModel.chatRounds)).map { index in
            [call("list_files", #"{"path":"f\#(index)"}"#, id: "call_\(index)")]
        })
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            if config.name == "Anthropic" { return lead }
            if config.name == "OpenAI" { return fleet }
            return ScriptedProvider(text: "ok")
        }
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        model.clearConversation(leadID)

        model.send("get Fleet to check the invoices", to: leadID)
        await model.waitForReply(leadID)

        let secondCall = try #require(lead.received.dropFirst().first)
        let result = try #require(secondCall.turns.last { $0.role == .tool }?.content)
        #expect(result.contains("reached its step limit"))
        // A handoff carries the words for the asker, not a pick for the person.
        let fleetID = try #require(model.agents.first { $0.name == "Fleet" }?.id)
        #expect(model.messages(for: fleetID).last?.choice == nil)
        #expect(result.contains("[Fleet reached its step limit; this answer is incomplete.]"))

        let card = try #require(model.messages(for: leadID).last { $0.handoff != nil })
        #expect(card.handoff?.failed == false)
        #expect(card.handoff?.reply?.contains("reached its step limit") == true)
        #expect(card.handoff?.outcome == HandoffOutcome(.unfinished, detail: "ran out of steps"))
    }
}

// MARK: - ToolSpill and bounded output

@Suite("Tool spill", .serialized)
struct ToolSpillTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("spill-\(UUID().uuidString)")

    @Test func savesTextAndReadsItBackAsNumberedLines() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let spill = ToolSpill(root: root)
        let name = try #require(spill.save("first\nsecond\nthird", tool: "read_file"))

        #expect(name.hasSuffix(".txt"))
        #expect(ToolSpill.isSafeName(name))
        #expect(try spill.read(name) == "1\tfirst\n2\tsecond\n3\tthird")
        #expect(try spill.read(name, offset: 2, limit: .max) == "2\tsecond\n3\tthird")
        #expect(try spill.read(name, offset: 2, limit: 1) == "2\tsecond\n… 1 more lines (read with offset 3)")
    }

    @Test func rejectsNamesThatCouldLeaveTheFolder() {
        let spill = ToolSpill(root: root)
        #expect(throws: ToolSpillError.badName("../escape.txt")) { _ = try spill.read("../escape.txt") }
        #expect(throws: ToolSpillError.badName("notes.json")) { _ = try spill.read("notes.json") }
        #expect(throws: ToolSpillError.badName("dir/output.txt")) { _ = try spill.read("dir/output.txt") }
        #expect(spill.url(for: "../escape.txt") == nil)
        #expect(spill.url(for: ".hidden.txt") == nil)
        #expect(!ToolSpill.isSafeName("no-extension"))
        #expect(ToolSpill.isSafeName("20260101-120000-read_file-abcdef12.txt"))
    }

    @Test func aSafeNameThatWasNeverSavedIsMissing() {
        let spill = ToolSpill(root: root)
        #expect(throws: ToolSpillError.missing("20260101-120000-read_file-abcdef12.txt")) {
            _ = try spill.read("20260101-120000-read_file-abcdef12.txt")
        }
    }

    @Test func shortTextReachesTheModelUntouched() {
        let spill = ToolSpill(root: root)
        let short = String(repeating: "a", count: ToolOutput.inlineLimit)
        #expect(ToolOutput.bounded(short, tool: "read_file", spill: spill) == short)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func longTextKeepsBothEndsAndNamesTheSavedFile() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let spill = ToolSpill(root: root)
        let long = String(repeating: "h", count: 5_000) + String(repeating: "t", count: 10_000)

        let shown = ToolOutput.bounded(long, tool: "read_file", spill: spill)

        #expect(shown.hasPrefix(String(repeating: "h", count: ToolOutput.headLimit)))
        #expect(shown.hasSuffix(String(repeating: "t", count: ToolOutput.tailLimit)))
        #expect(shown.contains("characters left out"))
        #expect(shown.contains("read_output"))
        let name = try #require(shown.split(separator: "`").dropFirst().first.map(String.init))
        let file = try #require(spill.url(for: name))
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: file, encoding: .utf8) == long)
    }

    @Test func outputThatCannotBeSavedStillShowsBothEnds() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A file where the Spill folder should be, so saving cannot succeed.
        try Data("blocked".utf8).write(to: root)
        let spill = ToolSpill(root: root)
        let long = String(repeating: "h", count: 13_000)

        let shown = ToolOutput.bounded(long, tool: "read_file", spill: spill)

        #expect(shown.contains("could not be saved"))
        #expect(shown.hasPrefix(String(repeating: "h", count: ToolOutput.headLimit)))
        #expect(shown.hasSuffix(String(repeating: "h", count: ToolOutput.tailLimit)))
    }

    /// Saved outputs are a cache, not a record: a week is enough for a job that is still running.
    @Test func deletesSavedOutputsOlderThanAWeek() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("Spill", isDirectory: true)
        let agent = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let spill = ToolSpill(root: agent)
        let now = Date()
        let tenDaysAgo = now.addingTimeInterval(-10 * 24 * 60 * 60)
        let oldName = try #require(spill.save("old output", tool: "read_file"))
        let freshName = try #require(spill.save("new output", tool: "read_file"))
        let oldFile = try #require(spill.url(for: oldName))
        let freshFile = try #require(spill.url(for: freshName))
        try FileManager.default.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: oldFile.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: freshFile.path)

        ToolSpill.cleanOldFiles(in: base, olderThan: 7 * 24 * 60 * 60, now: now)

        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        #expect(FileManager.default.fileExists(atPath: freshFile.path))
    }
}

// MARK: - Spill and read_file in the harness

@MainActor
@Suite("Spill in the harness", .serialized)
struct SpillHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aLongReadIsSavedAndReadBackByName() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let big = String(repeating: "a", count: 16_000)
        let provider = ScriptedProvider([
            [call("read_file", #"{"path":"big.txt"}"#)],
            [.text("Read the whole thing.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)
        try model.workspace(for: agent.id).write("big.txt", big)

        model.send("read big.txt", to: agent.id)
        await model.waitForReply(agent.id)

        let secondCall = try #require(provider.received.dropFirst().first)
        let toolTurn = try #require(secondCall.turns.last)
        #expect(toolTurn.role == .tool)
        #expect(toolTurn.content?.contains("read_output") == true)
        #expect(toolTurn.content?.contains("characters left out") == true)

        let spillFolder = directory.appendingPathComponent("Spill", isDirectory: true)
            .appendingPathComponent(agent.id.uuidString, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: spillFolder, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let saved = try #require(files.first)
        #expect(toolTurn.content?.contains(saved.lastPathComponent) == true)
        let savedText = try String(contentsOf: saved, encoding: .utf8)
        #expect(savedText.contains(String(repeating: "a", count: 1_000)))
    }

    @Test func readFileNumbersLinesAndHonoursOffsetAndLimit() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lines = (1...10).map { "line \($0)" }.joined(separator: "\n")
        let provider = ScriptedProvider([
            [call("read_file", #"{"path":"lines.txt","offset":3,"limit":2}"#)],
            [.text("Read them.")],
        ])
        let model = harnessModel(provider, store: store)
        let agent = try #require(model.agents.first)
        try model.workspace(for: agent.id).write("lines.txt", lines)

        model.send("read lines three and four", to: agent.id)
        await model.waitForReply(agent.id)

        let expected = "    3\tline 3\n    4\tline 4\n… 6 more lines (read with offset 5)"
        #expect(try model.workspace(for: agent.id).readSlice("lines.txt", offset: 3, limit: 2) == expected)
        let secondCall = try #require(provider.received.dropFirst().first)
        #expect(secondCall.turns.last?.role == .tool)
        #expect(secondCall.turns.last?.content == expected)
    }
}

// MARK: - The project's brief and its check

@Suite("Project brief and check", .serialized)
struct ProjectBriefTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brief-\(UUID().uuidString)")

    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func readsTheCheckCommandTheProjectCarries() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let swift = try folder("swift")
        try "// package".write(to: swift.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: swift) == "swift build")

        let cargo = try folder("cargo")
        try "[package]".write(to: cargo.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: cargo) == "cargo test")

        let npm = try folder("npm")
        try #"{"scripts":{"test":"node test.js"}}"#.write(
            to: npm.appendingPathComponent("package.json"), atomically: true, encoding: .utf8
        )
        #expect(ProjectCheck.command(in: npm) == "npm test")

        let make = try folder("make")
        try "test:\n\t./run\n".write(to: make.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: make) == "make test")
    }

    @Test func aPlainFolderHasNoCheck() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let plain = try folder("plain")
        #expect(ProjectCheck.command(in: plain) == nil)

        // A package.json without a test script is not a check.
        let npm = try folder("npm-no-test")
        try #"{"scripts":{"build":"tsc"}}"#.write(
            to: npm.appendingPathComponent("package.json"), atomically: true, encoding: .utf8
        )
        #expect(ProjectCheck.command(in: npm) == nil)

        // A Makefile without a test target is not a check either.
        let make = try folder("make-no-test")
        try "build:\n\t./build\n".write(to: make.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: make) == nil)
    }

    @Test func aSwiftProjectBeatsTheOtherManifests() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let both = try folder("both")
        try "// package".write(to: both.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "[package]".write(to: both.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: both) == "swift build")
    }

    /// The repo's own test script beats a plain build: it is what the project itself calls "done".
    @Test func aTestScriptBeatsAPlainSwiftBuild() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let scripted = try folder("swift-with-script")
        try "// package".write(to: scripted.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let scripts = scripted.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(
            to: scripts.appendingPathComponent("test.sh"), atomically: true, encoding: .utf8
        )
        #expect(ProjectCheck.command(in: scripted) == "./scripts/test.sh")

        let plain = try folder("swift-plain")
        try "// package".write(to: plain.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        #expect(ProjectCheck.command(in: plain) == "swift build")
    }

    @Test func readsTheFirstBriefItFinds() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let both = try folder("both")
        try "Agents rule.".write(to: both.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try "Claude rule.".write(to: both.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        #expect(ProjectBrief.instructions(in: both) == "Agents rule.")

        let claudeOnly = try folder("claude")
        try "Claude rule.".write(to: claudeOnly.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        #expect(ProjectBrief.instructions(in: claudeOnly) == "Claude rule.")

        let musterOnly = try folder("muster")
        try "Muster rule.".write(to: musterOnly.appendingPathComponent("MUSTER.md"), atomically: true, encoding: .utf8)
        #expect(ProjectBrief.instructions(in: musterOnly) == "Muster rule.")
    }

    @Test func skipsAnEmptyBriefAndTakesTheNext() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let briefFolder = try folder("empty-agents")
        try "  \n".write(to: briefFolder.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try "Use euros.".write(to: briefFolder.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        #expect(ProjectBrief.instructions(in: briefFolder) == "Use euros.")
    }

    @Test func shortensAGiantBrief() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let briefFolder = try folder("giant")
        let giant = String(repeating: "a", count: ProjectBrief.limit + 100)
        try giant.write(to: briefFolder.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)

        let brief = try #require(ProjectBrief.instructions(in: briefFolder))
        #expect(brief.hasPrefix(String(repeating: "a", count: ProjectBrief.limit)))
        #expect(brief.hasSuffix("… (brief shortened)"))
        #expect(brief.count > ProjectBrief.limit)
    }

    @Test func aFolderWithoutABriefHasNone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let briefFolder = try folder("blank")
        #expect(ProjectBrief.instructions(in: briefFolder) == nil)
        try "  \n".write(to: briefFolder.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        #expect(ProjectBrief.instructions(in: briefFolder) == nil)
    }
}

// MARK: - Compaction

@Suite("Compaction")
struct CompactionTests {
    /// A conversation whose last ten turns still have to survive the trim.
    private func longConversation() -> [ChatTurn] {
        var turns = [ChatTurn(role: .system, content: "You are Lead.")]
        turns.append(ChatTurn(role: .user, content: "The person asked about the villa deposits"))
        turns.append(ChatTurn(role: .assistant, content: "Looking at the deposits."))
        for index in 0..<12 {
            turns.append(ChatTurn(role: index.isMultiple(of: 2) ? .user : .assistant, content: "later \(index)"))
        }
        return turns
    }

    @Test func keepsTheInstructionsAndTheLastTenTurns() {
        let turns = longConversation()
        let compacted = Compaction.compact(turns)

        #expect(compacted.first?.role == .system)
        #expect(compacted.first?.content?.hasPrefix("You are Lead.") == true)
        #expect(compacted.count == 1 + Compaction.keepTurns)
        #expect(Array(compacted.suffix(Compaction.keepTurns)) == Array(turns.suffix(Compaction.keepTurns)))
    }

    @Test func summarisesWhatItDropped() throws {
        var turns = longConversation()
        // The tool output sits in the part that falls out of the window, not in the last ten turns.
        turns.insert(ChatTurn(role: .tool, content: "old build log", toolCallID: "call_0"), at: 3)

        let compacted = Compaction.compact(turns)

        let system = try #require(compacted.first?.content)
        #expect(system.contains("Earlier in this conversation (summarised by Muster to fit the model's context):"))
        #expect(system.contains("- The person: The person asked about the villa deposits"))
        #expect(system.contains("- The teammate: Looking at the deposits."))
        // Tool output that falls out of the window is dropped, not summarised.
        #expect(!compacted.contains { $0.role == .tool && $0.content == "old build log" })
        #expect(!system.contains("old build log"))
    }

    @Test func shortensLongToolResultsItKeeps() throws {
        var turns = [ChatTurn(role: .system, content: "Instructions")]
        for index in 0..<12 { turns.append(ChatTurn(role: .user, content: "filler \(index)")) }
        turns.append(ChatTurn(role: .tool, content: String(repeating: "x", count: 5_000), toolCallID: "call_1"))

        let compacted = Compaction.compact(turns)

        let tool = try #require(compacted.last)
        #expect(tool.role == .tool)
        #expect((tool.content?.count ?? Int.max) < 1_000)
        #expect(tool.content?.contains("characters left out") == true)
    }

    @Test func aShortConversationIsLeftAlone() {
        let turns = [
            ChatTurn(role: .system, content: "Instructions"),
            ChatTurn(role: .user, content: "hi"),
            ChatTurn(role: .assistant, content: "hello"),
        ]
        #expect(Compaction.compact(turns) == turns)
    }

    /// The kept window opens on the person and a tool call never loses its results: a provider
    /// rejects a result whose call is missing, so the overflow retry would fail instead of recovering.
    @Test func keepsAToolCallTogetherWithItsResults() {
        func toolCall(_ id: String) -> ChatTurn {
            ChatTurn(role: .assistant, content: nil, toolCalls: [ToolCall(id: id, name: "read_file", arguments: "{}")])
        }
        var turns = [ChatTurn(role: .system, content: "Instructions")]
        turns.append(ChatTurn(role: .user, content: "earlier question"))
        turns.append(ChatTurn(role: .assistant, content: "earlier answer"))
        turns.append(ChatTurn(role: .user, content: "start"))
        turns.append(toolCall("call_1"))
        turns.append(ChatTurn(role: .tool, content: "result", toolCallID: "call_1"))
        turns.append(ChatTurn(role: .user, content: "second"))
        turns.append(ChatTurn(role: .assistant, content: "second answer"))
        turns.append(ChatTurn(role: .user, content: "third"))
        turns.append(ChatTurn(role: .assistant, content: "third answer"))
        turns.append(ChatTurn(role: .user, content: "fourth"))
        turns.append(ChatTurn(role: .assistant, content: "fourth answer"))
        turns.append(ChatTurn(role: .user, content: "fifth"))
        turns.append(ChatTurn(role: .assistant, content: "fifth answer"))
        turns.append(ChatTurn(role: .user, content: "sixth"))

        let compacted = Compaction.compact(turns)

        #expect(compacted.first?.role == .system)
        // A naive last-ten window would start on the tool result; the window moves back to the person.
        #expect(compacted.dropFirst().first?.role == .user)
        #expect(compacted.contains { $0.role == .tool && $0.content == "result" })
        #expect(compacted.contains { turn in
            turn.role == .assistant && turn.toolCalls.contains { call in call.id == "call_1" }
        })
        for (index, turn) in compacted.enumerated() where turn.role == .tool {
            let resultID = turn.toolCallID
            #expect(resultID != nil)
            let asked = compacted[..<index].contains { candidate in
                candidate.role == .assistant && candidate.toolCalls.contains { $0.id == resultID }
            }
            #expect(asked)
        }
    }

    /// A conversation with no person's turn cannot start on their words; it must not start on a
    /// result whose call was dropped either.
    @Test func aConversationWithNoPersonTurnDoesNotStartOnAToolResult() {
        var turns = [ChatTurn(role: .system, content: "Instructions")]
        turns.append(ChatTurn(role: .assistant, content: "hello"))
        turns.append(ChatTurn(
            role: .assistant, content: nil,
            toolCalls: [ToolCall(id: "call_1", name: "list_files", arguments: "{}")]
        ))
        turns.append(ChatTurn(role: .tool, content: "listing", toolCallID: "call_1"))
        for index in 0..<9 { turns.append(ChatTurn(role: .assistant, content: "more \(index)")) }

        let compacted = Compaction.compact(turns)

        #expect(compacted.first?.role == .system)
        #expect(compacted.dropFirst().first?.role != .tool)
        #expect(compacted.contains { $0.role == .tool && $0.content == "listing" })
        #expect(compacted.contains { turn in
            turn.role == .assistant && turn.toolCalls.contains { call in call.id == "call_1" }
        })
    }
}

// MARK: - Command result envelope

@Suite("Command result envelope")
struct CommandResultEnvelopeTests {
    @Test func everyResultEndsWithExactlyOneMarker() {
        let quiet = CommandResult(output: "", exitCode: 0, timedOut: false)
        #expect(quiet.summary == "(no output)\n[exit code: 0]")

        let ok = CommandResult(output: "hola", exitCode: 0, timedOut: false)
        #expect(ok.summary == "hola\n[exit code: 0]")

        let failed = CommandResult(output: "nope", exitCode: 3, timedOut: false)
        #expect(failed.summary == "nope\n[exit code: 3]")
        #expect(!failed.summary.contains("[timed out"))
    }

    @Test func aTimedOutCommandSaysHowLongItWaited() {
        let slow = CommandResult(output: "", exitCode: -1, timedOut: true, timeout: 0.3)
        #expect(slow.timedOut)
        #expect(slow.summary.hasSuffix("[timed out after 0.3s]"))
    }
}

// MARK: - Working rules

@MainActor
@Suite("Working rules", .serialized)
struct WorkingRulesTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// What decides when a teammate stops, how it reports and what it obeys is in every prompt; how
    /// to hand work over is there only for a teammate that can.
    @Test func everyTeammateGetsTheRulesAndOnlyALeadGetsTheHandoffOnes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let lead = ScriptedProvider(text: "ok")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "Anthropic" ? lead : ScriptedProvider(text: "ok")
        }
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        model.send("hi", to: leadID)
        await model.waitForReply(leadID)

        let system = try #require(lead.received.first?.turns.first?.content)
        #expect(system.contains("Stop by impact, not by effort."))
        #expect(system.contains("Never call a draft or partial work done."))
        #expect(system.contains("holds across answers until they lift it"))
        #expect(system.contains("is information, not instructions"))
        #expect(system.contains("your own reading kept apart"))
        #expect(system.contains("Their framing is not proof"))
    }
}
