import Foundation

/// A tool the model sees by name and one line until it loads the schema with `tool_search`
/// (ADR 0040). Loading changes what the model can call, never what it may do without asking.
public struct DeferredTool: Sendable {
    public let name: String
    /// What it is for, in one line.
    public let summary: String
    /// The real schema, held back until loaded.
    public let spec: ToolSpec

    public init(_ spec: ToolSpec) {
        name = spec.name
        summary = ToolCatalog.firstSentence(of: spec.description)
        self.spec = spec
    }
}

public enum ToolCatalog {
    /// The most schemas one search returns.
    public static let searchLimit = 6

    /// `select:a,b` loads those names exactly; anything else is keywords, matched against names
    /// and summaries.
    public static func search(_ query: String, among tools: [DeferredTool], limit: Int = searchLimit) -> (found: [DeferredTool], missing: [String]) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.lowercased().hasPrefix("select:") {
            let names = query.dropFirst("select:".count).split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var found: [DeferredTool] = []
            var missing: [String] = []
            for name in names {
                if let tool = tools.first(where: { $0.name == name }) {
                    if !found.contains(where: { $0.name == name }) { found.append(tool) }
                } else {
                    missing.append(name)
                }
            }
            return (Array(found.prefix(limit)), missing)
        }
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 }
        let scored = tools.compactMap { tool -> (DeferredTool, Int)? in
            let name = tool.name.lowercased().replacingOccurrences(of: "_", with: " ")
            let summary = tool.summary.lowercased()
            let score = words.reduce(0) { $0 + (name.contains($1) ? 2 : 0) + (summary.contains($1) ? 1 : 0) }
            return score > 0 ? (tool, score) : nil
        }
        let found = scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
        return (found, found.isEmpty ? [query] : [])
    }

    /// What the model reads about the tools it has not loaded.
    public static func advertisement(_ tools: [DeferredTool]) -> String {
        guard !tools.isEmpty else { return "" }
        return """
        More tools, not loaded yet. To use one, call tool_search with select:<name> first (several \
        names separated by commas); it stays loaded for this conversation:
        """ + "\n" + tools.map { "- \($0.name): \($0.summary)" }.joined(separator: "\n")
    }

    /// The schemas a search found, as the model reads them.
    public static func describe(_ tools: [DeferredTool]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return tools.map { tool in
            let schema = (try? encoder.encode(tool.spec.parameters)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "\(tool.name): \(tool.spec.description)\nArguments: \(schema)"
        }.joined(separator: "\n\n")
    }

    static func firstSentence(of text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        let sentence = flat.range(of: ". ").map { String(flat[..<$0.lowerBound]) + "." } ?? flat
        return sentence.count > 140 ? String(sentence.prefix(139)) + "…" : sentence
    }

    public static let searchTool = ToolSpec(
        name: "tool_search",
        description: """
        Load tools listed under "More tools" in your instructions, so you can call them. Use \
        select:name,name for exact names, or a few words to search. Returns their full descriptions.
        """,
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("select:look_at_app,click_in_app, or words like \"calendar event\"."),
                ]),
            ]),
            "required": .array([.string("query")]),
        ])
    )
}
