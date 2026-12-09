import Foundation

/// The short list of steps a teammate writes for a job that takes more than a couple of tools
/// (ADR 0033). It is shown as a card in its chat, read back to the model every turn, and replaced
/// whole on every write, so it never needs ids, priorities or a merge.
public struct Plan: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pending
        case inProgress = "in_progress"
        case completed
    }

    public struct Item: Codable, Equatable, Sendable {
        public var text: String
        public var status: Status

        public init(text: String, status: Status = .pending) {
            self.text = text
            self.status = status
        }
    }

    public var items: [Item]

    public init(items: [Item]) {
        self.items = items
    }

    /// A plan the model should write: short enough to read at a glance and to keep in its context.
    public static let maxItems = 12
    public static let maxText = 140

    // MARK: Reading

    public var completedCount: Int { items.filter { $0.status == .completed }.count }

    public var isFinished: Bool { !items.isEmpty && completedCount == items.count }

    public var current: Item? { items.first { $0.status == .inProgress } }

    /// "1 of 4 done — now: Change the parser", or "all 4 done".
    public var summary: String {
        guard !items.isEmpty else { return "empty" }
        if isFinished { return "all \(items.count) done" }
        var line = "\(completedCount) of \(items.count) done"
        if let current { line += " — now: \(current.text)" }
        return line
    }

    /// What the model reads in later turns and at the start of the next one.
    public var transcript: String {
        var lines = ["[My plan: \(summary)]"]
        for (index, item) in items.enumerated() {
            lines.append("\(index + 1). [\(item.mark)] \(item.text)")
        }
        return lines.joined(separator: "\n")
    }

    /// The newest plan in a conversation when it still has work in it. A plan that is finished does
    /// not keep steering later turns; a newer finished plan also retires an older unfinished one.
    public static func latest(in messages: [ChatMessage]) -> Plan? {
        guard let plan = newest(in: messages), !plan.isFinished else { return nil }
        return plan
    }

    /// The newest plan in a conversation, finished or not: what the card shows.
    public static func newest(in messages: [ChatMessage]) -> Plan? {
        messages.reversed().lazy.compactMap(\.plan).first
    }

    // MARK: Writing

    private struct Arguments: Decodable {
        struct Task: Decodable {
            let text: String?
            let status: String?
        }
        let tasks: [Task]?
    }

    /// Reads `update_plan`'s arguments and keeps the list honest: short lines, no repeats, a known
    /// status. Every message names what to send instead, because the model only sees the error.
    public static func decode(from arguments: String) throws -> Plan {
        guard let data = arguments.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Arguments.self, from: data),
              let tasks = decoded.tasks
        else { throw PlanError.invalidJSON }
        guard !tasks.isEmpty else { throw PlanError.empty }
        guard tasks.count <= maxItems else { throw PlanError.tooMany(tasks.count) }

        var items: [Item] = []
        var seen: Set<String> = []
        for task in tasks {
            let text = (task.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw PlanError.emptyText }
            guard text.count <= maxText else { throw PlanError.tooLong(text) }
            let key = text.lowercased()
            guard !seen.contains(key) else { throw PlanError.duplicate(text) }
            seen.insert(key)
            let statusText = (task.status ?? "pending").lowercased()
            let status: Status
            switch statusText {
            case "pending": status = .pending
            case "in_progress", "in progress": status = .inProgress
            case "completed", "done": status = .completed
            default: throw PlanError.unknownStatus(statusText)
            }
            items.append(Item(text: text, status: status))
        }
        return Plan(items: items)
    }

    /// One line the harness adds to the model's turn when the plan survives the message window.
    public var standing: String {
        let text = transcript
        guard text.count > 1_200 else { return text }
        return String(text.prefix(1_200)) + "\n… (plan shortened)"
    }
}

extension Plan.Item {
    fileprivate var mark: String {
        switch status {
        case .pending: " "
        case .inProgress: ">"
        case .completed: "x"
        }
    }
}

public enum PlanError: Error, Equatable, LocalizedError {
    case invalidJSON
    case empty
    case emptyText
    case duplicate(String)
    case tooMany(Int)
    case tooLong(String)
    case unknownStatus(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            "send {\"tasks\":[{\"text\":\"…\",\"status\":\"pending\"}]}"
        case .empty:
            "the plan needs at least one task"
        case .emptyText:
            "every task needs a short line of text"
        case .duplicate(let text):
            "the task \"\(text)\" appears twice"
        case .tooMany(let count):
            "that is \(count) tasks; keep it to \(Plan.maxItems) or fewer"
        case .tooLong(let text):
            "the task \"\(String(text.prefix(40)))…\" is too long; use \(Plan.maxText) characters or fewer"
        case .unknownStatus(let status):
            "status \"\(status)\" is not one of pending, in_progress, completed"
        }
    }
}
