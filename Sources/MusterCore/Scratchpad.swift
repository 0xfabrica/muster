import Foundation

/// A short note a teammate keeps for itself across chats and answers: a checklist item, a
/// reference, the thread of a long job that would otherwise live only in one conversation's
/// window. Unlike a Plan card it is not tied to one answer (ADR 0067).
public struct ScratchItem: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var done: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), text: String, done: Bool = false,
        createdAt: Date = .now, updatedAt: Date = .now
    ) {
        self.id = id
        self.text = text
        self.done = done
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// What the model sees for the item and uses to name it in another call.
    public var line: String {
        "\(done ? "✓" : "○") [\(String(id.uuidString.prefix(8)).lowercased())] \(text)"
    }
}

extension AppModel {
    public static let scratchpadLimit = 50
    public static let scratchpadTextLimit = 500
    public static let scratchpadListLimit = 12_000

    static let scratchpadTools: [ToolSpec] = [
        ToolSpec(
            name: "scratchpad_list",
            description: "Read your scratchpad: the short notes and checklist items you keep for yourself across chats and answers. Unlike a plan card, it does not disappear with the conversation window.",
            parameters: .object(["type": .string("object"), "properties": .object([:])])
        ),
        ToolSpec(
            name: "scratchpad_add",
            description: "Add one short note or checklist item to your scratchpad so it survives clearing or compacting the conversation and answers in another chat.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string"), "description": .string("The note or step, in plain words.")]),
                ]),
                "required": .array([.string("text")]),
            ])
        ),
        ToolSpec(
            name: "scratchpad_update",
            description: "Change one scratchpad item by its short id: mark it done or open, or replace its text. Use scratchpad_list to see the ids.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "id": .object(["type": .string("string"), "description": .string("The short id scratchpad_list shows in brackets.")]),
                    "text": .object(["type": .string("string"), "description": .string("New text, if it changes.")]),
                    "done": .object(["type": .string("boolean"), "description": .string("True when the item is done, false to reopen it.")]),
                ]),
                "required": .array([.string("id")]),
            ])
        ),
        ToolSpec(
            name: "scratchpad_remove",
            description: "Remove one scratchpad item by its short id.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "id": .object(["type": .string("string"), "description": .string("The short id scratchpad_list shows in brackets.")]),
                ]),
                "required": .array([.string("id")]),
            ])
        ),
    ]

    /// A stored id may be the short id the person read in a list. Unknown or duplicated prefixes
    /// are a miss, not a guess.
    private func scratchpadIndex(prefix: String, in items: [ScratchItem]) -> Int? {
        let wanted = prefix.lowercased()
        let matches = items.indices.filter { String(items[$0].id.uuidString.prefix(8)).lowercased() == wanted }
        return matches.count == 1 ? matches[0] : nil
    }

    func useScratchpad(_ call: ToolCall, as agent: Agent) -> String {
        let current = self.agent(agent.id) ?? agent
        let items = current.scratchpad
        switch call.name {
        case "scratchpad_list":
            guard !items.isEmpty else { return "Your scratchpad is empty." }
            var lines = ["Your scratchpad (\(items.filter { !$0.done }.count) open, \(items.filter(\.done).count) done), oldest first:"]
            var used = 0
            for item in items {
                let line = item.line
                if used + line.count > Self.scratchpadListLimit {
                    lines.append("… more items are kept; remove finished ones to see them here.")
                    break
                }
                lines.append(line)
                used += line.count
            }
            return lines.joined(separator: "\n")
        case "scratchpad_add":
            struct Arguments: Decodable { let text: String? }
            guard let raw = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.text else {
                return "Error: scratchpad_add takes `text`, one short note."
            }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return "Error: scratchpad_add takes `text`, one short note." }
            guard text.count <= Self.scratchpadTextLimit else {
                return "Error: a scratchpad item is at most \(Self.scratchpadTextLimit) characters. Make it a short note."
            }
            guard items.count < Self.scratchpadLimit else {
                return "Error: your scratchpad already has \(Self.scratchpadLimit) items. Finish or remove one first."
            }
            let item = ScratchItem(text: text, createdAt: clock(), updatedAt: clock())
            var changed = current
            changed.scratchpad.append(item)
            updateAgent(changed)
            save()
            return "Added \(item.line)"
        case "scratchpad_update":
            struct Arguments: Decodable { let id: String?; let text: String?; let done: Bool? }
            guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)),
                  let id = arguments.id, let index = scratchpadIndex(prefix: id, in: items)
            else { return "Error: no scratchpad item with that id. Use scratchpad_list." }
            if let text = arguments.text?.trimmingCharacters(in: .whitespacesAndNewlines) {
                guard !text.isEmpty else { return "Error: scratchpad text cannot be empty; use scratchpad_remove." }
                guard text.count <= Self.scratchpadTextLimit else { return "Error: a scratchpad item is at most \(Self.scratchpadTextLimit) characters." }
            }
            guard arguments.text != nil || arguments.done != nil else {
                return "Error: pass `text` or `done` to change an item."
            }
            var changed = current
            if let text = arguments.text?.trimmingCharacters(in: .whitespacesAndNewlines) { changed.scratchpad[index].text = text }
            if let done = arguments.done { changed.scratchpad[index].done = done }
            changed.scratchpad[index].updatedAt = clock()
            updateAgent(changed)
            save()
            return "Updated \(changed.scratchpad[index].line)"
        case "scratchpad_remove":
            struct Arguments: Decodable { let id: String? }
            guard let id = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.id,
                  let index = scratchpadIndex(prefix: id, in: items)
            else { return "Error: no scratchpad item with that id. Use scratchpad_list." }
            var changed = current
            changed.scratchpad.remove(at: index)
            updateAgent(changed)
            save()
            return "Removed it from your scratchpad."
        default:
            return "Error: no such scratchpad tool."
        }
    }

    /// The teammate's own scratchpad, ready to name at the start of a step.
    func scratchpadPrompt(for agent: Agent) -> String? {
        guard !agent.scratchpad.isEmpty else { return nil }
        let showing = agent.scratchpad.suffix(20).map(\.line).joined(separator: "\n")
        return "Your scratchpad (kept across chats and answers):\n\(showing)"
    }
}
