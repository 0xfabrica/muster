import Foundation
@testable import MusterCore
import Testing

@Suite("Link badges and PR tracking")
struct LinkBadgeTests {
    @Test func classifiesGitHubPRsKnownBrandsAndGenericWebsites() throws {
        let pr = try #require(URL(string: "https://github.com/fabrica/site/pull/248"))
        #expect(LinkBadges.classify(pr) == .pullRequest(owner: "fabrica", repo: "site", number: 248))

        let x = try #require(URL(string: "https://x.com/studio_notes/status/42"))
        #expect(LinkBadges.classify(x) == .website(host: "x.com", brand: "x"))

        let vercel = try #require(URL(string: "https://preview-123.vercel.app/compare"))
        #expect(LinkBadges.classify(vercel) == .website(host: "preview-123.vercel.app", brand: "vercel"))

        let stripe = try #require(URL(string: "https://docs.stripe.com/tax"))
        #expect(LinkBadges.classify(stripe) == .website(host: "docs.stripe.com", brand: "stripe"))

        let custom = try #require(URL(string: "https://www.example.org/demo"))
        #expect(LinkBadges.classify(custom) == .website(host: "example.org", brand: nil))

        for ignored in ["muster://teammate/123", "file:///tmp/notes.md", "mailto:hi@example.com", "http://localhost:3000/test"] {
            let url = try #require(URL(string: ignored))
            #expect(LinkBadges.classify(url) == nil)
        }
    }

    @Test func extractsAndDeduplicatesPRLinksFromMarkdownAndBareURLs() {
        let text = """
        Open: [SEO fixes](https://github.com/fabrica/site/pull/247) and [PR #248](https://github.com/fabrica/site/pull/248).
        Duplicate bare link: https://github.com/fabrica/site/pull/247 and new bare https://github.com/fabrica/site/pull/249.
        """
        let links = LinkBadges.extractPRLinks(from: text)
        #expect(links.count == 3)
        #expect(links[0].reference.number == 247)
        #expect(links[0].label == "SEO fixes")
        #expect(links[1].reference.number == 248)
        #expect(links[2].reference.number == 249)
        #expect(links[2].label == nil)
    }

    @MainActor
    @Test func pullRequestsInPanelMergeShipCardsAndMentionedLinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = StateStore(fileURL: folder.appendingPathComponent("state.json"))
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)

        let merged = ShipPR(repo: "fabrica/site", number: 238, title: "Touch Stay page", status: .shipped)
        let waiting = ShipPR(repo: "fabrica/site", number: 247, title: "Audit fixes", status: .pending)
        model.append(ChatMessage(role: .assistant, content: "", shipPR: merged), to: agent.id)
        model.append(ChatMessage(role: .assistant, content: "", shipPR: waiting), to: agent.id)
        model.append(
            ChatMessage(
                role: .assistant,
                content: "Also opened [Content PR](https://github.com/fabrica/site/pull/248) after [PR #238](https://github.com/fabrica/site/pull/238)."
            ),
            to: agent.id
        )

        let tracked = model.pullRequests(in: agent.id)
        #expect(tracked.count == 3)
        #expect(model.pullRequestStatus(owner: "fabrica", repo: "site", number: 238, in: agent.id) == .merged)
        #expect(model.pullRequestStatus(owner: "fabrica", repo: "site", number: 247, in: agent.id) == .waiting)
        #expect(model.pullRequestStatus(owner: "fabrica", repo: "site", number: 248, in: agent.id) == .open)
        #expect(tracked.first { $0.number == 248 }?.title == "Content PR")
    }
}

@MainActor
@Suite("New teammate kickoff greeting")
struct NewTeammateKickoffTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func newTeammateGreetsProactivelyAndAsksAChoiceWithoutAFakeUserBubble() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let choiceCall = call(
            "ask_choices",
            #"{"question":"Which channel should we write for first?","options":["X posts and replies","Landing pages","Emails"]}"#
        )
        let provider = ScriptedProvider([
            [.text("Hey! Ready to start writing with you."), choiceCall],
            [.text("Pick one above whenever you are ready.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }

        var writer = model.addAgent()
        writer.name = "Copy Writer"
        model.updateAgent(writer)

        #expect(model.greetNewTeammate(writer.id) == true)
        #expect(model.activeRunIDs[writer.id] != nil)
        await model.waitForReply(writer.id)
        #expect(model.activeRunIDs[writer.id] == nil)
        #expect(!model.isStreaming(writer.id))

        // The kickoff prompt inferred specialty from the name without leaving a fake user message.
        let sentPrompt = try #require(provider.received.first?.turns.last?.content)
        #expect(sentPrompt.contains("Copy Writer"))
        #expect(sentPrompt.contains("ask_choices"))

        let messages = model.messages(for: writer.id)
        #expect(messages.allSatisfy { $0.role == .assistant })
        #expect(messages.contains { $0.content.contains("Ready to start writing") })
        #expect(messages.contains { $0.choice?.question == "Which channel should we write for first?" })
    }

    @Test func kickoffSkipsPlaceholderNameNonEmptyChatAndMissingKey() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "Hi") }

        let placeholder = model.addAgent()
        #expect(model.greetNewTeammate(placeholder.id) == false)

        var named = model.addAgent()
        named.name = "Copy Writer"
        model.updateAgent(named)
        model.append(ChatMessage(role: .user, content: "Already chatting"), to: named.id)
        #expect(model.greetNewTeammate(named.id) == false)

        let unkeyedModel = AppModel.offline(store: store, secrets: MemorySecrets())
        var unkeyed = unkeyedModel.addAgent()
        unkeyed.name = "Copy Writer"
        unkeyedModel.updateAgent(unkeyed)
        #expect(unkeyedModel.greetNewTeammate(unkeyed.id) == false)
    }

    @Test func newTeammateInheritsActiveReadyBrainSelectsChatAndPinsInitialLead() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = MemorySecrets()
        let model = AppModel.offline(store: store, secrets: secrets)
        let lead = try #require(model.agents.first)
        #expect(lead.isPinned == true)

        // Put the active teammate on a second provider that has a saved key.
        let second = try #require(model.providers.first { $0.id != lead.providerID && $0.requiresKey })
        try model.setAPIKey("sk-second", for: second.id)
        var updatedLead = lead
        updatedLead.providerID = second.id
        updatedLead.model = second.defaultModel
        model.updateAgent(updatedLead)

        // Even while viewing a room, creating a new teammate opens its chat directly on the ready brain.
        let room = model.addRoom(name: "Sync", memberIDs: [lead.id])
        model.selectedRoomID = room.id

        var draft = model.draftAgent()
        #expect(draft.providerID == second.id)
        #expect(draft.model == second.defaultModel)
        draft.name = "Copy Writer"

        let created = model.addAgent(draft)
        #expect(model.selectedRoomID == nil)
        #expect(model.selectedAgentID == created.id)
    }
}
