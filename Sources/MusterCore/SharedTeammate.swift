import Foundation

/// A teammate as one file another Mac can import: who it is, the brain it was built on, its
/// skills with their files, its routines and the connectors it expects. Never keys, memories,
/// conversations or the person's folders (ADR 0027).
public struct TeammateFile: Codable, Equatable, Sendable {
    public static let fileExtension = "muster-teammate"
    public static let currentFormat = 1
    /// Skills together, as on install.
    static let skillLimit = 20 * 1024 * 1024

    public struct Brain: Codable, Equatable, Sendable {
        public var provider: String
        public var model: String
    }

    public struct SkillCopy: Codable, Equatable, Sendable {
        public var id: String
        /// Relative path → contents.
        public var files: [String: Data]

        public init(id: String, files: [String: Data]) {
            self.id = id
            self.files = files
        }
    }

    public struct RoutineCopy: Codable, Equatable, Sendable {
        public var title: String
        public var instructions: String
        public var schedule: Schedule
        public var aloud: Bool
    }

    public struct ConnectorNeed: Codable, Equatable, Sendable {
        /// The catalog entry it was added from, if any: how the other Mac finds its own copy.
        public var templateID: String?
        public var name: String
    }

    public var format: Int
    public var name: String
    public var role: String
    public var instructions: String
    public var tint: Tint
    public var look: Look
    /// An imported shape, if the teammate wears one.
    public var customLook: CustomLook?
    public var brain: Brain?
    public var skills: [SkillCopy]
    public var routines: [RoutineCopy]
    public var connectors: [ConnectorNeed]

    public init(
        format: Int = TeammateFile.currentFormat, name: String, role: String, instructions: String,
        tint: Tint, look: Look, customLook: CustomLook? = nil, brain: Brain?, skills: [SkillCopy], routines: [RoutineCopy],
        connectors: [ConnectorNeed]
    ) {
        self.customLook = customLook
        self.format = format
        self.name = name
        self.role = role
        self.instructions = instructions
        self.tint = tint
        self.look = look
        self.brain = brain
        self.skills = skills
        self.routines = routines
        self.connectors = connectors
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> TeammateFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(TeammateFile.self, from: data) else { throw ShareError.unreadable }
        guard file.format <= currentFormat else { throw ShareError.newer }
        guard !file.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw ShareError.unreadable }
        guard file.skills.flatMap(\.files.values).reduce(0, { $0 + $1.count }) <= skillLimit else { throw SkillError.tooLarge }
        return file
    }

    /// A path inside a skill: relative, with no way up or out.
    static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !path.hasPrefix("/") && !path.hasPrefix("~")
            && parts.allSatisfy { !$0.isEmpty && $0 != ".." && $0 != "." }
    }

    /// Writes a skill's files into a fresh folder, so the library can install it the usual way.
    func unpack(_ skill: SkillCopy, into parent: URL) throws -> URL {
        let folder = parent.appendingPathComponent(SkillLibrary.folderName(skill.id))
        for (path, data) in skill.files {
            guard Self.isSafe(path) else { throw ShareError.unsafePath(path) }
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        return folder
    }
}

public enum ShareError: LocalizedError, Equatable {
    case unreadable
    case newer
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable: "That file is not a Muster teammate."
        case .newer: "That teammate was made by a newer Muster. Update Muster and try again."
        case let .unsafePath(path): "A skill in that file has a path that leaves its folder: \(path)."
        }
    }
}

/// What an import made, and what the person still has to add for the teammate to work fully.
public struct ImportedTeammate: Sendable {
    public var agent: Agent
    public var missingConnectors: [String]
}
