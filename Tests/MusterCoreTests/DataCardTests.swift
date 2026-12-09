import Foundation
import MusterCore
import Testing

@Suite("Data cards")
struct DataCardTests {
    @Test func aFileNameStaysInsideTheWorkspace() {
        #expect(WorkDocument.fileName(for: "Weekly brief") == "notes/weekly-brief.md")
        #expect(WorkDocument.fileName(for: "../etc") == "notes/etc.md")
        #expect(WorkDocument.preview(of: "One\nTwo\nThree\nFour\nFive") == "One\nTwo\nThree\nFour")
    }

    @Test func aRowSaysWhatWasChosen() {
        let table = DataTable(
            title: "Open invoices", columns: ["Client", "Amount"], rows: [["Northwind", "1200"]],
            actionLabel: "Draft a reminder", actionKind: "draft"
        )
        #expect(table.outcome(row: 0) == "Draft a reminder. Client: Northwind, Amount: 1200.")
        let approval = DataTable(
            title: "Deals", columns: ["Name"], rows: [["Olivar"]], actionLabel: "Approve", actionKind: "approve"
        )
        #expect(approval.outcome(row: 0) == "Approved. Name: Olivar.")
    }
}

@MainActor
@Suite("Data cards in the harness", .serialized)
struct DataCardHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func harness(_ provider: ScriptedProvider) -> AppModel {
        AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }).offeringEveryTool()
    }

    @Test func aTableWaitsAndAClickComesBack() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let arguments = """
        {"title":"Open invoices","columns":["Client","Amount"],"rows":[["Northwind","1200"]],\
        "action":{"label":"Draft a reminder","kind":"draft"}}
        """
        let provider = ScriptedProvider([
            [call("show_table", arguments)],
            [.text("Here they are.")],
            [.text("Drafting.")],
        ])
        let model = harness(provider)
        let agent = try #require(model.agents.first)
        model.send("what is unpaid", to: agent.id)
        await model.waitForReply(agent.id)

        let card = try #require(model.messages(for: agent.id).first { $0.table != nil })
        #expect(card.table?.rows == [["Northwind", "1200"]])
        model.actOnRow(0, messageID: card.id, agentID: agent.id)
        #expect(model.messages(for: agent.id).first { $0.id == card.id }?.table?.acted == [0])
        model.actOnRow(0, messageID: card.id, agentID: agent.id)
        await model.waitForReply(agent.id)

        let person = model.messages(for: agent.id).filter { $0.role == .user }.map(\.content)
        #expect(person.filter { $0.contains("Draft a reminder. Client: Northwind") }.count == 1)
        #expect(provider.received.last?.turns.contains { $0.content?.contains("[Open invoices]") == true } == true)
    }

    @Test func aChartAndADocumentStayInTheChat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let chart = #"{"title":"Arrivals","kind":"line","points":[{"label":"Mon","value":2},{"label":"Tue","value":5}]}"#
        let document = #"{"title":"Weekly brief","body":"Three check-ins.\nOne needs you."}"#
        let provider = ScriptedProvider([
            [call("show_chart", chart, id: "c1"), call("show_document", document, id: "c2")],
            [.text("Shown.")],
        ])
        let model = harness(provider)
        let agent = try #require(model.agents.first)
        model.send("the week", to: agent.id)
        await model.waitForReply(agent.id)

        let drawn = try #require(model.messages(for: agent.id).compactMap(\.chart).first)
        #expect(drawn.kind == .line)
        #expect(drawn.points.map(\.value) == [2, 5])
        let saved = try #require(model.messages(for: agent.id).compactMap(\.document).first)
        #expect(saved.path == "notes/weekly-brief.md")
        let file = try model.workspace(for: agent.id).resolve(saved.path)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("# Weekly brief"))
        #expect(text.contains("Three check-ins."))
    }

    @Test func aBadTableIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("show_table", #"{"title":"Empty","columns":["A"],"rows":[]}"#)],
            [.text("Nothing.")],
        ])
        let model = harness(provider)
        let agent = try #require(model.agents.first)
        model.send("show", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).compactMap(\.table).isEmpty)
        #expect(provider.received.last?.turns.last?.content?.contains("at least one row") == true)
    }
}
