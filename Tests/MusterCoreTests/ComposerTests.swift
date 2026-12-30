import Foundation
@testable import MusterCore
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

extension ComposerTests {
    @Test func pendingFilesStayInTheirConversationAndReportPartialImports() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try crew()
        let lead = try #require(ids["Lead"])
        let rentals = try #require(ids["Rentals"])
        let report = directory.appendingPathComponent("report.csv")
        try "date,total".write(to: report, atomically: true, encoding: .utf8)
        let missing = directory.appendingPathComponent("missing.txt")
        let failures = model.attachFiles([missing, report, directory], in: .chat(lead))
        #expect(failures == ["missing.txt", directory.lastPathComponent])
        #expect(model[composer: .chat(lead)].failedFiles == failures)
        #expect(model.draftPreview(for: lead) == "report.csv")
        let room = model.addRoom(memberIDs: [rentals, lead])
        #expect(model[composer: .room(room.id)].chips.isEmpty)
        #expect(model.attachFiles([report], in: .room(room.id)).isEmpty)
        #expect(model[composer: .room(room.id)].references(in: "") == [.file(agentID: rentals, path: "Attachments/report.csv")])
        model.selectedAgentID = lead
        #expect(model[composer: .chat(lead)].references(in: "") == [.file(agentID: lead, path: "Attachments/report.csv")])
        #expect(model[composer: .chat(rentals)].chips.isEmpty)
        model[composer: .chat(lead)] = ComposerSelection()
        #expect(model.draftPreview(for: lead) == nil)
        #expect(model.draftPreview(for: room.id) == "report.csv")
        model.deleteRoom(room.id)
        #expect(model[composer: .room(room.id)].chips.isEmpty)
    }

    @Test func inlineReferencesDeduplicateAgainstChipsAndRespectRemovedWords() {
        var selection = ComposerSelection()
        let skill = Suggestion(reference: .skill("voice"), title: "Voice", detail: "", insert: "/voice")
        let file = Suggestion(reference: .file(agentID: UUID(), path: "notes.txt"), title: "Notes", detail: "", insert: "@notes.txt")
        selection.chips = [skill]
        selection.picked = [file, skill]
        #expect(selection.references(in: "/voice @notes.txt") == [skill.reference, file.reference])
        #expect(selection.references(in: "Something else") == [skill.reference])
    }
}

extension ComposerTests {
    @Test func skillSearchRanksNamesAndNeverCrowdsOutCommands() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try crew()
        let lead = try #require(ids["Lead"])
        for n in 1...14 {
            _ = try model.installSkill(SkillTemplate(id: "helper-\(n)", name: "Helper \(n)",
                summary: "Review copy and invoices.", category: "Writing", symbol: "pencil", body: "Polish the text."))
        }
        let place = ComposerPlace.chat(lead)
        model.append(ChatMessage(role: .user, content: "Hello"), to: lead)
        let all = model.suggestions(for: "/", in: place)
        #expect(all.count > AppModel.suggestionLimit)
        #expect(all.contains { $0.reference == .skill("helper-14") })
        #expect(all.contains { $0.reference == .slashCommand(.copy) })
        #expect(model.suggestions(for: "/copy", in: place).first?.reference == .slashCommand(.copy))
        #expect(model.suggestions(for: "my existing message /copy", in: place).allSatisfy {
            if case .skill = $0.reference { true } else { false }
        })
        let list = model.composerItems(.skills, in: place)
        #expect(Suggestion.matching(list, query: "Hélper_14").first?.reference == .skill("helper-14"))
        #expect(Suggestion.matching(list, query: "/helper-14").count == 1)
        #expect(Suggestion.matching(list, query: "invoices").count == 14)
        #expect(model.composerItems(.apps, in: .room(UUID())).isEmpty)
    }

    @Test func slashAndLibraryShareOneRemovableSkillAndKeepDraft() {
        let skill = Suggestion(reference: .skill("copy"), title: "Copy", detail: "Write", insert: "/copy")
        var state = ComposerSelection()
        state.includeSkill(skill)
        let draft = state.addSkill(skill, replacingTokenIn: "Polish this\n/cop")
        #expect(draft == "Polish this\n")
        #expect(state.chips == [skill])
        #expect(state.references(in: draft) == [.skill("copy")])
        state.chips = []
        #expect(state.references(in: draft).isEmpty)
        #expect(state.addSkill(skill, replacingTokenIn: "no slash") == "no slash")
        #expect(state.chips.isEmpty)
    }
}
