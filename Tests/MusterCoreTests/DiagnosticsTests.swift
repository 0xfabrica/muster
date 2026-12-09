import Foundation
import MusterCore
import Testing

@Suite("Diagnostics")
struct DiagnosticsTests {
    @Test func onlyTheLatestProblemsAreKept() {
        var log = DiagnosticLog(limit: 3)
        for n in 1...5 { log.record(.provider, "failure \(n)", at: Date(timeIntervalSince1970: Double(n))) }
        #expect(log.entries.map(\.message) == ["failure 3", "failure 4", "failure 5"])
    }
}

@MainActor
@Suite("Diagnostics report", .serialized)
struct DiagnosticsReportTests {
    @Test func theReportNamesWhatIsSetUpAndNeverAKey() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([], failure: ProviderError.http(status: 401, body: "bad key"))
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)
        try model.setAPIKey("sk-very-secret", for: agent.providerID)
        model.send("hi", to: agent.id)
        await model.waitForReply(agent.id)

        let report = model.diagnosticsReport(appVersion: "0.2.0")
        #expect(report.contains("Muster 0.2.0"))
        #expect(report.contains("macOS"))
        #expect(report.contains(agent.name))
        #expect(report.contains("401"))
        #expect(!report.contains("sk-very-secret"))
        #expect(!report.contains("hi\n"))
    }
}
