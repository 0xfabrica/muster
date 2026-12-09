import Foundation
import MusterCore
import Testing

@MainActor
@Suite("What Muster keeps on this Mac")
struct StorageReportTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func write(_ path: String, bytes: Int = 10_000) throws {
        let url = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 65, count: bytes).write(to: url)
    }

    @Test func eachPartIsMeasuredByTeammateAndWhatIsLeftBehindIsCounted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        let first = try #require(model.agents.first?.id)
        let gone = UUID()
        try write("Spill/\(first)/run_command-1.txt", bytes: 50_000)
        try write("Spill/\(gone)/run_command-1.txt", bytes: 20_000)
        try write("Workspaces/\(gone)/notes.md")
        try write("Checkpoints/\(first)/index.json")
        try write("Backups/state-2026-11-01.json")
        try write("profile.png")

        let report = await model.measureStorage()

        #expect(report.lines.map(\.part) == StorageReport.Part.allCases)
        let outputs = try #require(report.line(.outputs))
        #expect(outputs.byTeammate[first] ?? 0 >= 50_000)
        #expect(outputs.byTeammate[gone] == nil)
        #expect(report.leftBehind >= 30_000)
        #expect(report.line(.conversations)?.bytes ?? 0 > 0)
        #expect(report.line(.other)?.bytes ?? 0 >= 10_000)
        #expect(report.freeOnDisk ?? 0 > 0)
        #expect(report.byTeammate(chats: model.chatBytes()).first?.bytes ?? 0 > 0)
    }

    @Test func clearingTakesOnlyWhatCanGo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        let first = try #require(model.agents.first?.id)
        let gone = UUID()
        try write("Spill/\(first)/a.txt")
        try write("Checkpoints/\(first)/index.json")
        try write("Workspaces/\(first)/mine.md")
        try write("Workspaces/\(gone)/theirs.md")
        try write("Backups/state-2026-11-01.json")
        try write("Backups/state-2026-11-02.json")

        model.clearStorage(.outputs)
        model.clearStorage(.restorePoints)
        model.clearStorage(.backups)
        model.clearStorage(.workspaces)
        model.clearLeftBehind()

        let exists = { (path: String) in FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path) }
        #expect(!exists("Spill/\(first)"))
        #expect(!exists("Checkpoints/\(first)"))
        #expect(exists("Backups/state-2026-11-02.json"))
        #expect(!exists("Backups/state-2026-11-01.json"))
        // A teammate's own folder is never cleared from here; a gone teammate's is, when asked.
        #expect(exists("Workspaces/\(first)/mine.md"))
        #expect(!exists("Workspaces/\(gone)"))
        #expect(model.restorable.isEmpty)
    }
}
