import Foundation
import Testing
@testable import MusterCore

@Suite("Daily-flow ergonomics")
@MainActor
struct DailyFlowTests {
    private func makeModel(
        _ responses: [ScriptedStep] = [],
        name: String = "daily-flow"
    ) throws -> (AppModel, UUID, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("muster-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let provider = StepScriptedProvider(steps: responses)
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider }
        )
        let lead = try #require(model.agents.first)
        return (model, lead.id, dir)
    }

    @Test func regenerateLastReplyReplacesErrorOrReplyCleanly() async throws {
        let (model, leadID, dir) = try makeModel([
            .error("Rate limit exceeded"),
            .text("Recovered answer."),
            .text("Second try answer."),
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        model.send("Explain the bug", to: leadID)
        await model.waitForReply(leadID)
        #expect(model.messages(for: leadID).last?.isError == true)
        #expect(model.canRegenerateLastReply(in: leadID))

        model.regenerateLastReply(in: leadID)
        await model.waitForReply(leadID)
        let afterFirstRetry = model.messages(for: leadID)
        #expect(afterFirstRetry.count == 2)
        #expect(afterFirstRetry.first?.content == "Explain the bug")
        #expect(afterFirstRetry.last?.content == "Recovered answer.")
        #expect(afterFirstRetry.last?.isError == false)

        // Regenerating a normal reply replaces it cleanly too.
        model.regenerateLastReply(in: leadID)
        await model.waitForReply(leadID)
        let afterSecondRetry = model.messages(for: leadID)
        #expect(afterSecondRetry.count == 2)
        #expect(afterSecondRetry.last?.content == "Second try answer.")
    }

    @Test func editingOnlyReplacesHistoryOnResendAndRetainsFilesAndQuote() async throws {
        let (model, lead, dir) = try makeModel([.text("First reply"), .text("Second reply"), .text("Revised")])
        defer { try? FileManager.default.removeItem(at: dir) }
        model.send("First question", to: lead)
        await model.waitForReply(lead)
        let target = try #require(model.messages(for: lead).last)
        let report = dir.appendingPathComponent("sales.csv")
        try "April,20".write(to: report, atomically: true, encoding: .utf8)
        let file = try model.importFile(report, for: lead)
        model.send("Second question", to: lead, references: [file], replyingTo: target.id)
        await model.waitForReply(lead)
        let history = model.messages(for: lead)
        let prompt = try #require(history.first { $0.content == "Second question" })
        model.setDraft("Keep my draft", for: lead)
        model[composer: .chat(lead)].replyID = target.id
        let edit = try #require(model.prepareEdit(prompt.id, in: lead))
        #expect(edit.original == prompt)
        #expect(edit.laterCount == 1)
        #expect(model.messages(for: lead) == history)
        #expect(model.resendEdit(edit, text: " ", retaining: []) != nil)
        #expect(model.messages(for: lead) == history)
        #expect(model.resendEdit(edit, text: "Corrected", retaining: [file]) == nil)
        await model.waitForReply(lead)
        let result = model.messages(for: lead)
        #expect(result.count == 4)
        #expect(result.prefix(2).elementsEqual(history.prefix(2)))
        let revised = try #require(result.first { $0.content == "Corrected" })
        #expect(revised.attachments == [file])
        #expect(revised.replyTo?.messageID == target.id)
        #expect(result.last?.content == "Revised")
        #expect(model.draft(for: lead) == "Keep my draft")
        #expect(model.replyTarget(in: .chat(lead)) == target)
    }

    @Test func staleEditsNeverRemoveNewMessagesOrSendMissingFiles() throws {
        let (model, lead, dir) = try makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        var prompt = ChatMessage(role: .user, content: "")
        let file = Reference.file(agentID: lead, path: "missing.csv")
        prompt.attachments = [file]
        model.append(prompt, to: lead)
        #expect(model.quote(prompt, speaker: lead).text == "missing.csv")
        let edit = try #require(model.prepareEdit(prompt.id, in: lead))
        #expect(model.resendEdit(edit, text: "New", retaining: [file]) != nil)
        model.append(ChatMessage(role: .assistant, content: "New reply"), to: lead)
        let history = model.messages(for: lead)
        #expect(model.resendEdit(edit, text: "New", retaining: []) != nil)
        #expect(model.messages(for: lead) == history)
    }

    @Test func replySelectionFollowsItsConversationAndClearsWithIt() throws {
        let (model, lead, dir) = try makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        let line = ChatMessage(role: .assistant, content: "Chat")
        model.append(line, to: lead)
        model[composer: .chat(lead)].replyID = line.id
        let room = model.addRoom(memberIDs: [lead])
        let other = ChatMessage(role: .assistant, content: "Room", author: lead)
        model.updateRoom(room.id) { $0.messages.append(other) }
        model[composer: .room(room.id)].replyID = other.id
        model.selectedAgentID = lead
        #expect(model.replyTarget(in: .chat(lead)) == line)
        #expect(model.replyTarget(in: .room(room.id)) == other)
        model.clearRoom(room.id)
        #expect(model.replyTarget(in: .room(room.id)) == nil)
        #expect(model.replyTarget(in: .chat(lead)) == line)
        model.clearConversation(lead)
        #expect(model.replyTarget(in: .chat(lead)) == nil)
    }

    @Test func pendingApprovalResolvesFromKeyboardAndSkipsLoginRequests() async throws {
        let call = ToolCall(id: "c1", name: "run_command", arguments: #"{"command":"echo hi"}"#)
        let (model, leadID, dir) = try makeModel([
            .toolCall(call),
            .text("Command finished."),
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        model.send("Say hi", to: leadID)
        // Wait until the approval card appears.
        for _ in 0..<80 {
            if model.pendingApproval(in: leadID) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let pending = try #require(model.pendingApproval(in: leadID))
        #expect(pending.approveLabel == "Run")
        #expect(pending.denyLabel == "Deny")

        let resolved = model.resolvePendingApproval(in: leadID, approve: true)
        #expect(resolved)
        await model.waitForReply(leadID)
        #expect(model.pendingApproval(in: leadID) == nil)
        #expect(model.messages(for: leadID).last?.content == "Command finished.")
    }

    @Test func transcriptExportFormatsChatsAndRoomsCleanly() throws {
        let (model, leadID, dir) = try makeModel([])
        defer { try? FileManager.default.removeItem(at: dir) }

        let lead = try #require(model.agent(leadID))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let messages: [ChatMessage] = [
            ChatMessage(role: .user, content: "Review `Auth.swift`", createdAt: now),
            ChatMessage(role: .assistant, content: "", createdAt: now, activity: Activity(kind: .edit, subject: "Auth.swift", status: .done)),
            ChatMessage(role: .assistant, content: "Fixed the token refresh race.", createdAt: now),
            ChatMessage(role: .assistant, content: "Transient error", createdAt: now, isError: true),
        ]
        let md = TranscriptExport.markdown(for: lead, messages: messages, userName: "Marta", agents: model.agents, exportedAt: now)
        #expect(md.contains("# \(lead.name)"))
        #expect(md.contains("## Marta ·"))
        #expect(md.contains("Review `Auth.swift`"))
        #expect(md.contains("_Edited `Auth.swift`_"))
        #expect(md.contains("Fixed the token refresh race."))
        #expect(!md.contains("Transient error"))

        let filename = TranscriptExport.suggestedFilename(for: "Code Review / Auth!", now: now)
        #expect(filename.hasPrefix("code-review-auth-"))
        #expect(filename.hasSuffix(".md"))

        let room = model.addRoom(name: "Offsite", memberIDs: [leadID])
        let roomMessages: [ChatMessage] = [
            ChatMessage(role: .user, content: "Thoughts?", createdAt: now),
            ChatMessage(role: .assistant, content: "Ship it.", createdAt: now, author: leadID),
        ]
        var filledRoom = room
        filledRoom.messages = roomMessages
        let roomMD = TranscriptExport.markdown(for: filledRoom, userName: "Marta", agents: model.agents, exportedAt: now)
        #expect(roomMD.contains("# Offsite"))
        #expect(roomMD.contains("## \(lead.name) ·"))
        #expect(roomMD.contains("Ship it."))
    }

    @Test func composerOffersBuiltInSlashCommandsForChatsAndRooms() async throws {
        let (model, leadID, dir) = try makeModel([.text("All good.")])
        defer { try? FileManager.default.removeItem(at: dir) }

        // Empty chat: no retry/compact/export yet.
        #expect(model.availableSlashCommands(in: .chat(leadID)).isEmpty)

        model.send("Hello", to: leadID)
        await model.waitForReply(leadID)

        let chatCommands = model.availableSlashCommands(in: .chat(leadID))
        #expect(chatCommands.contains(.retry))
        #expect(chatCommands.contains(.compact))
        #expect(chatCommands.contains(.copy))
        #expect(chatCommands.contains(.export))
        #expect(chatCommands.contains(.clear))
        #expect(model.matchingSlashCommand(for: " /compact ", in: .chat(leadID)) == .compact)
        #expect(model.matchingSlashCommand(for: "/compact extra words", in: .chat(leadID)) == nil)

        let suggestions = model.suggestions(for: "/cop", in: .chat(leadID))
        #expect(suggestions.contains { $0.reference == .slashCommand(.copy) })

        let room = model.addRoom(name: "Review", memberIDs: [leadID])
        #expect(model.availableSlashCommands(in: .room(room.id)).contains(.review))
        #expect(model.matchingSlashCommand(for: "/review", in: .room(room.id)) == .review)
    }

    @Test func draftsPersistPerConversationAndClearWhenWhitespaceOnly() throws {
        let (model, leadID, dir) = try makeModel([])
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(model.draft(for: leadID).isEmpty)
        #expect(model.draftPreview(for: leadID) == nil)

        model.setDraft("Check the invoice\nfor April", for: leadID)
        #expect(model.draft(for: leadID) == "Check the invoice\nfor April")
        #expect(model.draftPreview(for: leadID) == "Check the invoice for April")

        // Whitespace-only clears the draft cleanly so the sidebar indicator disappears.
        model.setDraft("   \n  ", for: leadID)
        #expect(model.draft(for: leadID).isEmpty)
        #expect(model.draftPreview(for: leadID) == nil)
    }

    @Test func conversationSearchFindsDiacriticInsensitiveMatchesInOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = ChatMessage(role: .user, content: "Plan the Málaga offsite", createdAt: now)
        let second = ChatMessage(role: .assistant, content: "Nothing here", createdAt: now)
        let third = ChatMessage(role: .assistant, content: "", createdAt: now, activity: Activity(kind: .command, subject: "grep malaga notes.md", status: .done))
        let fourth = ChatMessage(role: .assistant, content: "MALAGA flights booked.", createdAt: now)

        let matches = ConversationSearch.matchingMessageIDs(for: "malaga", in: [first, second, third, fourth])
        #expect(matches == [first.id, third.id, fourth.id])
        #expect(ConversationSearch.matchingMessageIDs(for: "   ", in: [first, second]).isEmpty)
    }

    @Test func sentPromptHistoryReturnsNewestFirstAndDeduplicatesRepeats() async throws {
        let (model, leadID, dir) = try makeModel([.text("1"), .text("2"), .text("3")])
        defer { try? FileManager.default.removeItem(at: dir) }

        model.send("First prompt", to: leadID)
        await model.waitForReply(leadID)
        model.send("Repeated prompt", to: leadID)
        await model.waitForReply(leadID)
        model.send("Repeated prompt", to: leadID)
        await model.waitForReply(leadID)

        let history = model.sentPromptHistory(in: .chat(leadID))
        #expect(history == ["Repeated prompt", "First prompt"])
    }

    @Test func pauseAndResumeAllRoutinesOnlyRestoresPreviouslyEnabledOnes() throws {
        let (model, leadID, dir) = try makeModel([])
        defer { try? FileManager.default.removeItem(at: dir) }

        let active = model.addRoutine(
            for: leadID, title: "Morning brief", instructions: "Summarize today",
            schedule: Schedule(kind: .daily, hour: 8, minute: 0, weekdays: [], everyHours: 1)
        )
        let alreadyPaused = model.addRoutine(
            for: leadID, title: "Weekly audit", instructions: "Audit spend",
            schedule: Schedule(kind: .daily, hour: 9, minute: 0, weekdays: [], everyHours: 1)
        )
        var pausedCopy = alreadyPaused
        pausedCopy.enabled = false
        model.updateRoutine(pausedCopy)

        #expect(model.enabledRoutineCount == 1)
        let pausedCount = model.pauseAllRoutines()
        #expect(pausedCount == 1)
        #expect(model.enabledRoutineCount == 0)
        #expect(model.hasGloballyPausedRoutines)

        let resumedCount = model.resumePausedRoutines()
        #expect(resumedCount == 1)
        #expect(!model.hasGloballyPausedRoutines)
        #expect(model.routine(active.id)?.enabled == true)
        #expect(model.routine(alreadyPaused.id)?.enabled == false)
    }

    @Test func pinningMessagesAndForwardingPopulatePanelAndTargetDraft() async throws {
        let (model, leadID, dir) = try makeModel([.text("Lucía starts Thursday at 11:00.")])
        defer { try? FileManager.default.removeItem(at: dir) }

        model.send("Confirm cleaner", to: leadID)
        await model.waitForReply(leadID)
        let reply = try #require(model.messages(for: leadID).last)
        #expect(model.pinnedMessages(in: leadID).isEmpty)

        model.togglePinMessage(reply.id)
        #expect(model.pinnedMessages(in: leadID).map(\.id) == [reply.id])

        // Forwarding opens the target teammate with an attributed quote in its draft.
        let other = model.addAgent()
        model.forwardMessage(reply, from: "Lead", toAgent: other.id)
        #expect(model.selectedAgentID == other.id)
        #expect(model.draft(for: other.id).contains("From Lead:"))
        #expect(model.draft(for: other.id).contains("> Lucía starts Thursday at 11:00."))

        // Toggling pin again unpins cleanly.
        model.togglePinMessage(reply.id)
        #expect(model.pinnedMessages(in: leadID).isEmpty)
    }
}

private enum ScriptedStep: Sendable {
    case text(String)
    case error(String)
    case toolCall(ToolCall)
}

private enum TestFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case let .message(text): text
        }
    }
}

private final class StepScriptedProvider: ChatProvider, @unchecked Sendable {
    private var steps: [ScriptedStep]
    private var index = 0

    init(steps: [ScriptedStep]) { self.steps = steps }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let step: ScriptedStep
        if index < steps.count {
            step = steps[index]
            index += 1
        } else {
            step = .text("ok")
        }
        return AsyncThrowingStream { continuation in
            switch step {
            case let .text(words):
                continuation.yield(.text(words))
                continuation.finish()
            case let .error(message):
                continuation.finish(throwing: TestFailure.message(message))
            case let .toolCall(call):
                continuation.yield(.toolCall(call))
                continuation.finish()
            }
        }
    }
}
