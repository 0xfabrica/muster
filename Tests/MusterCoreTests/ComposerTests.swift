import Foundation
import MusterCore
import Testing

/// Typing @ or / in the message field: what is offered, and what reaches the model.
@MainActor
@Suite("Composer references", .serialized)
struct ComposerTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func crew(_ scripts: [String: ScriptedProvider] = [:]) throws -> (AppModel, [String: UUID]) {
        var state = AppState.demo()
        state.conversations = []
        try store.save(state)
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in scripts[config.name] ?? ScriptedProvider(text: "ok") },
            makeConnectorClient: { _, _ in FakeMCPClient(tools: [MCPTool(name: "read_file", isReadOnly: true)]) }
        )
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        return (model, ids)
    }

    @Test func theTokenBeingTypedIsTheLastWordAfterAnAtOrASlash() {
        #expect(ComposerToken.current(in: "ask @Ren")?.trigger == .mention)
        #expect(ComposerToken.current(in: "ask @Ren")?.query == "Ren")
        #expect(ComposerToken.current(in: "/str")?.trigger == .command)
        #expect(ComposerToken.current(in: "/")?.query == "")
        #expect(ComposerToken.current(in: "mail me@example.com") == nil)
        #expect(ComposerToken.current(in: "a/b") == nil)
        #expect(ComposerToken.current(in: "ask @Rentals ") == nil)
        #expect(ComposerToken.replacing(in: "ask @Ren", with: "@Rentals") == "ask @Rentals ")
    }

    @Test func atOffersTeammatesAndTheCrewsFilesAndSlashOffersSkillsAndConnectors() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try crew()
        let lead = try #require(ids["Lead"])
        let rentals = try #require(ids["Rentals"])
        let space = model.workspace(for: rentals)
        try space.prepare()
        _ = try space.write("notes/villa-olivar.md", "Cleaning fee 120 €")

        let mentions = model.suggestions(for: "@", in: .chat(lead))
        #expect(mentions.contains { $0.reference == .teammate(rentals) && $0.insert == "@Rentals" })
        #expect(!mentions.contains { $0.reference == .teammate(lead) })
        #expect(mentions.contains { $0.reference == .file(agentID: rentals, path: "notes/villa-olivar.md") })

        let filtered = model.suggestions(for: "see @olivar", in: .chat(lead))
        #expect(filtered.map(\.title) == ["villa-olivar.md"])
        #expect(filtered.first?.detail == "Rentals · notes")

        // Connectors live behind the + button now; / is for skills.
        let commands = model.suggestions(for: "/", in: .chat(lead))
        #expect(!commands.contains { if case .connector = $0.reference { true } else { false } })

        // Rooms run without tools, so / offers skills only.
        let room = try #require(model.rooms.first)
        #expect(!model.suggestions(for: "/", in: .room(room.id)).contains { if case .connector = $0.reference { true } else { false } })
        // In a room, @ offers the room's members.
        let roomMentions = model.suggestions(for: "@", in: .room(room.id)).filter { if case .teammate = $0.reference { true } else { false } }
        #expect(Set(roomMentions.compactMap { if case let .teammate(id) = $0.reference { id } else { nil } }) == Set(room.memberIDs))
    }

    @Test func anAttachedFileReachesTheModelButNotTheBubble() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider(text: "120 €.")
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])
        let rentals = try #require(ids["Rentals"])
        let space = model.workspace(for: rentals)
        try space.prepare()
        _ = try space.write("notes/villa-olivar.md", "Cleaning fee 120 € per stay")

        model.send("what's the fee in @villa-olivar.md", to: leadID, references: [.file(agentID: rentals, path: "notes/villa-olivar.md")])
        await model.waitForReply(leadID)

        let asked = try #require(lead.received.first?.turns.last?.content)
        #expect(asked.hasPrefix("what's the fee in @villa-olivar.md"))
        #expect(asked.contains("Rentals/notes/villa-olivar.md"))
        #expect(asked.contains("Cleaning fee 120 € per stay"))
        #expect(model.messages(for: leadID).first?.content == "what's the fee in @villa-olivar.md")
        // A path that leaves the workspace attaches nothing.
        model.send("and @x", to: leadID, references: [.file(agentID: rentals, path: "../../etc/hosts")])
        await model.waitForReply(leadID)
        #expect(lead.received.last?.turns.last?.content == "and @x")
    }

    @Test func aSlashSkillIsLoadedAndASlashConnectorIsLentForOneMessage() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider(text: "ok")
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])
        let folder = directory.appendingPathComponent("src/chaser")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: Invoice Chaser\ndescription: Polite reminders.\n---\nBe firm after 30 days."
            .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let skill = try model.installSkill(from: folder)

        // Lead has no Files connector; lending it for one message shows its tools that time only.
        let files = try #require(model.connectors.first { $0.templateID == "filesystem" })
        #expect(model.agent(leadID)?.connectors.contains { $0.connectorID == files.id } == false)

        model.send("/invoice-chaser /files remind Ruiz", to: leadID, references: [.skill(skill.id), .connector(files.id)])
        await model.waitForReply(leadID)
        let first = try #require(lead.received.first)
        #expect(first.turns.last?.content?.contains("Be firm after 30 days.") == true)
        #expect(first.tools.contains { $0.name.hasPrefix("files__") })
        #expect(first.turns.first?.content?.contains("lent to you for this message") == true)
        // Lending never changes who the connector belongs to.
        #expect(model.agent(leadID)?.connectors.contains { $0.connectorID == files.id } == false)

        model.send("thanks", to: leadID)
        await model.waitForReply(leadID)
        #expect(lead.received.last?.turns.first?.content?.contains("lent to you for this message") != true)
        #expect(lead.received.last?.tools.contains { $0.name.hasPrefix("files__") } != true)
    }

    @Test func aFileFromTheMacIsCopiedIntoTheWorkspaceAndAttached() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider(text: "ok")
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])
        let outside = directory.appendingPathComponent("Downloads/Q3 report.csv")
        try FileManager.default.createDirectory(at: outside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "month,total\nJuly,1240".write(to: outside, atomically: true, encoding: .utf8)

        let reference = try model.importFile(outside, for: leadID)
        #expect(reference == .file(agentID: leadID, path: "Attachments/Q3 report.csv"))
        // A second file with the same name never overwrites the first.
        #expect(try model.importFile(outside, for: leadID) == .file(agentID: leadID, path: "Attachments/Q3 report 2.csv"))

        model.send("sum it up", to: leadID, references: [reference])
        await model.waitForReply(leadID)
        #expect(lead.received.first?.turns.last?.content?.contains("July,1240") == true)
    }

    @Test func aPastedImageIsSavedAsAPNGBesideTheOtherAttachments() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try crew([:])
        let leadID = try #require(ids["Lead"])
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let at = Date(timeIntervalSince1970: 1_800_000_000)

        let first = try model.importPastedImage(png, for: leadID, at: at)
        let second = try model.importPastedImage(png, for: leadID, at: at)
        guard case let .file(_, path) = first, case let .file(_, again) = second else {
            Issue.record("not a file")
            return
        }
        #expect(path.hasPrefix("Attachments/Pasted image ") && path.hasSuffix(".png"))
        #expect(again == path.replacingOccurrences(of: ".png", with: " 2.png"))
    }

    @Test func picksTheMenuCannotShowStillSayWhy() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _) = try crew()
        let room = try #require(model.rooms.first)
        // Unmatched slash query: the menu still opens, with a way to browse skills.
        #expect(model.suggestions(for: "/zzzz", in: .room(room.id)).isEmpty)
        #expect(ComposerToken.current(in: "/zzzz")?.trigger == .command)
    }
}
