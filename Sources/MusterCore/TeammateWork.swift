import Foundation

/// One thing a teammate made in its chat: a file it wrote or edited, a table, a chart, a
/// document or a voice note. Read off the conversation, never stored on its own.
public struct WorkItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case file, table, chart, document, voice }

    /// The message that holds it, so the chat can be scrolled to it.
    public var id: UUID
    public var kind: Kind
    public var title: String
    public var date: Date
    /// For a file: the path the teammate gave, inside its folder.
    public var path: String?

    public init(id: UUID, kind: Kind, title: String, date: Date, path: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.date = date
        self.path = path
    }
}

public enum TeammateWork {
    public enum Period: String, CaseIterable, Sendable {
        case today, week, older

        public var title: String {
            switch self {
            case .today: "Today"
            case .week: "This week"
            case .older: "Earlier"
            }
        }
    }

    /// Newest first. A file written several times is listed once, at its latest change.
    public static func items(in messages: [ChatMessage]) -> [WorkItem] {
        var seenPaths = Set<String>()
        var items: [WorkItem] = []
        for message in messages.reversed() where message.role == .assistant {
            let date = message.createdAt
            if let activity = message.activity, activity.kind == .write || activity.kind == .edit,
               activity.status == .done {
                guard seenPaths.insert(activity.subject).inserted else { continue }
                items.append(WorkItem(id: message.id, kind: .file, title: (activity.subject as NSString).lastPathComponent,
                                      date: date, path: activity.subject))
            } else if let files = message.activity?.files, message.activity?.status == .done {
                for path in files where seenPaths.insert(path).inserted {
                    items.append(WorkItem(id: message.id, kind: .file, title: (path as NSString).lastPathComponent, date: date, path: path))
                }
            } else if let table = message.table {
                items.append(WorkItem(id: message.id, kind: .table, title: table.title.isEmpty ? "Table" : table.title, date: date))
            } else if let chart = message.chart {
                items.append(WorkItem(id: message.id, kind: .chart, title: chart.title.isEmpty ? "Chart" : chart.title, date: date))
            } else if let document = message.document {
                items.append(WorkItem(id: message.id, kind: .document, title: document.title.isEmpty ? "Document" : document.title, date: date))
            } else if let note = message.voiceNote {
                let words = note.text.split(separator: " ").prefix(7).joined(separator: " ")
                items.append(WorkItem(id: message.id, kind: .voice, title: words.isEmpty ? "Voice note" : words + "…", date: date))
            }
        }
        return items
    }

    /// Today, the last seven days before it, and anything earlier; empty periods are left out.
    public static func grouped(_ items: [WorkItem], now: Date, calendar: Calendar = .autoupdatingCurrent) -> [(period: Period, items: [WorkItem])] {
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        return Period.allCases.compactMap { period in
            let inside = items.filter { periodOf($0, today: today, week: week) == period }
            return inside.isEmpty ? nil : (period, inside)
        }
    }

    private static func periodOf(_ item: WorkItem, today: Date, week: Date) -> Period {
        item.date >= today ? .today : item.date >= week ? .week : .older
    }
}
