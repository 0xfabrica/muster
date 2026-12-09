import Foundation

/// The person named in a teammate's words: "@Ana Ruiz" or "@Ana", whole words, any case.
public enum PersonMention {
    /// Whether `text` mentions the person by their full name or their first name.
    ///
    /// Looks only behind each @: a case- and accent-blind search over the whole text was run for
    /// the growing reply on every piece of a stream, most of it on replies with no @ at all.
    public static func found(in text: String, name: String) -> Bool {
        let candidates = names(for: name)
        guard !candidates.isEmpty, text.utf8.contains(UInt8(ascii: "@")) else { return false }
        var from = text.startIndex
        while let at = text[from...].firstIndex(of: "@") {
            let start = text.index(after: at)
            for candidate in candidates {
                guard let end = text.index(start, offsetBy: candidate.count, limitedBy: text.endIndex),
                      text[start..<end].compare(candidate, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                else { continue }
                // A whole word: "@Ana" is not "@Anarchy".
                if end == text.endIndex || !(text[end].isLetter || text[end].isNumber) { return true }
            }
            from = start
        }
        return false
    }

    /// Longest first, so a full name is matched before its first word.
    public static func names(for name: String) -> [String] {
        let full = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty else { return [] }
        let first = full.split(separator: " ").first.map(String.init) ?? full
        return first == full ? [full] : [full, first]
    }
}
