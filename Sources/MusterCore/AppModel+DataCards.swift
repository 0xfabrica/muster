import Foundation

/// Tables, charts and documents a teammate shows in the chat, and what a row's action does (ADR
/// 0019).
extension AppModel {
    // MARK: Tables, charts, documents

    static let dataTools: [ToolSpec] = {
        let columns = "Column headings, one to four."
        return [
            ToolSpec(
                name: "show_table",
                description: "Show a few rows as a card. Optionally one action on each row: a draft the person asks for, or an approval. Then wait.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": .object(["type": .string("string")]),
                        "columns": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string(columns)]),
                        "rows": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                            "description": .string("Each row is strings, one per column, at most 8 rows."),
                        ]),
                        "action": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "label": .object(["type": .string("string"), "description": .string("Button, e.g. Draft a reminder.")]),
                                "kind": .object(["type": .string("string"), "enum": .array([.string("draft"), .string("approve")])]),
                            ]),
                        ]),
                    ]),
                    "required": .array([.string("title"), .string("columns"), .string("rows")]),
                ])
            ),
            ToolSpec(
                name: "show_chart",
                description: "Show a bar or line chart of a handful of numbers.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": .object(["type": .string("string")]),
                        "kind": .object(["type": .string("string"), "enum": .array([.string("bar"), .string("line")])]),
                        "points": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "label": .object(["type": .string("string")]),
                                    "value": .object(["type": .string("number")]),
                                ]),
                            ]),
                        ]),
                    ]),
                    "required": .array([.string("title"), .string("points")]),
                ])
            ),
            ToolSpec(
                name: "show_document",
                description: "Save a longer write-up into the workspace and show a card the person can open.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "title": .object(["type": .string("string")]),
                        "body": .object(["type": .string("string"), "description": .string("The write-up, in Markdown.")]),
                    ]),
                    "required": .array([.string("title"), .string("body")]),
                ])
            ),
        ]
    }()

    func useData(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable {
            struct Action: Decodable { let label: String?; let kind: String? }
            struct Point: Decodable { let label: String; let value: Double }
            let title: String?
            let columns: [String]?
            let rows: [[String]]?
            let action: Action?
            let kind: String?
            let points: [Point]?
            let body: String?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "The arguments were not valid JSON."
        }
        let title = arguments.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return "\(call.name) needs a title." }

        switch call.name {
        case "show_table":
            let columns = (arguments.columns ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard (1...DataTable.maxColumns).contains(columns.count) else {
                return "Use 1 to \(DataTable.maxColumns) columns."
            }
            let rows = (arguments.rows ?? []).prefix(DataTable.maxRows).map { row in
                (0..<columns.count).map { index in
                    let cell = index < row.count ? row[index].trimmingCharacters(in: .whitespaces) : ""
                    return cell.isEmpty ? "—" : cell
                }
            }
            guard !rows.isEmpty else { return "show_table needs at least one row." }
            let kind = arguments.action?.kind ?? "draft"
            guard arguments.action == nil || ["draft", "approve"].contains(kind) else {
                return "An action's kind is draft or approve."
            }
            let label = arguments.action?.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let table = DataTable(
                title: title, columns: columns, rows: rows,
                actionLabel: label.flatMap { $0.isEmpty ? nil : $0 },
                actionKind: arguments.action == nil ? nil : kind
            )
            append(ChatMessage(role: .assistant, content: "", table: table), to: agent.id)
            if table.actionLabel == nil { return "\(userName) can see \(title)." }
            return "\(userName) sees \(title). Stop and wait: a click arrives as their next message."

        case "show_chart":
            let points = (arguments.points ?? []).prefix(DataChart.maxPoints).filter {
                !$0.label.trimmingCharacters(in: .whitespaces).isEmpty && $0.value.isFinite
            }.map { DataChart.Point(label: $0.label.trimmingCharacters(in: .whitespaces), value: $0.value) }
            guard (2...DataChart.maxPoints).contains(points.count) else {
                return "show_chart needs 2 to \(DataChart.maxPoints) points, each with a label and a number."
            }
            let kind: DataChart.Kind = arguments.kind == "line" ? .line : .bar
            append(ChatMessage(
                role: .assistant, content: "", chart: DataChart(title: title, kind: kind, points: points)
            ), to: agent.id)
            return "\(userName) can see the chart \(title)."

        default:
            let body = arguments.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !body.isEmpty else { return "show_document needs a body." }
            guard body.count <= 20_000 else { return "That write-up is too long to save in one document." }
            let path = WorkDocument.fileName(for: title)
            do {
                guard let space = localWorkspace(for: agent.id) else { throw DestinationError.localFiles }
                _ = try space.write(path, "# \(title)\n\n\(body)\n")
            } catch {
                return "Could not save it: \(error.localizedDescription)"
            }
            append(ChatMessage(role: .assistant, content: "", document: WorkDocument(
                title: title, path: path, preview: WorkDocument.preview(of: body)
            )), to: agent.id)
            return "Saved \(title) at \(path). \(userName) can open it from the card."
        }
    }

    /// A row button, once. The click goes to the teammate as the person's next message.
    public func actOnRow(_ index: Int, messageID: UUID, agentID: UUID) {
        guard var table = message(messageID, in: agentID)?.table,
              !table.acted.contains(index),
              let outcome = table.outcome(row: index)
        else { return }
        table.acted.append(index)
        updateMessage(messageID, in: agentID) { $0.table = table }
        // The row's outcome is Muster's words, not a reply to an open card.
        send(outcome, to: agentID, references: [], replyingTo: nil, spoken: false, settleCards: false)
    }

    /// Where a saved write-up is, so the card can reveal it.
    public func documentFile(_ messageID: UUID, agentID: UUID) -> URL? {
        guard let path = message(messageID, in: agentID)?.document?.path else { return nil }
        return try? localWorkspace(for: agentID)?.resolve(path)
    }
}
