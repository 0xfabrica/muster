import Foundation
import MusterCore
import Testing

@Suite("Reactions, replies and folded steps")
struct ReactionTests {
    @Test func onlyASingleEmojiCounts() {
        #expect(Reaction.isEmoji("👍"))
        #expect(Reaction.isEmoji("❤️"))
        #expect(!Reaction.isEmoji("1"))
        #expect(!Reaction.isEmoji("ok"))
        #expect(!Reaction.isEmoji("👍👍"))
    }

    @Test func aSecondClickTakesTheReactionBack() {
        var message = ChatMessage(role: .assistant, content: "Done.")
        message.toggleReaction("👍")
        message.toggleReaction("🎉")
        #expect(message.reactionEmoji == ["👍", "🎉"])
        message.toggleReaction("👍")
        #expect(message.reactionEmoji == ["🎉"])
        message.toggleReaction("🎉")
        #expect(message.reactions == nil)
    }

    @Test func theTeammateReadsTheReactionAndTheQuote() {
        var reply = ChatMessage(role: .assistant, content: "Booked.")
        reply.toggleReaction("🙏")
        let answer = ChatMessage(
            role: .user, content: "and the deposit?",
            replyTo: Quote(messageID: reply.id, author: "Chief", text: "Booked.")
        )
        let turns = Conversation(agentID: UUID(), messages: [reply, answer]).turns(instructions: "")
        #expect(turns[0].content == "Booked.\n\n[The person reacted 🙏 to this]")
        #expect(turns[1].content == "[Replying to this earlier message: \"Booked.\"]\nand the deposit?")
    }

    @Test func aQuoteReadsAsPlainWords() {
        let quote = Quote(messageID: UUID(), author: "Lead", text: "The crew is set:\n\n- **Rentals** has 3\n## Left\n`a` b")
        #expect(quote.text == "The crew is set: Rentals has 3 Left a b")
    }

    @Test func threeQuietStepsInARowFold() {
        func step(_ kind: Activity.Kind, _ subject: String = "x", status: Activity.Status = .done) -> ChatMessage {
            ChatMessage(role: .assistant, content: "", activity: Activity(kind: kind, subject: subject, status: status))
        }
        let messages = [
            step(.list), step(.read), step(.git), step(.read),
            ChatMessage(role: .assistant, content: "Here it is."),
            step(.read), step(.read),
            step(.edit),
        ]
        let rows = TimelineRow.rows(messages)
        #expect(rows.count == 5)
        guard case let .steps(folded) = rows[0] else { Issue.record("expected a fold"); return }
        #expect(folded.count == 4)
        if case .steps = rows[2] { Issue.record("two steps stay as lines") }

        let failed = TimelineRow.rows([step(.read), step(.read, status: .failed), step(.read)])
        #expect(failed.count == 3)
    }

    @Test func commandsThatRanFoldButOnesThatNeedThePersonDoNot() {
        func command(_ status: Activity.Status, job: String? = nil) -> ChatMessage {
            ChatMessage(role: .assistant, content: "", activity: Activity(kind: .command, subject: "ls", status: status, jobID: job))
        }
        let ran = TimelineRow.rows([command(.done), command(.done), command(.done), command(.running)])
        #expect(ran.count == 1)
        guard case let .steps(folded) = ran[0] else { Issue.record("expected a fold"); return }
        #expect(Activity.summary(of: folded.compactMap(\.activity)) == "Ran 4 commands")

        // A command asking for a yes, one that failed, and a background job each stand alone.
        for odd in [command(.waiting), command(.failed), command(.running, job: "1")] {
            let rows = TimelineRow.rows([command(.done), command(.done), odd, command(.done)])
            #expect(rows.count == 4)
        }
    }

    @Test func aCommandThePersonAllowedStaysALineUntilTheTurnEnds() {
        func command(asked: Bool = false) -> ChatMessage {
            var activity = Activity(kind: .command, subject: "ls", status: .done)
            activity.asked = asked ? true : nil
            return ChatMessage(role: .assistant, content: "", activity: activity)
        }
        let earlier = [ChatMessage(role: .user, content: "look"), command(asked: true), command(), command()]
        let now = [ChatMessage(role: .user, content: "more"), command(), command(), command(asked: true), command()]

        // Mid-turn: the earlier turn folds whole, this one keeps the allowed command out.
        let live = TimelineRow.rows(earlier + now, live: true)
        #expect(live.count == 7)
        guard case let .steps(before) = live[1] else { Issue.record("expected the earlier fold"); return }
        #expect(before.count == 3)
        if case .steps = live[3] { Issue.record("two steps stay as lines") }

        // Once it ends, it folds with the rest.
        let done = TimelineRow.rows(earlier + now)
        #expect(done.count == 4)
        guard case let .steps(after) = done[3] else { Issue.record("expected a fold"); return }
        #expect(after.count == 4)
    }

    @Test func aCommandsLineLeavesOutTheCdIntoItsOwnFolder() {
        let root = URL(fileURLWithPath: "/Users/me/site")
        #expect(Activity.command("cd /Users/me/site && grep -rn hero src", shownIn: root) == "grep -rn hero src")
        #expect(Activity.command("cd '/Users/me/site/'; ls", shownIn: root) == "ls")
        #expect(Activity.command("cd /Users/me/other && ls", shownIn: root) == "cd /Users/me/other && ls")
        #expect(Activity.command("cd /Users/me/site", shownIn: root) == "cd /Users/me/site")
        #expect(Activity.command("npm test", shownIn: root) == "npm test")
    }

    @Test func theFoldSaysWhatHappened() {
        let activities: [Activity] = [
            .init(kind: .list, subject: "", status: .done),
            .init(kind: .git, subject: "status", status: .done),
            .init(kind: .read, subject: "a", status: .done),
            .init(kind: .read, subject: "b", status: .done),
            .init(kind: .git, subject: "log", status: .done),
            .init(kind: .list, subject: "src", status: .done),
        ]
        #expect(Activity.summary(of: activities) == "Looked in 2 folders, checked git twice and read 2 files")
        #expect(Activity.summary(of: [.init(kind: .search, subject: "x", status: .done)]) == "Searched once")
    }
}

@MainActor
@Suite("Reactions in the harness", .serialized)
struct ReactionHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aTeammateReactsToThePersonAndAReplyKeepsItsQuote() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.text("The marina house fits all 40.")],
            [call("react", #"{"emoji":"👍"}"#)],
            [.text("Booking it.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)
        model.send("which venue?", to: agent.id)
        await model.waitForReply(agent.id)
        let suggestion = try #require(model.messages(for: agent.id).last)

        model.react("❤️", to: suggestion.id)
        model.send("book it", to: agent.id, replyingTo: suggestion.id)
        await model.waitForReply(agent.id)

        let messages = model.messages(for: agent.id)
        let asked = try #require(messages.first { $0.content == "book it" })
        #expect(asked.replyTo?.author == agent.name)
        #expect(asked.replyTo?.text == "The marina house fits all 40.")
        #expect(asked.reactions == [Reaction(emoji: "👍", author: agent.id)])
        #expect(messages.first { $0.id == suggestion.id }?.reactionEmoji == ["❤️"])
        #expect(!messages.contains { $0.activity != nil })
    }
}

@MainActor
@Suite("Unread", .serialized)
struct UnreadTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func repliesCountUntilTheChatIsOpened() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("Done.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)
        model.markRead(agent.id)
        model.selectedAgentID = nil
        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(model.unreadCount(agent.id) == 1)

        model.selectedAgentID = agent.id
        #expect(model.unreadCount(agent.id) == 0)
        model.markRead(agent.id)
        model.selectedAgentID = nil
        #expect(model.unreadCount(agent.id) == 0)
    }

    @Test func theNewLineGoesAboveTheFirstReplySinceTheChatWasOpen() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("Done.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)
        model.markRead(agent.id)
        model.send("go", to: agent.id)
        await model.waitForReply(agent.id)

        let reply = try #require(model.messages(for: agent.id).last { $0.role == .assistant })
        #expect(model.firstUnread(in: agent.id) == reply.id)
        model.markRead(agent.id)
        #expect(model.firstUnread(in: agent.id) == nil)
    }
}

@Test func desktopActivityFoldsOnlySuccessfulStepsWithinOneApp() {
    func step(_ kind: Activity.Kind, _ status: Activity.Status = .done, app: String = "Browser") -> ChatMessage {
        ChatMessage(role: .assistant, content: "", createdAt: .now, activity: Activity(
            kind: kind, subject: "Click link “Stays https://example.org?q=tracking”", status: status, app: app))
    }
    let run = [step(.lookAt), step(.operate), step(.lookAt)]
    #expect(TimelineRow.rows(run).count == 1)
    #expect(run[1].activity?.desktopHistoryLabel == "Click link “Stays”")
    for barrier in [step(.operate, .failed), step(.operate, .denied), step(.operate, .waiting),
                    step(.lookAt, .running), step(.operate, app: "Other"), step(.read)] {
        let rows = TimelineRow.rows(run + [barrier] + run)
        #expect(rows.count == 3)
        #expect(rows[1].id == barrier.id)
    }
    var consent = step(.lookAt)
    consent.activity?.desktopConsent = DesktopConsentDetail(purpose: .sendCaptureToProvider, appName: "Browser",
        scopeSummary: "Capture", durationSummary: "Once")
    #expect(consent.activity?.folds == false)
    #expect(consent.activity?.desktopHistoryApp == nil)
}
