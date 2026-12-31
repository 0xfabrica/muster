import Foundation

/// A whole crew as one file, for moving it to another Mac: every teammate as `TeammateFile` has
/// it, and the rooms they share by position in that list. Never keys, memories or conversations
/// (ADR 0027, ADR 0048).
public struct CrewFile: Codable, Equatable, Sendable {
    public static let fileExtension = "muster-crew"
    public static let currentFormat = 1

    public struct RoomCopy: Codable, Equatable, Sendable {
        public var name: String
        /// Positions in `teammates`, in speaking order.
        public var members: [Int]
    }

    public var format: Int
    public var teammates: [TeammateFile]
    public var rooms: [RoomCopy]

    public init(teammates: [TeammateFile], rooms: [RoomCopy]) {
        format = Self.currentFormat
        self.teammates = teammates
        self.rooms = rooms
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

/// What an import would bring, shown before anything changes.
public struct CrewPreview: Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        public var id: Int
        public var teammate: TeammateFile
        /// The name it takes here: its own, or with a number when the crew already has it.
        public var name: String
        public var missingConnectors: [String]
    }

    /// Where it came from, in a few words: "3 agent files in reviewers", "A crew file".
    public var source: String
    public var items: [Item]
    public var rooms: [CrewFile.RoomCopy]
}

/// Reads teammates from what the person points at: a crew or teammate file, an agent written as
/// Markdown, or a folder of them.
public enum CrewSource {
    public enum Problem: LocalizedError, Equatable {
        case nothingFound

        public var errorDescription: String? {
            "No teammates there. Muster reads its own crew and teammate files, and Markdown agent files with a name and a description at the top."
        }
    }

    /// Agents are found in the folder itself, or where coding tools keep them inside a project.
    static let agentFolders = ["", ".claude/agents", "agents", ".agents"]

    /// The files `read` opens; `json` is either of Muster's own under a plain name.
    public static let readableExtensions = [CrewFile.fileExtension, TeammateFile.fileExtension, "md", "json"]

    public static func read(_ url: URL) throws -> (teammates: [TeammateFile], rooms: [CrewFile.RoomCopy], source: String) {
        var isFolder: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
        if isFolder.boolValue {
            var found: [TeammateFile] = []
            var seen = Set<String>()
            for sub in agentFolders {
                let folder = sub.isEmpty ? url : url.appendingPathComponent(sub)
                let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension.lowercased() == "md" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for file in files where seen.insert(file.standardizedFileURL.path).inserted {
                    guard let text = try? String(contentsOf: file, encoding: .utf8),
                          let teammate = markdownAgent(text, index: found.count) else { continue }
                    found.append(teammate)
                }
            }
            guard !found.isEmpty else { throw Problem.nothingFound }
            let noun = found.count == 1 ? "1 agent file" : "\(found.count) agent files"
            return (found, [], "\(noun) in \(url.lastPathComponent)")
        }
        // Anything can be dropped on the sheet: a film is turned away by its name, not read.
        guard readableExtensions.contains(url.pathExtension.lowercased()) else { throw Problem.nothingFound }
        let data = try Data(contentsOf: url)
        switch url.pathExtension.lowercased() {
        case "md":
            guard let teammate = markdownAgent(String(decoding: data, as: UTF8.self), index: 0) else { throw Problem.nothingFound }
            return ([teammate], [], url.lastPathComponent)
        case TeammateFile.fileExtension:
            return ([try TeammateFile.decode(data)], [], "A teammate file")
        default:
            if let crew = try? decodeCrew(data) { return (crew.teammates, crew.rooms, "A crew of \(crew.teammates.count)") }
            return ([try TeammateFile.decode(data)], [], "A teammate file")
        }
    }

    public static func decodeCrew(_ data: Data) throws -> CrewFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let crew = try? decoder.decode(CrewFile.self, from: data) else { throw ShareError.unreadable }
        guard crew.format <= CrewFile.currentFormat else { throw ShareError.newer }
        // Each teammate passes the same checks as a file of its own.
        let teammates = try crew.teammates.map { try TeammateFile.decode($0.encoded()) }
        let rooms = crew.rooms.filter { room in room.members.allSatisfy { teammates.indices.contains($0) } }
        return CrewFile(teammates: teammates, rooms: rooms)
    }

    /// An agent written as Markdown: a block of `key: value` lines between `---` at the top with
    /// at least a name, and the instructions under it. Other keys (model, tools) are left; the
    /// person picks the brain and tools here. `index` varies the color and shape across a crew.
    public static func markdownAgent(_ text: String, index: Int) -> TeammateFile? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return nil }
        var fields: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" ") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            fields[key] = value
        }
        guard let raw = fields["name"], !raw.isEmpty else { return nil }
        let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let tint = Tint.allCases[index % Tint.allCases.count]
        return TeammateFile(
            name: displayName(raw), role: role(from: fields["description"] ?? ""),
            instructions: body.isEmpty ? (fields["description"] ?? "") : body,
            tint: tint, look: Look.allCases[(index / Tint.allCases.count + index) % Look.allCases.count],
            brain: nil, skills: [], routines: [], connectors: []
        )
    }

    /// "code-reviewer" → "Code Reviewer"; a name already written for people stays as it is.
    static func displayName(_ raw: String) -> String {
        guard raw.contains(where: { $0 == "-" || $0 == "_" }) || raw == raw.lowercased() else { return raw }
        return raw.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// The description's first sentence, short enough for the line under a name.
    static func role(from description: String) -> String {
        let sentence = description.split(whereSeparator: { ".\n".contains($0) }).first.map(String.init) ?? ""
        let trimmed = sentence.trimmingCharacters(in: .whitespaces)
        return trimmed.count <= 60 ? trimmed : String(trimmed.prefix(59)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
