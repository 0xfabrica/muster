import Foundation

/// A skill: a folder with a SKILL.md (name and description in front matter, instructions below)
/// and any files those instructions point to. The open Agent Skills layout, so a skill written
/// for another agent works here unchanged.
public struct Skill: Identifiable, Equatable, Sendable {
    /// The folder's name, which is also how teammates and the tools refer to it.
    public var id: String
    public var name: String
    public var summary: String
    public var folder: URL
}

public enum SkillError: LocalizedError, Equatable {
    case noSkillFile
    case missingDescription
    case tooLarge
    case alreadyInstalled(String)

    public var errorDescription: String? {
        switch self {
        case .noSkillFile: "That folder has no SKILL.md."
        case .missingDescription: "SKILL.md needs a description in its front matter, so teammates know when to use it."
        case .tooLarge: "That skill is larger than 20 MB."
        case let .alreadyInstalled(name): "A skill called \(name) is already installed."
        }
    }
}

/// The crew's skills, kept in one folder next to the state file.
public struct SkillLibrary: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Instructions are cut here before they reach the model.
    public static let bodyLimit = 24_000
    /// Files inside a skill are cut here.
    public static let fileLimit = 24_000
    static let installLimit = 20 * 1024 * 1024

    /// Every installed skill, by name.
    public func list() -> [Skill] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return folders.compactMap { folder in
            guard let text = try? String(contentsOf: folder.appendingPathComponent("SKILL.md"), encoding: .utf8),
                  let parsed = Self.parse(text), !parsed.description.isEmpty
            else { return nil }
            return Skill(
                id: folder.lastPathComponent,
                name: parsed.name.isEmpty ? folder.lastPathComponent : parsed.name,
                summary: parsed.description,
                folder: folder
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func skill(_ id: String) -> Skill? {
        list().first { $0.id == id || $0.name.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Copies a skill folder in. Symbolic links are left behind, so a skill can never point
    /// a teammate at files outside its own folder.
    @discardableResult
    public func install(from source: URL) throws -> Skill {
        let manager = FileManager.default
        guard let text = try? String(contentsOf: source.appendingPathComponent("SKILL.md"), encoding: .utf8) else {
            throw SkillError.noSkillFile
        }
        guard let parsed = Self.parse(text), !parsed.description.isEmpty else { throw SkillError.missingDescription }
        guard Self.size(of: source) <= Self.installLimit else { throw SkillError.tooLarge }

        let id = Self.folderName(parsed.name.isEmpty ? source.lastPathComponent : parsed.name)
        let destination = root.appendingPathComponent(id)
        guard !manager.fileExists(atPath: destination.path) else { throw SkillError.alreadyInstalled(id) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.copyWithoutLinks(from: source, to: destination)
        return Skill(id: id, name: parsed.name.isEmpty ? id : parsed.name, summary: parsed.description, folder: destination)
    }

    /// Writes a built-in starter skill template into the library folder.
    @discardableResult
    public func install(_ template: SkillTemplate) throws -> Skill {
        let manager = FileManager.default
        let id = Self.folderName(template.id)
        let destination = root.appendingPathComponent(id)
        guard !manager.fileExists(atPath: destination.path) else { throw SkillError.alreadyInstalled(id) }
        try writeTemplate(template, to: destination)
        return Skill(id: id, name: template.name, summary: template.summary, folder: destination)
    }

    /// Ensures a built-in starter skill exists on disk, returning the existing skill when already
    /// installed.
    @discardableResult
    public func ensureInstalled(_ template: SkillTemplate) throws -> Skill {
        if let existing = skill(template.id) { return existing }
        return try install(template)
    }

    private func writeTemplate(_ template: SkillTemplate, to destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        try template.skillMarkdown.write(
            to: destination.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )
        let base = destination.resolvingSymlinksInPath().standardizedFileURL
        for (relativePath, content) in template.files {
            let target = base.appendingPathComponent(relativePath).resolvingSymlinksInPath().standardizedFileURL
            guard target.path.hasPrefix(base.path + "/") else { continue }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: target, atomically: true, encoding: .utf8)
        }
    }

    public func remove(_ id: String) throws {
        guard let skill = skill(id) else { return }
        try FileManager.default.removeItem(at: skill.folder)
    }

    /// What `use_skill` answers: the instructions, then the other files the skill carries.
    public func instructions(for id: String) -> String? {
        guard let skill = skill(id),
              let text = try? String(contentsOf: skill.folder.appendingPathComponent("SKILL.md"), encoding: .utf8),
              let parsed = Self.parse(text)
        else { return nil }
        var body = parsed.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.count > Self.bodyLimit { body = String(body.prefix(Self.bodyLimit)) + "\n[cut]" }
        let files = files(in: skill).filter { $0 != "SKILL.md" }
        guard !files.isEmpty else { return body }
        return body + "\n\nFiles in this skill (read them with read_skill_file):\n"
            + files.prefix(200).map { "- \($0)" }.joined(separator: "\n")
    }

    /// A file inside a skill, never outside it.
    public func read(_ path: String, in id: String) -> String? {
        guard let skill = skill(id) else { return nil }
        let base = skill.folder.resolvingSymlinksInPath().standardizedFileURL
        let target = base.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(base.path + "/"),
              let data = FileManager.default.contents(atPath: target.path)
        else { return nil }
        let text = String(decoding: data.prefix(Self.fileLimit), as: UTF8.self)
        return data.count > Self.fileLimit ? text + "\n[cut]" : text
    }

    /// Relative paths of the files a skill carries, sorted.
    public func files(in skill: Skill) -> [String] {
        let base = skill.folder.standardizedFileURL.path + "/"
        guard let walker = FileManager.default.enumerator(
            at: skill.folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return walker.compactMap { item -> String? in
            guard let url = item as? URL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { return nil }
            return url.standardizedFileURL.path.replacingOccurrences(of: base, with: "")
        }
        .sorted()
    }

    // MARK: Parsing

    /// Front matter's `name` and `description`, and the text after it. Nil without front matter.
    public static func parse(_ text: String) -> (name: String, description: String, body: String)? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return nil }
        var name = ""
        var description = ""
        var key: String?
        for line in lines[1..<end] {
            if let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t") {
                key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = unquote(String(line[line.index(after: colon)...]))
                switch key {
                case "name": name = value
                case "description": description = value == ">" || value == "|" || value == ">-" || value == "|-" ? "" : value
                default: break
                }
            } else if key == "description" {
                // A folded description continues on indented lines.
                let more = line.trimmingCharacters(in: .whitespaces)
                if !more.isEmpty { description += (description.isEmpty ? "" : " ") + more }
            }
        }
        let body = lines[(end + 1)...].joined(separator: "\n")
        return (name, description, body)
    }

    private static func unquote(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    /// A folder name from a skill's name: lowercase letters, digits and hyphens.
    public static func folderName(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en"))
        let pieces = folded.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let slug = pieces.joined(separator: "-")
        return slug.isEmpty ? "skill" : String(slug.prefix(64))
    }

    private static func size(of folder: URL) -> Int {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in walker {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if total > installLimit { break }
        }
        return total
    }

    private static func copyWithoutLinks(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        for item in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) {
            let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values.isSymbolicLink == true { continue }
            let target = destination.appendingPathComponent(item.lastPathComponent)
            if values.isDirectory == true {
                if item.lastPathComponent == "node_modules" || item.lastPathComponent == ".git" { continue }
                try copyWithoutLinks(from: item, to: target)
            } else {
                try manager.copyItem(at: item, to: target)
            }
        }
    }
}
