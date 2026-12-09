import Foundation
import Testing
@testable import MusterCore

@Suite("Decision cards, Ship PR, and scroll place")
@MainActor
struct DecisionAndShipPRTests {
    private enum Step: Sendable {
        case text(String)
        case tool(ToolCall)
    }

    private final class Provider: ChatProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var steps: [Step]

        init(_ steps: [Step]) { self.steps = steps }

        func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
            let next: Step? = lock.withLock { steps.isEmpty ? nil : steps.removeFirst() }
            return AsyncThrowingStream { continuation in
                switch next {
                case let .text(words):
                    continuation.yield(.text(words))
                case let .tool(call):
                    continuation.yield(.toolCall(call))
                case nil:
                    continuation.yield(.text("OK"))
                }
                continuation.finish()
            }
        }
    }

    private func makeModel(
        _ responses: [Step] = [],
        clock: @escaping @Sendable () -> Date = { .now },
        prStatus: @escaping GitHubPR.StatusFetching = { _ in .open },
        name: String = "decision-flow"
    ) throws -> (AppModel, UUID, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("muster-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let provider = Provider(responses)
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            clock: clock,
            fetchGitHubPRStatus: prStatus
        )
        model.offersEveryTool = true
        let lead = try #require(model.agents.first)
        return (model, lead.id, dir)
    }

    // MARK: - Choice upgrades

    @Test func choiceLegacyJSONDecodesWithDefaults() throws {
        let legacy = #"{"question":"Pick one","options":["A","B"],"multiple":false}"#
        let decoded = try JSONDecoder().decode(Choice.self, from: Data(legacy.utf8))
        #expect(decoded.question == "Pick one")
        #expect(decoded.allowOther == false)
        #expect(decoded.isSettled == false)
        #expect(decoded.status == nil)
        #expect(decoded.images == nil)
    }

    @Test func choiceOtherCustomAnswerSettlesAndSendsReply() async throws {
        let (model, leadID, dir) = try makeModel([.text("Got it, using Tuesday.")])
        defer { try? FileManager.default.removeItem(at: dir) }

        let card = ChatMessage(role: .assistant, content: "", choice: Choice(
            id: "launch-day",
            question: "When should we launch?",
            options: ["Monday", "Wednesday"],
            allowOther: true
        ))
        model.state.updateConversation(for: leadID) { $0.messages.append(card) }
        #expect(model.attentionItems.contains { $0.id == card.id && $0.kind == .choice })

        model.answerChoiceCustom(card.id, of: leadID, text: "Tuesday morning")
        await model.waitForReply(leadID)

        let updated = try #require(model.message(card.id, in: leadID)?.choice)
        #expect(updated.isSettled)
        #expect(updated.status == .answered)
        #expect(updated.customAnswer == "Tuesday morning")
        #expect(updated.resolvedLabel == "Tuesday morning")
        #expect(!model.attentionItems.contains { $0.id == card.id })
        #expect(model.messages(for: leadID).contains { $0.role == .user && $0.content == "launch-day: Tuesday morning" })
    }

    @Test func typedMessageAutoSettlesSingleOpenChoice() async throws {
        let (model, leadID, dir) = try makeModel([.text("Sounds good.")])
        defer { try? FileManager.default.removeItem(at: dir) }

        let card = ChatMessage(role: .assistant, content: "", choice: Choice(
            question: "Which region?",
            options: ["US", "EU"]
        ))
        model.state.updateConversation(for: leadID) { $0.messages.append(card) }

        model.send("EU", to: leadID)
        await model.waitForReply(leadID)

        let updated = try #require(model.message(card.id, in: leadID)?.choice)
        #expect(updated.isSettled)
        #expect(updated.picked == [1])
        #expect(updated.status == .answered)
    }

    @Test func choicePicturesStayInsideTheTeammatesFolder() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("muster-pictures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("workspace")
        let outside = base.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("shots"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        for url in [root.appendingPathComponent("shots/a.png"), outside.appendingPathComponent("b.png"), root.appendingPathComponent("notes.txt")] {
            try Data([0x89]).write(to: url)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.png"), withDestinationURL: outside.appendingPathComponent("b.png"))

        let inside = try #require(MediaPreview.resolved(path: "shots/a.png", caption: " First ", in: root))
        #expect(inside.path.hasPrefix("/") && inside.path.hasSuffix("shots/a.png"))
        #expect(inside.caption == "First")
        #expect(MediaPreview.resolved(path: inside.path, caption: nil, in: root) != nil)
        #expect(MediaPreview.resolved(path: outside.appendingPathComponent("b.png").path, caption: nil, in: root) == nil)
        #expect(MediaPreview.resolved(path: "../elsewhere/b.png", caption: nil, in: root) == nil)
        #expect(MediaPreview.resolved(path: "link.png", caption: nil, in: root) == nil)
        #expect(MediaPreview.resolved(path: "notes.txt", caption: nil, in: root) == nil)
        #expect(MediaPreview.resolved(path: "shots/missing.png", caption: nil, in: root) == nil)
    }

    @Test func reAskingSameChoiceIDSupersedesPreviousCard() async throws {
        let (model, leadID, dir) = try makeModel([
            .tool(ToolCall(id: "c1", name: "ask_choices", arguments: #"{"id":"cut","question":"Publish cut?","options":["Yes","No"]}"#)),
            .text("Let me know."),
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        model.send("Ask me", to: leadID)
        await model.waitForReply(leadID)
        let firstCard = try #require(model.messages(for: leadID).first { $0.choice?.id == "cut" })
        #expect(firstCard.choice?.isSettled == false)

        model.supersedeOpenChoices(matchingID: "cut", question: "Publish v2 cut?", in: leadID)
        let superseded = try #require(model.message(firstCard.id, in: leadID)?.choice)
        #expect(superseded.status == .superseded)
        #expect(superseded.isSettled)
        #expect(superseded.resolvedLabel == "Replaced")
    }

    // MARK: - Ship PR cards

    @Test func shipPRToolCreatesCardSupersedesNewHeadAndResolves() async throws {
        let (model, leadID, dir) = try makeModel([
            .tool(ToolCall(id: "s1", name: "request_ship_pr", arguments: #"{"repo":"acme/app","number":244,"title":"Speaker toggle","summary":"Adds seek bar.","sha":"abc1234deadbeef"}"#)),
            .text("Ready to ship #244."),
            .text("Merging now."),
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        model.send("Prepare PR #244", to: leadID)
        await model.waitForReply(leadID)

        let first = try #require(model.messages(for: leadID).first { $0.shipPR != nil })
        #expect(first.shipPR?.slug == "acme/app#244")
        #expect(first.shipPR?.shortSHA == "abc1234")
        #expect(first.shipPR?.isWaiting == true)
        #expect(model.attentionItems.contains { $0.id == first.id && $0.kind == .shipPR })
        #expect(model.pendingApproval(in: leadID)?.messageID == first.id)

        // Superseding with a new head SHA folds the old card with a note.
        model.supersedeOpenShipPR(repo: "acme/app", number: 244, newSHA: "9998887abcdef", in: leadID)
        let oldShip = try #require(model.message(first.id, in: leadID)?.shipPR)
        #expect(oldShip.status == .superseded)
        #expect(oldShip.note == "New head 9998887 below")

        // New pending card approved via keyboard shortcut / resolvePendingApproval.
        let second = ChatMessage(role: .assistant, content: "", shipPR: ShipPR(
            repo: "acme/app", number: 244, title: "Speaker toggle", sha: "9998887"
        ))
        model.state.updateConversation(for: leadID) { $0.messages.append(second) }
        #expect(model.resolvePendingApproval(in: leadID, approve: true))
        await model.waitForReply(leadID)

        let approved = try #require(model.message(second.id, in: leadID)?.shipPR)
        #expect(approved.status == .approved)
        #expect(model.messages(for: leadID).contains { $0.role == .user && $0.content == "ship it on acme/app#244" })
    }

    @Test func shipPRTypedApprovalsAndTopicFeedback() async throws {
        let (model, leadID, dir) = try makeModel([
            .text("Updated."),
            .text("Shipping both."),
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        let pr1 = ChatMessage(role: .assistant, content: "", shipPR: ShipPR(
            repo: "acme/app", number: 101, title: "Model picker layout", summary: "Moves model selector to bottom row."
        ))
        let pr2 = ChatMessage(role: .assistant, content: "", shipPR: ShipPR(
            repo: "acme/app", number: 102, title: "Sidebar unread counter", summary: "Fixes badge overlap."
        ))
        model.state.updateConversation(for: leadID) { $0.messages.append(contentsOf: [pr1, pr2]) }

        // Feedback matching topic words closes only pr1 as changesRequested, leaving pr2 open.
        model.send("The model selector layout should sit further left", to: leadID)
        await model.waitForReply(leadID)
        #expect(model.message(pr1.id, in: leadID)?.shipPR?.status == ShipPR.Status.changesRequested)
        #expect(model.message(pr2.id, in: leadID)?.shipPR?.status == ShipPR.Status.pending)
        // Sibling pr2 remains visible in Waiting for you and keyboard triage even after a user reply.
        #expect(model.attentionItems.contains { $0.id == pr2.id && $0.kind == .shipPR })
        #expect(model.pendingApproval(in: leadID)?.messageID == pr2.id)

        // Bare "ship it" approves the sole remaining pending PR (pr2).
        model.send("ship it", to: leadID)
        await model.waitForReply(leadID)
        #expect(model.message(pr2.id, in: leadID)?.shipPR?.status == ShipPR.Status.approved)
    }

    private func pendingShipPR(_ number: Int, _ title: String = "Change") -> ChatMessage {
        ChatMessage(role: .assistant, content: "", shipPR: ShipPR(repo: "acme/app", number: number, title: title))
    }

    @Test func aTypedNoOrNotYetNeverApprovesANamedPR() async throws {
        let (model, leadID, dir) = try makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cards = (11...16).map { pendingShipPR($0) }
        model.state.updateConversation(for: leadID) { $0.messages.append(contentsOf: cards) }

        let replies = [
            "please don't merge #11 yet",
            "Don\u{2019}t ship #12",           // macOS types the curly apostrophe
            "lgtm, ship #13 after QA",
            "hold #14 until the release",
            "should we merge #15?",
            "ship #16",
        ]
        for reply in replies {
            model.send(reply, to: leadID)
            await model.waitForReply(leadID)
        }

        func status(_ index: Int) -> ShipPR.Status? { model.message(cards[index].id, in: leadID)?.shipPR?.status }
        #expect(status(0) == .changesRequested)
        #expect(status(1) == .denied)
        #expect(status(2) == .changesRequested)
        #expect(status(3) == .changesRequested)
        #expect(status(4) == .changesRequested)
        #expect(status(5) == .approved)
        // What the model reads back for a refusal is never "Approved by the person."
        #expect(model.message(cards[0].id, in: leadID)?.shipPR?.transcript.contains("Approved") == false)
    }

    @Test func onlyAWholeShipAllApprovesEveryCardInReach() async throws {
        let (model, leadID, dir) = try makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A card scrolled far out of "Waiting for you" stays out of reach of a reply without a number.
        let old = pendingShipPR(1, "Old")
        let filler = (0..<ShipPR.typedApprovalWindow).map { ChatMessage(role: .assistant, content: "line \($0)") }
        let recent = [pendingShipPR(2, "Copy"), pendingShipPR(3, "Icons")]
        model.state.updateConversation(for: leadID) { $0.messages.append(contentsOf: [old] + filler + recent) }

        model.send("ship all of the copy changes in one PR instead", to: leadID)
        await model.waitForReply(leadID)
        #expect(recent.allSatisfy { model.message($0.id, in: leadID)?.shipPR?.status != .approved })

        model.send("Ship them all!", to: leadID)
        await model.waitForReply(leadID)
        #expect(recent.allSatisfy { model.message($0.id, in: leadID)?.shipPR?.status == .approved })
        #expect(model.message(old.id, in: leadID)?.shipPR?.status == .pending)
    }

    @Test func aChatAppMessageNeverSettlesACard() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("muster-chatapp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let telegram = FakeTelegram()
        let provider = Provider([.text("Noted.")])
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider },
            telegramFetch: { try await telegram.fetch($0) }
        )
        let agent = try #require(model.agents.first)
        try await model.connectTelegram(token: "123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw", agentID: agent.id, listen: false)
        telegram.message("/start \(model.telegramPairingCode!)", chat: 42)
        try await model.pollTelegram(wait: 0)

        let ship = pendingShipPR(7)
        let choice = ChatMessage(role: .assistant, content: "", choice: Choice(question: "Which region?", options: ["US", "EU"]))
        model.state.updateConversation(for: agent.id) { $0.messages.append(contentsOf: [ship, choice]) }

        telegram.message("lgtm", chat: 42)
        try await model.pollTelegram(wait: 0)
        // "lgtm" reached the teammate as words; the cards still wait for the person in Muster.
        #expect(model.messages(for: agent.id).contains { $0.role == .user && $0.content == "lgtm" })
        #expect(model.message(ship.id, in: agent.id)?.shipPR?.status == .pending)
        #expect(model.message(choice.id, in: agent.id)?.choice?.isSettled == false)
    }

    @Test func aTableRowClickDoesNotAnswerAnOpenChoice() async throws {
        let (model, leadID, dir) = try makeModel([.text("Drafting.")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let table = ChatMessage(role: .assistant, content: "", table: DataTable(
            title: "Open invoices", columns: ["Client"], rows: [["Northwind"]],
            actionLabel: "Draft a reminder", actionKind: "draft"
        ))
        let choice = ChatMessage(role: .assistant, content: "", choice: Choice(question: "Which tone?", options: ["Warm", "Firm"]))
        model.state.updateConversation(for: leadID) { $0.messages.append(contentsOf: [table, choice]) }

        model.actOnRow(0, messageID: table.id, agentID: leadID)
        await model.waitForReply(leadID)
        #expect(model.message(choice.id, in: leadID)?.choice?.isSettled == false)
    }

    @Test func dismissChoiceAndShipPRCloseWithoutSending() throws {
        let (model, leadID, dir) = try makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }

        let choiceCard = ChatMessage(role: .assistant, content: "", choice: Choice(
            question: "Keep old build?", options: ["Yes", "No"]
        ))
        let shipCard = ChatMessage(role: .assistant, content: "", shipPR: ShipPR(
            repo: "acme/app", number: 500, title: "Old draft PR"
        ))
        model.state.updateConversation(for: leadID) { $0.messages.append(contentsOf: [choiceCard, shipCard]) }
        let beforeCount = model.messages(for: leadID).count

        model.dismissChoice(choiceCard.id, of: leadID)
        model.dismissShipPR(shipCard.id, of: leadID)

        #expect(model.message(choiceCard.id, in: leadID)?.choice?.status == Choice.Status.closed)
        #expect(model.message(shipCard.id, in: leadID)?.shipPR?.status == ShipPR.Status.closed)
        #expect(model.messages(for: leadID).count == beforeCount)
        #expect(model.attentionItems.isEmpty)
    }

    @Test func manualRefreshShipPRBypassesThrottle() async throws {
        final class Box: @unchecked Sendable {
            var calls = 0
            var state: GitHubPR.LiveState = .open
        }
        let box = Box()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let (model, leadID, dir) = try makeModel(
            clock: { fixedNow },
            prStatus: { _ in
                box.calls += 1
                return box.state
            }
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let pr = ChatMessage(role: .assistant, content: "", shipPR: ShipPR(
            repo: "acme/app", number: 88, title: "Manual check", status: .approved
        ))
        model.state.updateConversation(for: leadID) { $0.messages.append(pr) }

        await model.refreshShipPRStatuses(in: leadID)
        #expect(box.calls == 1)

        // Manual refresh bypasses the 2-minute window at the exact same timestamp.
        box.state = .merged
        await model.refreshShipPR(pr.id, in: leadID)
        #expect(box.calls == 2)
        #expect(model.message(pr.id, in: leadID)?.shipPR?.status == ShipPR.Status.shipped)
    }

    @Test func shipPRLiveGitHubStatusSyncFoldsToShippedAndThrottles() async throws {
        final class Box: @unchecked Sendable {
            var calls = 0
            var state: GitHubPR.LiveState = .open
            var now = Date(timeIntervalSince1970: 1_700_000_000)
        }
        let box = Box()
        let (model, leadID, dir) = try makeModel(
            clock: { box.now },
            prStatus: { _ in
                box.calls += 1
                return box.state
            }
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let pr = ChatMessage(role: .assistant, content: "", shipPR: ShipPR(
            repo: "acme/app", number: 77, title: "Launch cut", status: .approved
        ))
        model.state.updateConversation(for: leadID) { $0.messages.append(pr) }

        // First refresh checks GitHub (open).
        await model.refreshShipPRStatuses(in: leadID)
        #expect(box.calls == 1)
        #expect(model.message(pr.id, in: leadID)?.shipPR?.status == ShipPR.Status.approved)

        // Within 2 minutes: throttled, no extra network call.
        box.now = box.now.addingTimeInterval(60)
        await model.refreshShipPRStatuses(in: leadID)
        #expect(box.calls == 1)

        // After 2 minutes and merged on GitHub: folds automatically to Shipped.
        box.state = .merged
        box.now = box.now.addingTimeInterval(90)
        await model.refreshShipPRStatuses(in: leadID)
        #expect(box.calls == 2)
        #expect(model.message(pr.id, in: leadID)?.shipPR?.status == ShipPR.Status.shipped)

        // Once Shipped (terminal), never polled again.
        box.now = box.now.addingTimeInterval(600)
        await model.refreshShipPRStatuses(in: leadID)
        #expect(box.calls == 2)
    }

    // MARK: - Scroll place memory

    @Test func scrollPlaceMemoryPersistsPerConversationInSession() throws {
        let (model, leadID, dir) = try makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }

        let anchorID = UUID()
        model.scrollPlaces[leadID] = ChatScrollPlace(topMessageID: anchorID, atBottom: false, shownCount: 80)
        #expect(model.scrollPlaces[leadID]?.topMessageID == anchorID)
        #expect(model.scrollPlaces[leadID]?.atBottom == false)
        #expect(model.scrollPlaces[leadID]?.shownCount == 80)

        model.scrollPlaces[leadID] = .bottom
        #expect(model.scrollPlaces[leadID]?.atBottom == true)
        #expect(model.scrollPlaces[leadID]?.topMessageID == nil)
    }

    // MARK: - Universal model detection

    @Test func providerModelsParsesFiltersAndSortsAcrossFormats() {
        // OpenAI / xAI / Groq / Anthropic format with timestamps and non-chat endpoints filtered out.
        let openAI = Data(#"""
        {"data":[
            {"id":"gpt-4o","created":1715000000},
            {"id":"text-embedding-3-large","created":1720000000},
            {"id":"whisper-1","created":1710000000},
            {"id":"gpt-5.4","created":1770000000},
            {"id":"gpt-image-1","created":1765000000}
        ]}
        """#.utf8)
        #expect(ProviderModels.parseChatModels(from: openAI) == ["gpt-5.4", "gpt-4o"])

        // Gemini OpenAI-compat strips "models/" and drops embeddings/imagen/veo.
        let gemini = Data(#"""
        {"data":[
            {"id":"models/gemini-2.5-pro"},
            {"id":"models/text-embedding-004"},
            {"id":"models/imagen-3.0-generate-002"},
            {"id":"models/gemini-2.5-flash"}
        ]}
        """#.utf8)
        #expect(ProviderModels.parseChatModels(from: gemini) == ["gemini-2.5-pro", "gemini-2.5-flash"])

        // Ollama /api/tags format.
        let ollama = Data(#"{"models":[{"name":"qwen2.5:14b"},{"name":"nomic-embed-text:latest"},{"name":"llama3.3:70b"}]}"#.utf8)
        #expect(ProviderModels.parseChatModels(from: ollama) == ["qwen2.5:14b", "nomic-embed-text:latest", "llama3.3:70b"])
    }

    @Test func codexDetectsModelsFromLocalCacheAndConfig() throws {
        let fakeHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("muster-codex-home-\(UUID().uuidString)", isDirectory: true)
        let codexDir = fakeHome.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        try #"model = "gpt-5.3-codex""#.write(
            to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8
        )
        let cache = #"{"models":[{"slug":"gpt-5.4","visibility":"list"},{"slug":"hidden-exp","visibility":"hide"},{"slug":"gpt-5.3-codex","visibility":"list"}]}"#
        try cache.write(to: codexDir.appendingPathComponent("models_cache.json"), atomically: true, encoding: .utf8)

        let detected = LocalBrain.codexModels(home: fakeHome)
        #expect(detected == ["gpt-5.3-codex", "gpt-5.4"])
    }
}
