import Foundation

/// In-conversation find (`⌘F`) for teammate chats and multi-model rooms.
public enum ConversationSearch {
    /// Chronological IDs of messages matching `query` (case- and diacritic-insensitive).
    public static func matchingMessageIDs(for query: String, in messages: [ChatMessage]) -> [UUID] {
        let needle = normalize(query)
        guard !needle.isEmpty else { return [] }
        var matched: [UUID] = []
        for message in messages {
            if matches(message, needle: needle) {
                matched.append(message.id)
            }
        }
        return matched
    }

    private static func matches(_ message: ChatMessage, needle: String) -> Bool {
        if !message.content.isEmpty, normalize(message.content).contains(needle) {
            return true
        }
        if let activity = message.activity {
            if normalize(activity.subject).contains(needle) { return true }
            if let output = activity.output, !output.isEmpty, normalize(output).contains(needle) { return true }
        }
        if let handoff = message.handoff {
            if normalize(handoff.request).contains(needle) { return true }
            if let reply = handoff.reply, normalize(reply).contains(needle) { return true }
        }
        return false
    }

    private static func normalize(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
