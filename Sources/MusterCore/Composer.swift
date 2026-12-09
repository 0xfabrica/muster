import Foundation

/// A built-in quick action invoked with `/` in the composer instead of sending a message.
public enum SlashCommand: String, CaseIterable, Codable, Hashable, Sendable {
    case compact
    case retry
    case synthesize
    case review
    case copy
    case export
    case clear

    public var insert: String { "/" + rawValue }

    public var title: String {
        switch self {
        case .compact: "/compact"
        case .retry: "/retry"
        case .synthesize: "/synthesize"
        case .review: "/review"
        case .copy: "/copy"
        case .export: "/export"
        case .clear: "/clear"
        }
    }

    public var detail: String {
        switch self {
        case .compact: "Summarize older context locally (0 tokens)"
        case .retry: "Try the last reply again"
        case .synthesize: "Consolidate agreements & prioritized fixes"
        case .review: "Load a GitHub PR into this room"
        case .copy: "Copy conversation as Markdown"
        case .export: "Save conversation as a Markdown file"
        case .clear: "Clear messages (memories stay)"
        }
    }

    public var symbol: String {
        switch self {
        case .compact: "arrow.down.right.and.arrow.up.left"
        case .retry: "arrow.clockwise"
        case .synthesize: "sparkles.rectangle.stack"
        case .review: "arrow.triangle.pull"
        case .copy: "doc.on.doc"
        case .export: "square.and.arrow.up"
        case .clear: "trash"
        }
    }
}

/// Something picked from the message field's @ or / menu, carried with the message.
public enum Reference: Codable, Hashable, Sendable {
    static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "webp"]

    /// A file that is a picture, by its extension.
    public var isPicture: Bool {
        if case let .file(_, path) = self { Self.pictureExtensions.contains((path as NSString).pathExtension.lowercased()) } else { false }
    }

    /// @Name: a teammate.
    case teammate(UUID)
    /// @file: a file in a teammate's workspace, attached to the message.
    case file(agentID: UUID, path: String)
    /// /skill: its instructions, loaded for this message.
    case skill(String)
    /// /connector: lent to the teammate for this message only.
    case connector(UUID)
    /// /command: a built-in conversation action run immediately instead of sent to the model.
    case slashCommand(SlashCommand)
}

/// The word being typed when it starts with @ or /, which opens the menu.
public struct ComposerToken: Equatable, Sendable {
    public enum Trigger: Equatable, Sendable { case mention, command }

    public var trigger: Trigger
    public var query: String

    /// The last word of the text, if it starts with @ or / at the start of a word and the
    /// person has not typed a space after it yet.
    public static func current(in text: String) -> ComposerToken? {
        guard let last = lastWord(in: text) else { return nil }
        let word = String(text[last])
        guard let mark = word.first else { return nil }
        let trigger: Trigger
        switch mark {
        case "@": trigger = .mention
        case "/": trigger = .command
        default: return nil
        }
        let query = String(word.dropFirst())
        // "/" only opens the menu as a command, never inside a path like a/b or @x/y.
        guard !query.contains("@"), !query.contains("/") else { return nil }
        return ComposerToken(trigger: trigger, query: query)
    }

    /// The text with the word being typed swapped for `insert` and a space after it.
    public static func replacing(in text: String, with insert: String) -> String {
        guard let last = lastWord(in: text) else { return text + insert + " " }
        return text.replacingCharacters(in: last, with: insert + " ")
    }

    private static func lastWord(in text: String) -> Range<String.Index>? {
        guard let last = text.last, !last.isWhitespace else { return nil }
        let start = text.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        return start..<text.endIndex
    }
}

/// One row in the @ or / menu.
public struct Suggestion: Identifiable, Equatable, Sendable {
    public var reference: Reference
    public var title: String
    public var detail: String
    /// What replaces the typed word: "@Rentals", "@villa-olivar.md", "/stripe".
    public var insert: String

    public var id: Reference { reference }

    public init(reference: Reference, title: String, detail: String, insert: String) {
        self.reference = reference
        self.title = title
        self.detail = detail
        self.insert = insert
    }
}

/// Where the person is typing.
public enum ComposerPlace: Equatable, Sendable {
    case chat(UUID)
    case room(UUID)
}

extension AppModel {
    /// Most rows the menu offers at once.
    public static let suggestionLimit = 8
    /// Longest attached file, in characters.
    public static let attachmentLimit = 12_000

    /// What the @ or / menu offers for the word being typed, best matches first.
    public func suggestions(for text: String, in place: ComposerPlace) -> [Suggestion] {
        guard let token = ComposerToken.current(in: text) else { return [] }
        let needle = token.query.lowercased()
        func matches(_ values: String...) -> Bool {
            needle.isEmpty || values.contains { $0.lowercased().contains(needle) }
        }

        var found: [Suggestion] = []
        switch token.trigger {
        case .mention:
            let people: [Agent] = switch place {
            case let .chat(id): agents.filter { $0.id != id }
            case let .room(id): room(id)?.memberIDs.compactMap { agent($0) } ?? []
            }
            found += people.filter { matches($0.name, $0.role) }.map {
                Suggestion(reference: .teammate($0.id), title: $0.name, detail: $0.role, insert: "@" + $0.name)
            }
            found += teamFiles().filter { matches($0.path) }.map { file in
                let name = (file.path as NSString).lastPathComponent
                let folder = (file.path as NSString).deletingLastPathComponent
                let owner = agent(file.agentID)?.name ?? "Workspace"
                return Suggestion(
                    reference: .file(agentID: file.agentID, path: file.path),
                    title: name,
                    detail: folder.isEmpty ? owner : "\(owner) · \(folder)",
                    insert: "@" + name.replacingOccurrences(of: " ", with: "-")
                )
            }
        case .command:
            found += skills.filter { matches($0.id, $0.name, $0.summary) }.map {
                Suggestion(reference: .skill($0.id), title: $0.name, detail: $0.summary, insert: "/" + $0.id)
            }
            found += availableSlashCommands(in: place)
                .filter { matches($0.rawValue, $0.title, $0.detail) }
                .map { Suggestion(reference: .slashCommand($0), title: $0.title, detail: $0.detail, insert: $0.insert) }
        }
        return Array(found.prefix(Self.suggestionLimit))
    }

    /// Built-in slash actions currently available in this chat or room.
    public func availableSlashCommands(in place: ComposerPlace) -> [SlashCommand] {
        switch place {
        case let .chat(id):
            let hasMessages = !messages(for: id).isEmpty
            let busy = isStreaming(id)
            var commands: [SlashCommand] = []
            if canRegenerateLastReply(in: id) { commands.append(.retry) }
            if hasMessages && !busy { commands.append(.compact) }
            if hasMessages { commands.append(contentsOf: [.copy, .export, .clear]) }
            return commands
        case let .room(id):
            let hasMessages = !(room(id)?.messages.isEmpty ?? true)
            let busy = isBusy(room: id)
            var commands: [SlashCommand] = []
            if canSynthesizeRoom(id) { commands.append(.synthesize) }
            if !busy { commands.append(.review) }
            if hasMessages && !busy { commands.append(.compact) }
            if hasMessages { commands.append(contentsOf: [.copy, .export, .clear]) }
            return commands
        }
    }

    /// Returns a built-in slash command when the typed message is solely that command (e.g. `/compact`).
    public func matchingSlashCommand(for text: String, in place: ComposerPlace) -> SlashCommand? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("/") else { return nil }
        return availableSlashCommands(in: place).first { $0.insert == trimmed }
    }

    /// Copies a file from the Mac into the teammate's workspace, under Attachments, so it can
    /// travel with a message. Never overwrites: a second "report.csv" becomes "report 2.csv".
    public func importFile(_ source: URL, for agentID: UUID) throws -> Reference {
        let target = try attachmentURL(named: source.lastPathComponent, for: agentID)
        try FileManager.default.copyItem(at: source, to: target)
        return .file(agentID: agentID, path: "Attachments/" + target.lastPathComponent)
    }

    /// A picture pasted into the message field, saved as a PNG under Attachments.
    public func importPastedImage(_ png: Data, for agentID: UUID, at date: Date = .now) throws -> Reference {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let target = try attachmentURL(named: "Pasted image \(format.string(from: date)).png", for: agentID)
        try png.write(to: target)
        return .file(agentID: agentID, path: "Attachments/" + target.lastPathComponent)
    }

    /// A free name in the teammate's Attachments folder: "report.csv", then "report 2.csv".
    private func attachmentURL(named original: String, for agentID: UUID) throws -> URL {
        let space = workspace(for: agentID)
        try space.prepare()
        let folder = space.root.appendingPathComponent("Attachments")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = (original as NSString).deletingPathExtension
        let ext = (original as NSString).pathExtension
        var name = original
        var copy = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = ext.isEmpty ? "\(stem) \(copy)" : "\(stem) \(copy).\(ext)"
            copy += 1
        }
        return folder.appendingPathComponent(name)
    }

    /// Every file in the crew's workspaces, most recently changed first.
    public func teamFiles(limit: Int = 200) -> [(agentID: UUID, path: String)] {
        var files: [(agentID: UUID, path: String, date: Date)] = []
        for agent in agents {
            let root = workspace(for: agent.id).root.standardizedFileURL
            for url in recentFiles(of: agent.id, limit: limit) {
                let path = url.standardizedFileURL.path.replacingOccurrences(of: root.path + "/", with: "")
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                files.append((agent.id, path, date))
            }
        }
        return files.sorted { $0.date > $1.date }.prefix(limit).map { ($0.agentID, $0.path) }
    }

    /// The text that travels with a message for its references: attached files, loaded skills,
    /// mentioned teammates. Nil when there is nothing to add.
    /// Where a file reference lives on disk, if it is still there.
    public func fileURL(for reference: Reference) -> URL? {
        guard case let .file(owner, path) = reference, let url = try? workspace(for: owner).resolve(path),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func context(for references: [Reference], from agentID: UUID?) -> String? {
        var parts: [String] = []
        for reference in references {
            switch reference {
            case .file where reference.isPicture:
                // Shown to the model, or named, when the turn is built (`showPictures`).
                continue
            case let .file(owner, path):
                guard let whole = try? workspace(for: owner).read(path, limit: Self.attachmentLimit * 4) else { continue }
                let text = Retention.headTail(whole, limit: Self.attachmentLimit)
                let name = agent(owner)?.name ?? "Workspace"
                parts.append("Attached file \(name)/\(path):\n```\n\(text)\n```")
            case let .skill(id):
                guard let skill = skillLibrary.skill(id), let text = skillLibrary.instructions(for: skill.id) else { continue }
                parts.append("\(userName) loaded the skill \(skill.name) for this message. Follow it:\n\(text)")
            case let .teammate(id):
                // In a room the mention already passes the floor; in a chat it asks for a handoff.
                guard let agentID, id != agentID, let mentioned = agent(id) else { continue }
                parts.append("\(userName) mentions \(mentioned.name); ask them with ask_teammate if they can help.")
            case .connector, .slashCommand:
                continue
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}
