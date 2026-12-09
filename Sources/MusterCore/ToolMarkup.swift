import Foundation

/// Tool calls a model wrote out as text: `<run_command>…</run_command>`, `<tool_call>…`, or a
/// provider's own call format leaking into the answer. Nothing runs them, so they are removed.
public enum ToolMarkup {
    private static let patterns: [NSRegularExpression] = [
        // <run_command>…</run_command>, <read_file>…</read_file>: a snake_case tag and its body.
        #"<([a-z]+(?:_[a-z]+)+)>[\s\S]*?</\1>"#,
        // <tool_call>…</tool_call> and its kin.
        #"<(tool_call|function_call|invoke)\b[\s\S]*?</\1>"#,
        // A provider's internal call markers, such as DeepSeek's fullwidth-bar tokens.
        #"[^\n]*[｜|]\s*(DSML|tool▁|tool_calls?)\b[^\n]*"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    public static func strip(_ text: String) -> String {
        var result = text
        for pattern in patterns {
            result = pattern.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: ""
            )
        }
        // The blank lines the blocks left behind collapse to one.
        while result.contains("\n\n\n") { result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the text holds a block `strip` would remove. Ordinary words are left as they are,
    /// whitespace included, so a chat answer that never wrote a call keeps its exact text.
    public static func containsMarkup(_ text: String) -> Bool {
        patterns.contains { pattern in
            pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }
}
