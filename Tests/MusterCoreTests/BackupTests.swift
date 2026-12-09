import Foundation
import MusterCore
import Testing

@Suite("Backups of the crew's file")
struct BackupTests {
    func store() -> (StateStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (StateStore(fileURL: directory.appendingPathComponent("state.json")), directory)
    }

    func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(n) * 86_400) }

    @Test func oneCopyADayAndOnlyTheLastSeven() throws {
        let (store, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = AppState.initial()
        for n in 0..<10 {
            try store.backUp(state, now: day(n))
            try store.backUp(state, now: day(n).addingTimeInterval(3600))   // twice the same day: one copy
        }
        let copies = try FileManager.default.contentsOfDirectory(at: store.backupsURL, includingPropertiesForKeys: nil)
        #expect(copies.count == 7)
    }

    @Test func anUnreadableFileIsSetAsideAndTheNewestGoodCopyOpens() throws {
        let (store, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        var good = AppState.initial()
        good.userName = "Marta"
        try store.backUp(good, now: day(1))
        try store.save(good)
        try Data("{ not json".utf8).write(to: store.fileURL)

        let recovered = try #require(try store.recover(now: day(2)))
        #expect(recovered.state.userName == "Marta")
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: recovered.setAside.path))
    }
}

@MainActor
@Suite("Opening after a broken file", .serialized)
struct RecoveryLaunchTests {
    @Test func theCrewComesBackAndKeepsSaving() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        var good = AppState.initial()
        good.userName = "Marta"
        try store.backUp(good, now: .now)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ broken".utf8).write(to: store.fileURL)

        let provider = ScriptedProvider([])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        #expect(model.loadError == nil)
        #expect(model.userName == "Marta")
        #expect(model.recoveryNote != nil)
        model.setUserName("Marta Ruiz")
        model.flushSave()
        #expect(try store.load()?.userName == "Marta Ruiz")
    }
}

@Suite("Saving off the main thread")
struct StateWriterTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aBurstOfSavesEndsAsTheLastOne() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = StateWriter(store: store) { _ in Issue.record("a save failed") }
        var state = AppState.initial()
        for index in 0..<50 {
            state.userName = "Name \(index)"
            writer.write(state, at: .now)
        }
        // Nothing is on disk yet: the writes wait a moment and fold into one.
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        writer.flush()
        #expect(try store.load()?.userName == "Name 49")
    }

    @Test func aSaveLandsOnItsOwnAMomentLater() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = StateWriter(store: store) { _ in Issue.record("a save failed") }
        var state = AppState.initial()
        state.userName = "Marta"
        writer.write(state, at: .now)
        try await Task.sleep(for: .milliseconds(600))
        #expect(try store.load()?.userName == "Marta")
    }
}
