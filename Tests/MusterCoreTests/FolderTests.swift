import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Folders")
struct FolderTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func model() throws -> (AppModel, [String: UUID]) {
        var state = AppState.demo()
        state.folders = []
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        return (model, Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) }))
    }

    @Test func somethingLivesInOneFolderAtMost() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try model()

        let money = model.addFolder(name: "Money", with: ids["Markets"]!)
        let work = model.addFolder(name: "Work")
        model.move(ids["Markets"]!, to: work.id)
        model.move(ids["Crypto"]!, to: work.id)

        #expect(model.folders.first { $0.id == money.id }?.memberIDs == [])
        #expect(model.folders.first { $0.id == work.id }?.memberIDs == [ids["Markets"]!, ids["Crypto"]!])
        #expect(model.folder(containing: ids["Markets"]!)?.name == "Work")

        model.move(ids["Markets"]!, to: nil)
        #expect(model.folder(containing: ids["Markets"]!) == nil)
        model.flushSave()
        #expect(try store.load()?.folders.map(\.name) == ["Money", "Work"])
    }

    @Test func filingOpensAFoldedFolder() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try model()

        let folder = model.addFolder(name: "Money")
        model.toggleFolder(folder.id)
        #expect(model.folders.first?.isCollapsed == true)

        model.move(ids["Crypto"]!, to: folder.id)
        #expect(model.folders.first?.isCollapsed == false)
    }

    @Test func aBlankNameKeepsTheOldOne() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _) = try model()

        let folder = model.addFolder()
        model.renameFolder(folder.id, to: "  Money ")
        model.renameFolder(folder.id, to: "   ")
        #expect(model.folders.first?.name == "Money")
    }

    @Test func deletingAFolderOrItsMembersLeavesTheRestAlone() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try model()

        let folder = model.addFolder(name: "Money", with: ids["Markets"]!)
        model.move(ids["Crypto"]!, to: folder.id)
        let room = model.addRoom(name: "Desk", memberIDs: [ids["Markets"]!, ids["Crypto"]!])
        model.move(room.id, to: folder.id)

        model.deleteAgent(ids["Crypto"]!)
        model.deleteRoom(room.id)
        #expect(model.folders.first?.memberIDs == [ids["Markets"]!])

        model.deleteFolder(folder.id)
        #expect(model.folders.isEmpty)
        #expect(model.agent(ids["Markets"]!) != nil)
    }

    @Test func aDuplicateSitsBesideTheOriginalWithNothingPrivate() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try model()
        let folder = model.addFolder(name: "Money", with: ids["Markets"]!)
        model.move(ids["Crypto"]!, to: folder.id)

        let copy = try #require(model.duplicateAgent(ids["Markets"]!))
        let original = try #require(model.agent(ids["Markets"]!))
        #expect(copy.name == "Markets copy")
        #expect(copy.instructions == original.instructions && copy.model == original.model)
        #expect(copy.tint != original.tint || Set(model.agents.map(\.tint)).count == Tint.allCases.count)
        #expect(model.messages(for: copy.id).isEmpty)
        #expect(model.folders.first?.memberIDs == [ids["Markets"]!, copy.id, ids["Crypto"]!])
        #expect(model.selectedAgentID == copy.id)
    }

    @Test func aTemplateTeachesATeammateOnceAndLeavesItItself() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try model()
        let fleetID = try #require(ids["Fleet"])
        let before = try #require(model.agent(fleetID))
        let captain = try #require(TeammateCatalog.templates.first { $0.id == "release-captain" })
        let routines = model.routines(of: fleetID).count

        let taught = model.teach(captain, to: fleetID)
        let after = try #require(model.agent(fleetID))
        #expect(taught.instructions && taught.routines == 1)
        #expect(after.name == before.name && after.look == before.look && after.model == before.model)
        #expect(after.instructions.hasPrefix(before.instructions))
        #expect(after.instructions.contains("As Release Captain"))
        #expect(model.routines(of: fleetID).count == routines + 1)
        #expect(model.routines(of: fleetID).last?.enabled == false)

        #expect(model.teach(captain, to: fleetID).isEmpty)
        #expect(model.routines(of: fleetID).count == routines + 1)
    }

    @Test func pinningAndHidingUndoEachOther() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try model()
        let crypto = try #require(ids["Crypto"])

        model.setHidden(true, crypto)
        #expect(model.agent(crypto)?.isHidden == true)
        model.setPinned(true, crypto)
        #expect(model.agent(crypto)?.isPinned == true && model.agent(crypto)?.isHidden == false)
        model.setHidden(true, crypto)
        #expect(model.agent(crypto)?.isPinned == false)
        model.flushSave()
        #expect(try store.load()?.agents.first { $0.id == crypto }?.isHidden == true)
    }

    @Test func olderStateFilesOpenWithoutFolders() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppState.initial())) as! [String: Any]
        json.removeValue(forKey: "folders")
        let state = try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(state.folders.isEmpty)
    }
}
