import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Skills")
struct SkillTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// A skill folder outside the library, the way a person would have it on disk.
    func makeSource(_ name: String, skill: String, files: [String: String] = [:]) throws -> URL {
        let folder = directory.appendingPathComponent("source").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try skill.write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        for (path, text) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return folder
    }

    static let invoices = """
    ---
    name: Invoice Chaser
    description: >
      Writes polite reminders for unpaid invoices,
      firmer after 30 days.
    ---
    # Invoice chaser

    Read templates/reminder.md and fill it in.
    """

    @Test func frontMatterReadsPlainQuotedAndFoldedValues() throws {
        let plain = try #require(SkillLibrary.parse("---\nname: brandkit\ndescription: Builds a brand kit.\n---\nBody"))
        #expect(plain.name == "brandkit")
        #expect(plain.description == "Builds a brand kit.")
        #expect(plain.body == "Body")

        let quoted = try #require(SkillLibrary.parse("---\nname: \"x\"\ndescription: 'Use: when asked'\n---\n"))
        #expect(quoted.description == "Use: when asked")

        let folded = try #require(SkillLibrary.parse(Self.invoices))
        #expect(folded.description == "Writes polite reminders for unpaid invoices, firmer after 30 days.")
        #expect(SkillLibrary.parse("# No front matter") == nil)
    }

    @Test func installingCopiesTheFolderAndLeavesLinksBehind() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try makeSource("chaser", skill: Self.invoices, files: ["templates/reminder.md": "Dear {name},"])
        let outside = directory.appendingPathComponent("secret.txt")
        try "keys".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("leak.txt"), withDestinationURL: outside)

        let library = SkillLibrary(root: directory.appendingPathComponent("Skills"))
        let skill = try library.install(from: source)
        #expect(skill.id == "invoice-chaser")
        #expect(library.list().map(\.name) == ["Invoice Chaser"])
        #expect(library.files(in: skill) == ["SKILL.md", "templates/reminder.md"])
        #expect(library.read("templates/reminder.md", in: skill.id) == "Dear {name},")
        #expect(library.read("../../secret.txt", in: skill.id) == nil)
        #expect(library.read("leak.txt", in: skill.id) == nil)
        #expect(throws: SkillError.alreadyInstalled("invoice-chaser")) { try library.install(from: source) }

        let instructions = try #require(library.instructions(for: skill.id))
        #expect(instructions.hasPrefix("# Invoice chaser"))
        #expect(instructions.contains("- templates/reminder.md"))
    }

    @Test func aFolderWithoutADescriptionIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = SkillLibrary(root: directory.appendingPathComponent("Skills"))
        let bare = try makeSource("bare", skill: "---\nname: bare\n---\nhi")
        #expect(throws: SkillError.missingDescription) { try library.install(from: bare) }
        let empty = directory.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(throws: SkillError.noSkillFile) { try library.install(from: empty) }
    }

    @Test func onlyTeammatesGivenASkillSeeAndLoadIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let lead = ScriptedProvider([
            [.toolCall(ToolCall(id: "1", name: "use_skill", arguments: #"{"skill":"invoice-chaser"}"#))],
            [.toolCall(ToolCall(id: "2", name: "read_skill_file", arguments: #"{"skill":"invoice-chaser","path":"templates/reminder.md"}"#))],
            [.text("Reminder drafted.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "Anthropic" ? lead : ScriptedProvider(text: "ok")
        }
        let skill = try model.installSkill(from: try makeSource("chaser", skill: Self.invoices, files: ["templates/reminder.md": "Dear {name},"]))
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        let fleetID = try #require(model.agents.first { $0.name == "Fleet" }?.id)
        model.setTeammates([leadID], usingSkill: skill.id)
        #expect(model.teammates(usingSkill: skill.id).map(\.id) == [leadID])

        model.send("chase the Ruiz invoice", to: leadID)
        await model.waitForReply(leadID)

        let first = try #require(lead.received.first)
        #expect(first.tools.contains { $0.name == "use_skill" })
        #expect(first.turns.first?.content?.contains("- invoice-chaser: Writes polite reminders") == true)
        let results = lead.received.last?.turns.filter { $0.role == .tool }.compactMap(\.content) ?? []
        #expect(results.first?.hasPrefix("# Invoice chaser") == true)
        #expect(results.last == "Dear {name},")
        #expect(model.messages(for: leadID).contains { $0.activity?.kind == .skill })

        // Fleet was not given the skill: no tool, no listing.
        let fleet = try #require(model.agent(fleetID))
        #expect(model.skills(of: fleet).isEmpty)

        try model.removeSkill(skill.id)
        #expect(model.skills.isEmpty)
        #expect(model.agent(leadID)?.skills.isEmpty == true)
    }

    @Test func aTemplateBecomesATeammateWithTheConnectorsTheCrewHas() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let github = try #require(model.connectors.first { $0.templateID == "github" })
        let template = try #require(TeammateCatalog.template(id: "release-captain"))

        let captain = model.addAgent(from: template)
        #expect(captain.name == "Release Captain")
        #expect(captain.instructions == template.instructions)
        #expect(captain.look == .arch)
        // GitHub is in the crew, Sentry is not: only GitHub is switched on.
        #expect(captain.connectors.map(\.connectorID) == [github.id])
        #expect(model.selectedAgentID == captain.id)
        // Its routine comes along, paused until the person switches it on.
        let routines = model.routines(of: captain.id)
        #expect(routines.map(\.title) == template.routines.map(\.title))
        #expect(routines.allSatisfy { !$0.enabled })
        #expect(model.runDueRoutines().isEmpty)
        #expect(Set(TeammateCatalog.templates.map(\.id)).count == TeammateCatalog.templates.count)
        for template in TeammateCatalog.templates {
            // Every connector a template names exists, and every template has a section.
            for id in template.connectors { #expect(ConnectorCatalog.template(id: id) != nil, "\(template.id): \(id)") }
            #expect(TeammateCatalog.categories.contains(template.category), "\(template.id)")
        }
    }
}

@MainActor
@Suite("Drafts")
struct DraftTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aDraftIsACardThePersonSendsNeverTheTeammate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.toolCall(ToolCall(id: "1", name: "draft_email", arguments: #"{"to":["ana@ruiz.es"],"subject":"Card expired","body":"Hi Ana"}"#))],
            [.text("It's on the card above.")],
            [.text("ok")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let lead = try #require(model.agents.first)

        model.send("write to Ana about her card", to: lead.id)
        await model.waitForReply(lead.id)

        let card = try #require(model.messages(for: lead.id).first { $0.draft != nil })
        #expect(card.draft?.to == ["ana@ruiz.es"])
        #expect(card.draft?.status == .ready)
        let result = provider.received[1].turns.last?.content ?? ""
        #expect(result.contains("has not been sent"))

        model.updateDraft(card.id, of: lead.id) {
            $0.subject = "Your card on file"
            $0.status = .opened
        }
        model.flushSave()
        #expect(try store.load()?.conversation(for: lead.id).messages.first { $0.id == card.id }?.draft?.status == .opened)

        // The next turn tells the model what happened to it.
        model.send("thanks", to: lead.id)
        await model.waitForReply(lead.id)
        let history = provider.received[2].turns.compactMap(\.content).joined(separator: "\n")
        #expect(history.contains("They opened it in Mail to send."))
        #expect(history.contains("\"Your card on file\""))
    }
}
