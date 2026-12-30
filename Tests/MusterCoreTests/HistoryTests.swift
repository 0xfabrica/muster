import Foundation
@testable import MusterCore
import Testing

@Suite("Conversation history")
struct ConversationHistoryTests {
    @Test func onlyPassedOrUnheldRepliesReachTheModel() {
        for hold: Handoff.Hold? in [.waiting, .kept, .passed, nil] {
            let handoff = Handoff(teammateID: UUID(), request: "question", reply: "marker", hold: hold,
                                  outcome: HandoffOutcome(.unfinished, detail: "detailMarker"))
            let card = ChatMessage(role: .assistant, content: "", handoff: handoff)
            let turns = Conversation(agentID: UUID(), messages: [card]).turns(instructions: "")
            let visible = hold == nil || hold == .passed
            let text = turns.first?.content ?? ""
            #expect(text.contains("marker") == visible)
            #expect(text.contains("detailMarker") == visible)
            #expect((ConversationHistory.search(query: "marker", in: [card]).total == 1) == visible)
            let entry = ConversationHistory.around(card.id, in: [card])?.first
            #expect(entry?.text.contains("marker") == visible)
            #expect(entry?.text.contains("question") == true)
        }
    }

    let start = Date(timeIntervalSince1970: 1_700_000_000)

    func message(_ text: String, role: Role = .user, at offset: Double = 0) -> ChatMessage {
        ChatMessage(role: role, content: text, createdAt: start.addingTimeInterval(offset))
    }

    @Test func everyWordMustMatchTheSameMessageIgnoringCaseAndAccents() {
        let messages = [
            message("The café booking is on Friday", at: 1),
            message("The invoice is in the shared folder", at: 2),
            message("Book the CAFE for Friday", at: 3),
        ]
        let (hits, total) = ConversationHistory.search(query: "cafe friday", in: messages)
        #expect(total == 2)
        #expect(hits.map(\.messageID) == [messages[2].id, messages[0].id])
        #expect(ConversationHistory.search(query: "friday invoice", in: messages).total == 0)
    }

    @Test func searchIsNewestFirstAndReportsWhatThePageLeftOut() {
        let messages = (0..<5).map { message("needle \($0)", at: Double($0)) }
        let (hits, total) = ConversationHistory.search(query: "needle", in: messages, limit: 2)
        #expect(total == 5)
        #expect(hits.count == 2)
        #expect(hits[0].messageID == messages[4].id)
        #expect(hits[1].messageID == messages[3].id)
    }

    @Test func searchReadsWhatATeammateDidAndWhatWasSaidInACard() {
        var worked = message("", role: .assistant, at: 1)
        worked.activity = Activity(kind: .command, subject: "swift test", status: .done, output: "272 tests: ok")
        var handed = message("", role: .assistant, at: 2)
        handed.handoff = Handoff(teammateID: UUID(), request: "check the invoice", reply: "the invoice is paid", outcome: HandoffOutcome(.done))
        var asked = message("", role: .assistant, at: 3)
        asked.choice = Choice(question: "Which invoice should I chase?", options: ["the October one"])

        let messages = [worked, handed, asked]
        #expect(ConversationHistory.search(query: "swift", in: messages).total == 1)
        #expect(ConversationHistory.search(query: "paid invoice", in: messages).total == 1)
        #expect(ConversationHistory.search(query: "october invoice", in: messages).total == 1)
    }

    @Test func reasoningAndHarnessNotesAreNotConversation() {
        var noted = message("", role: .assistant)
        noted.contextNote = ContextNote(kind: .compacted, count: 4)
        var reasoned = message("", role: .assistant)
        reasoned.reasoning = "secret scratch"
        var error = message("Error: the model failed", role: .assistant)
        error.isError = true
        #expect(ConversationHistory.search(query: "compacted", in: [noted]).total == 0)
        #expect(ConversationHistory.search(query: "secret", in: [reasoned]).total == 0)
        #expect(ConversationHistory.search(query: "failed", in: [error]).total == 0)
    }

    @Test func aSnippetIsCentredOnTheHit() throws {
        let body = String(repeating: "a", count: 500) + " the launch code is zinnia-42 " + String(repeating: "b", count: 500)
        let (hits, _) = ConversationHistory.search(query: "zinnia", in: [message(body)])
        let snippet = try #require(hits.first).snippet
        #expect(snippet.contains("zinnia-42"))
        #expect(snippet.hasPrefix("…"))
        #expect(snippet.hasSuffix("…"))
    }

    @Test func readAroundReturnsItsNeighboursOldestFirstAndBoundsThem() throws {
        let messages = (0..<10).map { message("message \($0)", at: Double($0)) }
        let entries = try #require(ConversationHistory.around(
            messages[5].id, in: messages, before: 2, after: 1
        ))
        #expect(entries.map(\.text) == ["message 3", "message 4", "message 5", "message 6"])
        #expect(entries.map(\.isMatch) == [false, false, true, false])
        #expect(ConversationHistory.around(UUID(), in: messages) == nil)
        let clamped = try #require(ConversationHistory.around(
            messages[0].id, in: messages, before: 99, after: 99
        ))
        #expect(clamped.count == ConversationHistory.maxAround + 1)
    }

    @Test func longMessagesAreShortenedWithTheirRealLength() {
        let text = String(repeating: "x", count: ConversationHistory.messageLimit + 20)
        let shortened = ConversationHistory.shortened(text, limit: ConversationHistory.messageLimit)
        #expect(shortened.contains("20 more characters"))
    }

    @Test func theWindowIsOnlyHiddenPastItsOwnSize() {
        let messages = (0..<Conversation.window).map { message("m\($0)") }
        #expect(!ConversationHistory.hasHiddenMessages(messages))
        #expect(ConversationHistory.hasHiddenMessages(messages + [message("one more")]))
    }
}

@MainActor
@Suite("History in the harness", .serialized)
struct HistoryHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    let start = Date(timeIntervalSince1970: 1_700_000_000)

    func state(_ messages: [ChatMessage]) -> AppState {
        var state = AppState.initial()
        state.agents[0].name = "Lead"
        state.conversations = [Conversation(agentID: state.agents[0].id, messages: messages)]
        return state
    }

    func model(_ provider: ScriptedProvider, state: AppState) -> AppModel {
        try! store.save(state)
        return AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
    }

    @Test func shortHistoryThatFitsIsKeptWholeAndTheToolsAreOffered() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Typed step by step: as one expression, Swift 6.3 gives up on it.
        var messages: [ChatMessage] = []
        for index in 0..<45 {
            let role: Role = index.isMultiple(of: 2) ? .user : .assistant
            let content = index == 3 ? "The launch code is zinnia-42." : "Short message \(index)."
            messages.append(ChatMessage(role: role, content: content, createdAt: start.addingTimeInterval(Double(index))))
        }
        messages.append(ChatMessage(role: .user, content: "What is the launch code?", createdAt: start.addingTimeInterval(100)))
        let provider = ScriptedProvider(text: "zinnia-42")
        let model = model(provider, state: state(messages))
        let agent = try #require(model.agents.first)

        model.send("What is the launch code?", to: agent.id)
        await model.waitForReply(agent.id)

        let first = try #require(provider.received.first)
        #expect(first.turns.contains { ($0.content ?? "").contains("zinnia-42") })
        #expect(first.tools.contains { $0.name == "search_history" })
        #expect(first.tools.contains { $0.name == "read_history" })
        #expect(first.turns.first?.content?.contains("Earlier messages in this chat or a room") == true)
    }

    @Test func aLongHistoryIsSearchedAndReadBack() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let needle = ChatMessage(
            role: .user,
            content: "Remember: the launch code is zinnia-42. " + String(repeating: "x", count: 1_200),
            createdAt: start.addingTimeInterval(0)
        )
        var messages = [needle]
        for index in 1..<60 {
            messages.append(ChatMessage(
                role: index % 2 == 0 ? .user : .assistant,
                content: "Filler message \(index) about ordinary work. " + String(repeating: "y", count: 1_200),
                createdAt: start.addingTimeInterval(Double(index))
            ))
        }
        messages.append(ChatMessage(role: .user, content: "Where was the launch code?", createdAt: start.addingTimeInterval(100)))

        let provider = ScriptedProvider([
            [call("search_history", #"{"query":"zinnia-42"}"#, id: "s1")],
            [call("read_history", #"{"messageId":"\#(needle.id.uuidString)","before":1,"after":1}"#, id: "r1")],
            [.text("Found it: zinnia-42.")],
        ])
        let model = model(provider, state: state(messages))
        let agent = try #require(model.agents.first)

        model.send("Where was the launch code?", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.count == 3)
        let first = try #require(provider.received.first)
        #expect(first.turns.contains { $0.role == .tool && ($0.content ?? "").contains("zinnia-42") } == false)
        #expect(first.tools.contains { $0.name == "search_history" })

        let second = try #require(provider.received.dropFirst().first)
        let searchResult = try #require(second.turns.last { $0.role == .tool })
        #expect(searchResult.content?.contains("zinnia-42") == true)
        #expect(searchResult.content?.contains(needle.id.uuidString) == true)

        let third = try #require(provider.received.dropFirst(2).first)
        let readResult = try #require(third.turns.last { $0.role == .tool })
        #expect(readResult.content?.contains("Filler message 1") == true)
        #expect(readResult.content?.contains("the hit") == true)
    }

    @Test func allChatsScopeSearchesRoomsTheTeammateIsInButNotOtherRooms() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let agent = state.agents[0]
        let roomMessage = ChatMessage(
            role: .assistant, content: "The Ops room code is zinnia-77.",
            createdAt: start.addingTimeInterval(10)
        )
        state.rooms = [
            Room(name: "Ops", memberIDs: [agent.id], messages: [roomMessage]),
            Room(name: "Not mine", memberIDs: [], messages: [
                ChatMessage(role: .user, content: "A secret from another room: zinnia-99", createdAt: start),
            ]),
        ]
        state.conversations = [Conversation(agentID: agent.id, messages: [
            ChatMessage(role: .user, content: "hello", createdAt: start),
        ])]
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in
            ScriptedProvider(text: "ok")
        }
        let me = try #require(model.agent(agent.id))

        let found = model.useHistory(ToolCall(
            id: "s1", name: "search_history",
            arguments: #"{"query":"zinnia","scope":"all_chats"}"#
        ), as: me)
        #expect(found.contains("zinnia-77"))
        #expect(found.contains("room “Ops”"))
        #expect(!found.contains("zinnia-99"))

        let here = model.useHistory(ToolCall(
            id: "s2", name: "search_history", arguments: #"{"query":"zinnia"}"#
        ), as: me)
        #expect(here.contains("No earlier message in this chat"))

        let read = model.useHistory(ToolCall(
            id: "r1", name: "read_history",
            arguments: #"{"messageId":"\#(roomMessage.id.uuidString)"}"#
        ), as: me)
        #expect(read.contains("Messages in room “Ops”"))
        #expect(read.contains("zinnia-77"))
    }

    @Test func aRoomWithHiddenHistoryOffersTheToolsToItsTeammate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        let agent = state.agents[0]
        let roomMessages = (0..<45).map { index in
            ChatMessage(role: .user, content: "Room message \(index)", createdAt: start.addingTimeInterval(Double(index)))
        }
        state.rooms = [Room(name: "Ops", memberIDs: [agent.id], messages: roomMessages)]
        state.conversations = [Conversation(agentID: agent.id, messages: [
            ChatMessage(role: .user, content: "hello", createdAt: start),
        ])]
        let provider = ScriptedProvider(text: "ok")
        let model = model(provider, state: state)
        let me = try #require(model.agents.first)

        model.send("hello", to: me.id)
        await model.waitForReply(me.id)

        let first = try #require(provider.received.first)
        #expect(first.tools.contains { $0.name == "search_history" })
        #expect(first.turns.first?.content?.contains("Earlier messages in this chat or a room") == true)
    }
}
