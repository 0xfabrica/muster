import Foundation
import MusterCore
import Testing

@Suite("What a teammate made")
struct TeammateWorkTests {
    @Test func filesTablesChartsDocumentsAndNotesAreListedNewestFirst() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func file(_ path: String, _ kind: Activity.Kind = .write, status: Activity.Status = .done, at minutes: Double) -> ChatMessage {
            ChatMessage(role: .assistant, content: "", createdAt: t0.addingTimeInterval(minutes * 60),
                        activity: Activity(kind: kind, subject: path, status: status))
        }
        var table = ChatMessage(role: .assistant, content: "", createdAt: t0.addingTimeInterval(120))
        table.table = DataTable(title: "Bookings", columns: ["Day"], rows: [["Mon"]])
        var note = ChatMessage(role: .assistant, content: "", createdAt: t0.addingTimeInterval(300))
        note.voiceNote = VoiceNote(text: "Three guests arrive at noon and one leaves at ten tomorrow")
        let messages = [
            file("plan.md", at: 0),
            table,
            file("plan.md", .edit, at: 3),
            file("draft.md", status: .denied, at: 4),
            note,
            ChatMessage(role: .user, content: "thanks", createdAt: t0.addingTimeInterval(400)),
        ]

        let items = TeammateWork.items(in: messages)

        #expect(items.map(\.kind) == [.voice, .file, .table])
        #expect(items[0].title == "Three guests arrive at noon and one…")
        // The file once, at its latest change; a step the person refused made nothing.
        #expect(items[1].path == "plan.md")
        #expect(items[1].id == messages[2].id)
    }

    @Test func workIsGroupedByWhenItWasMade() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 18))!
        func item(daysAgo: Int) -> WorkItem {
            WorkItem(id: UUID(), kind: .chart, title: "x", date: now.addingTimeInterval(-Double(daysAgo) * 86_400))
        }
        let groups = TeammateWork.grouped([item(daysAgo: 0), item(daysAgo: 2), item(daysAgo: 30)], now: now, calendar: calendar)
        #expect(groups.map(\.period) == [.today, .week, .older])
        #expect(TeammateWork.grouped([item(daysAgo: 3)], now: now, calendar: calendar).map(\.period) == [.week])
    }
}
