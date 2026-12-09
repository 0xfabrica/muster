import Foundation

/// Clean Markdown export for a teammate chat or a multi-model room, ready to paste into a PR,
/// doc, or Obsidian note without internal tool JSON or empty streaming placeholders.
public enum TranscriptExport {
    public static func markdown(
        for agent: Agent,
        messages: [ChatMessage],
        userName: String,
        agents: [Agent] = [],
        exportedAt: Date = .now
    ) -> String {
        let modelLabel = agent.model.isEmpty ? nil : ModelName.display(agent.model)
        var headerParts = [agent.role, modelLabel].compactMap { value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        if let project = agent.projectURL { headerParts.append(project.lastPathComponent) }
        var lines: [String] = ["# \(agent.name)"]
        if !headerParts.isEmpty { lines.append("_\(headerParts.joined(separator: " · "))_") }
        lines.append("_Exported \(dateStamp(exportedAt))_")
        lines.append("")

        let speakerByID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0.name) })
        let person = userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "You" : userName

        for message in messages {
            if let section = render(
                message,
                defaultAssistant: agent.name,
                person: person,
                speakerByID: speakerByID
            ) {
                lines.append(section)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    public static func markdown(
        for room: Room,
        userName: String,
        agents: [Agent],
        exportedAt: Date = .now
    ) -> String {
        let speakerByID = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0.name) })
        let members = room.memberIDs.compactMap { speakerByID[$0] }
        var meta: [String] = []
        if !members.isEmpty { meta.append(members.joined(separator: ", ")) }
        if let project = room.projectURL { meta.append(project.lastPathComponent) }

        var lines: [String] = ["# \(room.name)"]
        if !meta.isEmpty { lines.append("_\(meta.joined(separator: " · "))_") }
        lines.append("_Exported \(dateStamp(exportedAt))_")
        lines.append("")

        let person = userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "You" : userName

        for message in room.messages {
            if let section = render(
                message,
                defaultAssistant: room.name,
                person: person,
                speakerByID: speakerByID
            ) {
                lines.append(section)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    public static func suggestedFilename(for title: String, now: Date = .now) -> String {
        let slug = title
            .lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "conversation" : slug
        return "\(base)-\(dateStamp(now)).md"
    }

    // MARK: Private

    private static func render(
        _ message: ChatMessage,
        defaultAssistant: String,
        person: String,
        speakerByID: [UUID: String]
    ) -> String? {
        if message.contextNote != nil || message.routineID != nil { return nil }

        if let handoff = message.handoff {
            let target = speakerByID[handoff.teammateID] ?? "Teammate"
            let reply = handoff.reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !reply.isEmpty else { return nil }
            return "> **Handoff to \(target):** \(handoff.request)\n>\n> \(reply.replacingOccurrences(of: "\n", with: "\n> "))"
        }

        if let activity = message.activity {
            guard activity.status == .done else { return nil }
            switch activity.kind {
            case .write: return "_Wrote `\(activity.subject)`_"
            case .edit: return "_Edited `\(activity.subject)`_"
            case .command: return "_Ran `\(activity.subject)`_"
            default: return nil
            }
        }

        let body = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !message.isError else { return nil }

        let speaker: String
        switch message.role {
        case .user:
            speaker = message.author.flatMap { speakerByID[$0] } ?? person
        case .assistant:
            speaker = message.author.flatMap { speakerByID[$0] } ?? defaultAssistant
        case .system, .tool:
            return nil
        }

        var parts: [String] = ["## \(speaker) · \(timeStamp(message.createdAt))"]
        if let quote = message.replyTo {
            parts.append("> \(quote.author): \(quote.text)")
            parts.append("")
        }
        parts.append(body)
        return parts.joined(separator: "\n")
    }

    private static func dateStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func timeStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
