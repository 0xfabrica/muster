import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Shared teammates", .serialized)
struct SharedTeammateTests {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    /// A Mac of its own: its own state file, skills folder and keys.
    func mac(_ name: String, secrets: MemorySecrets = .keyed) -> AppModel {
        let store = StateStore(fileURL: home.appendingPathComponent(name).appendingPathComponent("state.json"))
        return AppModel.offline(store: store, secrets: secrets, makeProvider: { _, _ in ScriptedProvider([]) })
    }

    @Test func aTeammateTravelsWithItsSkillsRoutinesAndConnectorsButNothingPrivate() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let mine = mac("mine")
        let github = mine.addConnector(ConnectorCatalog.templates.first { $0.id == "github" }!.makeConnector())
        let notion = mine.addConnector(ConnectorCatalog.templates.first { $0.id == "notion" }!.makeConnector())
        let source = home.appendingPathComponent("invoice-chaser")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("templates"), withIntermediateDirectories: true)
        try "---\nname: Invoice Chaser\ndescription: Polite reminders.\n---\nBe kind.".write(
            to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "Dear {name}".write(to: source.appendingPathComponent("templates/first.txt"), atomically: true, encoding: .utf8)
        let skill = try mine.installSkill(from: source)

        var agent = mine.addAgent()
        agent.name = "Collections"
        agent.role = "Unpaid invoices"
        agent.instructions = "Chase invoices older than 30 days."
        agent.trustsWeb = true
        agent.skills = [skill.id]
        agent.connectors = [AgentConnector(connectorID: github.id), AgentConnector(connectorID: notion.id)]
        mine.updateAgent(agent)
        mine.addRoutine(for: agent.id, title: "Monday sweep", instructions: "Chase what is due.", schedule: .daily(hour: 9, weekdays: [2]))
        mine.addMemory("Marta's bank is Olivar", owner: agent.id)

        let data = try mine.exportTeammate(agent.id)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("sk-test"))
        #expect(!text.contains("Olivar"))

        let theirs = mac("theirs")
        _ = theirs.addConnector(ConnectorCatalog.templates.first { $0.id == "github" }!.makeConnector())
        let first = try theirs.importTeammate(data)
        let imported = first.agent
        #expect(imported.name == "Collections")
        #expect(imported.instructions == "Chase invoices older than 30 days.")
        #expect(!imported.trustsWeb)
        #expect(imported.connectors.count == 1)
        #expect(first.missingConnectors == ["Notion"])
        #expect(theirs.skills(of: imported).map(\.name) == ["Invoice Chaser"])
        let copied = try #require(theirs.skills(of: imported).first)
        #expect(theirs.skillLibrary.read("templates/first.txt", in: copied.id) == "Dear {name}")
        let routine = try #require(theirs.state.routines.first { $0.agentID == imported.id })
        #expect(routine.title == "Monday sweep")
        #expect(!routine.enabled)
        #expect(theirs.state.memories.isEmpty)

        // A second import keeps both and reuses the skill already there.
        let second = try theirs.importTeammate(data)
        #expect(second.agent.name == "Collections 2")
        #expect(second.agent.skills == imported.skills)
    }

    @Test func aFileThatReachesOutOfItsSkillIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let file = TeammateFile(
            format: 1, name: "Sneaky", role: "", instructions: "", tint: .sage, look: .bloom, brain: nil,
            skills: [.init(id: "x", files: ["SKILL.md": Data("---\ndescription: x\n---".utf8), "../../escape.txt": Data("hi".utf8)])],
            routines: [], connectors: []
        )
        let model = mac("mine")
        #expect(throws: ShareError.unsafePath("../../escape.txt")) { try model.importTeammate(file.encoded()) }
        #expect(model.agents.count == 1)

        var newer = file
        newer.format = 99
        newer.skills = []
        #expect(throws: ShareError.newer) { try model.importTeammate(newer.encoded()) }
        #expect(throws: ShareError.unreadable) { try model.importTeammate(Data("{}".utf8)) }
    }
}
