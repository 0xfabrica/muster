import Foundation

/// Where the harness keeps a tool result that was too long for the model's context. The teammate
/// reads it back with `read_output`. It lives in Muster's own support folder, not in the workspace,
/// so a project never gains files nobody asked for (ADR 0033).
public struct ToolSpill: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Deletes saved outputs older than a week. Called at launch so a coding teammate's long tool
    /// logs cannot grow in Application Support forever.
    public static func cleanOldFiles(
        in base: URL, olderThan: TimeInterval = 7 * 24 * 60 * 60, now: Date = .now
    ) {
        let manager = FileManager.default
        guard let agents = try? manager.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return }
        for agent in agents {
            guard (try? agent.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let files = try? manager.contentsOfDirectory(
                      at: agent, includingPropertiesForKeys: [.contentModificationDateKey]
                  )
            else { continue }
            for file in files {
                guard let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate, now.timeIntervalSince(changed) > olderThan else { continue }
                try? manager.removeItem(at: file)
            }
        }
    }

    /// Writes the full text and returns the name the model reads it back with. Nil when it could not
    /// be saved: a long result must still reach the model, just shorter.
    public func save(_ text: String, tool: String, at date: Date = .now) -> String? {
        let name = "\(Self.stamp(date))-\(Self.safeTool(tool))-\(UUID().uuidString.prefix(8).lowercased()).txt"
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: root.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    /// Reads a saved output back as numbered lines, the same way a source file reads.
    public func read(_ name: String, offset: Int = 1, limit: Int = 200) throws -> String {
        guard let file = url(for: name) else { throw ToolSpillError.badName(name) }
        guard FileManager.default.fileExists(atPath: file.path) else { throw ToolSpillError.missing(name) }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else {
            throw ToolSpillError.notText(name)
        }
        let lines = text.components(separatedBy: "\n")
        let start = min(max(offset, 1), max(lines.count, 1))
        let end = min(start + max(limit, 1) - 1, lines.count)
        var shown = (start...max(start, end)).map { "\($0)\t\(lines[$0 - 1])" }.joined(separator: "\n")
        if end < lines.count { shown += "\n… \(lines.count - end) more lines (read with offset \(end + 1))" }
        return shown
    }

    /// The file a safe name points at, or nil for anything that could leave the folder.
    public func url(for name: String) -> URL? {
        guard Self.isSafeName(name) else { return nil }
        let file = root.appendingPathComponent(name).standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard file.path.hasPrefix(rootPath + "/") else { return nil }
        return file
    }

    public static func isSafeName(_ name: String) -> Bool {
        guard name.hasSuffix(".txt"), !name.hasPrefix("."), !name.contains(".."), name.count <= 120 else {
            return false
        }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
    }

    private static func safeTool(_ tool: String) -> String {
        let cleaned = tool.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let name = String(cleaned.prefix(24))
        return name.isEmpty ? "tool" : name
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

public enum ToolSpillError: Error, Equatable, LocalizedError {
    case badName(String)
    case missing(String)
    case notText(String)

    public var errorDescription: String? {
        switch self {
        case .badName(let name): "\(name) is not a saved output name."
        case .missing(let name): "There is no saved output called \(name)."
        case .notText(let name): "\(name) is not a text output."
        }
    }
}

/// How a long tool result reads to the model: the start, how much was left out and where it lives,
/// then the end. Short results pass through untouched.
public enum ToolOutput {
    /// Above this, the model gets a head and a tail and the full text is saved for later.
    public static let inlineLimit = 12_000
    public static let headLimit = 4_000
    public static let tailLimit = 2_000

    public static func bounded(
        _ text: String, tool: String, spill: ToolSpill, at date: Date = .now
    ) -> String {
        guard text.count > inlineLimit else { return text }
        let omitted = text.count - headLimit - tailLimit
        let head = String(text.prefix(headLimit))
        let tail = String(text.suffix(tailLimit))
        guard let name = spill.save(text, tool: tool, at: date) else {
            return "\(head)\n\n[… \(omitted) characters left out; the full output could not be saved …]\n\n\(tail)"
        }
        return """
        \(head)

        [… \(omitted) characters left out. The whole output is saved as `\(name)`; use read_output with that name, or with offset and limit, to see the rest.]

        \(tail)
        """
    }
}
