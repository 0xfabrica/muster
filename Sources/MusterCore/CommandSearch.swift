import Foundation

/// Fast, deterministic fuzzy and prefix matcher for the Command Palette (⌘K).
public enum CommandSearch {
    /// Returns a positive score when `query` matches `title`, `subtitle`, or `keywords`, or `nil`
    /// when it does not match. Higher scores rank earlier.
    public static func score(query: String, title: String, subtitle: String = "", keywords: String = "") -> Int? {
        let needle = normalize(query)
        guard !needle.isEmpty else { return 1 }

        if let titleScore = match(needle, in: normalize(title), allowFuzzy: true) {
            return titleScore + 1_000
        }
        let sub = normalize(subtitle)
        if !sub.isEmpty, let subScore = match(needle, in: sub, allowFuzzy: false) {
            return subScore + 400
        }
        let kw = normalize(keywords)
        if !kw.isEmpty, let kwScore = match(needle, in: kw, allowFuzzy: false) {
            return kwScore
        }
        // Multi-word queries can match across combined fields ("code review", "fleet gpt").
        let tokens = needle.split(separator: " ").map(String.init)
        if tokens.count > 1 {
            let combined = [normalize(title), sub, kw].filter { !$0.isEmpty }.joined(separator: " ")
            var total = 0
            for token in tokens {
                guard let part = match(token, in: combined, allowFuzzy: false) else { return nil }
                total += part
            }
            return total + 100
        }
        return nil
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func match(_ needle: String, in haystack: String, allowFuzzy: Bool) -> Int? {
        guard !haystack.isEmpty else { return nil }
        if haystack == needle { return 500 }
        if haystack.hasPrefix(needle) { return 400 - min(haystack.count, 100) }
        if let range = haystack.range(of: needle) {
            let offset = haystack.distance(from: haystack.startIndex, to: range.lowerBound)
            let wordStart = range.lowerBound == haystack.startIndex
                || !haystack[haystack.index(before: range.lowerBound)].isLetter
            return (wordStart ? 300 : 200) - min(offset, 100)
        }
        guard allowFuzzy else { return nil }
        // Ordered subsequence match with word-boundary bonuses ("cr" -> "Code Review").
        let nChars = Array(needle)
        let hChars = Array(haystack)
        var nIndex = 0
        var bonus = 0
        var consecutive = 0
        for (hIndex, ch) in hChars.enumerated() {
            if ch == nChars[nIndex] {
                let isBoundary = hIndex == 0 || !hChars[hIndex - 1].isLetter
                bonus += isBoundary ? 18 : 6
                bonus += consecutive * 5
                consecutive += 1
                nIndex += 1
                if nIndex == nChars.count {
                    return 60 + bonus - min(hChars.count, 80)
                }
            } else {
                consecutive = 0
            }
        }
        return nil
    }
}
