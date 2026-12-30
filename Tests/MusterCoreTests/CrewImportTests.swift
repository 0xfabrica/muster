import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Bring your crew")
struct CrewImportTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func model() throws -> AppModel {
        try store.save(AppState.demo())
        return AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
    }

    @Test func aMarkdownAgentBecomesATeammate() throws {
        let text = """
        ---
        name: code-reviewer
        description: "Reviews changes for bugs. Use after every edit."
        model: sonnet
        tools: Read, Grep
        ---

        You review diffs. Point at the line and say why.
        """
        let teammate = try #require(CrewSource.markdownAgent(text, index: 0))
        #expect(teammate.name == "Code Reviewer")
        #expect(teammate.role == "Reviews changes for bugs")
        #expect(teammate.instructions == "You review diffs. Point at the line and say why.")
        #expect(teammate.brain == nil)
        // No block at the top, or no name in it: not an agent.
        #expect(CrewSource.markdownAgent("# Notes\nJust text.", index: 0) == nil)
        #expect(CrewSource.markdownAgent("---\ndescription: x\n---\nbody", index: 0) == nil)
    }

    @Test func aFileOfAnotherKindIsTurnedAway() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let film = directory.appendingPathComponent("holiday.mov")
        try Data("not a teammate".utf8).write(to: film)
        #expect(throws: CrewSource.Problem.nothingFound) { try CrewSource.read(film) }
    }

    @Test func aProjectsAgentFolderIsPreviewedBeforeAnythingChanges() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try model()
        let project = directory.appendingPathComponent("project")
        let agents = project.appendingPathComponent(".claude/agents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try "---\nname: Lead\ndescription: Another lead.\n---\nLead things.".write(to: agents.appendingPathComponent("lead.md"), atomically: true, encoding: .utf8)
        try "---\nname: tester\ndescription: Writes tests.\n---\nTest first.".write(to: agents.appendingPathComponent("tester.md"), atomically: true, encoding: .utf8)
        try "Not an agent.".write(to: agents.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let before = model.agents.count

        let preview = try model.previewCrew(at: project)

        #expect(preview.items.map(\.name) == ["Lead 2", "Tester"])
        #expect(preview.source == "2 agent files in project")
        #expect(model.agents.count == before)

        let added = try model.importCrew(preview, picked: [1])
        #expect(added.map(\.agent.name) == ["Tester"])
        #expect(model.agents.count == before + 1)
        #expect(model.selectedAgentID == added.first?.agent.id)
    }

    @Test func aCrewMovesToAnotherMacWithItsRooms() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try model()
        let file = directory.appendingPathComponent("crew.\(CrewFile.fileExtension)")
        try source.exportCrew().write(to: file)
        let crew = try CrewSource.decodeCrew(Data(contentsOf: file))
        #expect(crew.teammates.count == source.agents.count)
        #expect(crew.rooms.map(\.name) == source.rooms.map(\.name))

        // Another Mac with nobody on it yet but a lead.
        let other = directory.appendingPathComponent("other")
        let otherStore = StateStore(fileURL: other.appendingPathComponent("state.json"))
        let target = AppModel.offline(store: otherStore, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        let preview = try target.previewCrew(at: file)
        #expect(preview.items.count == crew.teammates.count)

        // Everyone but the first: a room that needs the first stays behind.
        let roomsBefore = target.rooms.count
        try target.importCrew(preview, picked: Set(preview.items.map(\.id).dropFirst()))
        let withoutFirst = crew.rooms.filter { !$0.members.contains(0) }
        #expect(target.rooms.count == roomsBefore + withoutFirst.count)

        // The whole crew again: every room comes, with its members in speaking order.
        let again = try target.previewCrew(at: file)
        let added = try target.importCrew(again, picked: Set(again.items.map(\.id)))
        let offsite = try #require(crew.rooms.first)
        let room = try #require(target.rooms.last { $0.name == offsite.name })
        #expect(room.memberIDs == offsite.members.map { added[$0].agent.id })
    }

    @Test func aFolderWithNoAgentsSaysWhatItReads() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try model()
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("empty"), withIntermediateDirectories: true)
        #expect(throws: CrewSource.Problem.nothingFound) { try model.previewCrew(at: directory.appendingPathComponent("empty")) }
    }
}
