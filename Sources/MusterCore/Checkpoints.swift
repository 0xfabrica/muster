import Foundation
#if os(macOS)
import CryptoKit
#endif

/// A file as it was before a teammate's step changed it (ADR 0041).
public struct Checkpoint: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let agentID: UUID
    /// Inside the workspace, resolved before it was recorded.
    public let path: String
    /// The workspace it belongs to, so a restore never lands in another folder.
    public let root: String
    public let existed: Bool
    public let createdAt: Date
    /// The card of the step that made the change.
    public let messageID: UUID?
    /// How many bytes it kept.
    public var size: Int
    /// A fingerprint of what the step left, to tell whether the file changed since.
    public var after: String?
    /// The remote workspace it belongs to. Its file is there, and both texts are kept here.
    public var destination: RemoteDestination?
}

public enum CheckpointError: Error, Equatable, LocalizedError {
    case gone
    case tooLarge(String)
    case movedOn(String)

    public var errorDescription: String? {
        switch self {
        case .gone: "That step is too old to restore."
        case let .tooLarge(path): "\(path) is over 25 MB, too large to keep a copy of."
        case let .movedOn(path): "\(path) was in a folder this teammate no longer works in."
        }
    }
}

/// Keeps the previous version of every file a teammate writes or edits, so the person can put it
/// back (ADR 0041). One folder per teammate: an index, newest last, and a file per checkpoint.
/// It is data on disk, never in `state.json`.
public struct CheckpointStore: Sendable {
    public let root: URL
    public static let perTeammate = 100
    public static let totalBytes = 200_000_000
    public static let largestFile = 25_000_000

    public init(root: URL) {
        self.root = root
    }

    public struct Restored: Sendable, Equatable {
        public let path: String
        /// The file had changed since the step: what changed after it was replaced too.
        public let changedSince: Bool
        /// The state just before the restore, so it can be undone.
        public let undo: Checkpoint
    }

    /// Records `path` as it is now, before a step changes it. Throws, recording nothing, for a path
    /// outside the workspace or a file over the size limit.
    @discardableResult
    public func record(before path: String, in space: Workspace, agentID: UUID, messageID: UUID?, now: Date = .now) throws -> Checkpoint {
        let file = try space.writable(path)
        let relative = Self.relative(file, in: space)
        let existed = FileManager.default.fileExists(atPath: file.path)
        let data = existed ? try Data(contentsOf: file) : Data()
        guard data.count <= Self.largestFile else { throw CheckpointError.tooLarge(relative) }
        let checkpoint = Checkpoint(
            id: UUID(), agentID: agentID, path: relative, root: Self.rootPath(of: space), existed: existed,
            createdAt: now, messageID: messageID, size: data.count
        )
        let folder = folder(for: agentID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if existed { try data.write(to: folder.appendingPathComponent(checkpoint.id.uuidString), options: .atomic) }
        var index = load(agentID)
        index.append(checkpoint)
        try save(index, for: agentID)
        prune()
        return checkpoint
    }

    /// Records a change made in a remote workspace, from the texts its card showed.
    func record(
        _ path: String, before: String?, after: String, at place: RemoteDestination, agentID: UUID, messageID: UUID, now: Date
    ) throws {
        var checkpoint = Checkpoint(
            id: UUID(), agentID: agentID, path: path, root: place.root, existed: before != nil, createdAt: now,
            messageID: messageID, size: (before?.utf8.count ?? 0) + after.utf8.count
        )
        checkpoint.destination = place
        checkpoint.after = RemoteConnection.version(of: after)
        let folder = folder(for: agentID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let before { try Data(before.utf8).write(to: folder.appendingPathComponent(checkpoint.id.uuidString), options: .atomic) }
        try Data(after.utf8).write(to: folder.appendingPathComponent(checkpoint.id.uuidString + ".after"), options: .atomic)
        try save(load(agentID) + [checkpoint], for: agentID)
        prune()
    }

    /// The file before and after a change made in a remote workspace.
    func texts(of checkpoint: Checkpoint) throws -> (before: String?, after: String) {
        let file = folder(for: checkpoint.agentID).appendingPathComponent(checkpoint.id.uuidString)
        guard let after = try? String(contentsOf: file.appendingPathExtension("after"), encoding: .utf8),
              RemoteConnection.version(of: after) == checkpoint.after else { throw CheckpointError.gone }
        return (checkpoint.existed ? try String(contentsOf: file, encoding: .utf8) : nil, after)
    }

    /// Notes what the step left, once it has written.
    public func settle(_ id: UUID, agentID: UUID, in space: Workspace) {
        var index = load(agentID)
        guard let row = index.firstIndex(where: { $0.id == id }),
              let file = try? space.resolve(index[row].path) else { return }
        index[row].after = Self.fingerprint(of: file)
        try? save(index, for: agentID)
    }

    /// The step failed and changed nothing: its checkpoint is not worth a slot.
    public func discard(_ id: UUID, agentID: UUID) {
        let index = load(agentID)
        guard let checkpoint = index.first(where: { $0.id == id }) else { return }
        remove(checkpoint)
        try? save(index.filter { $0.id != id }, for: agentID)
    }

    public func checkpoint(for messageID: UUID, agentID: UUID) -> Checkpoint? {
        load(agentID).last { $0.messageID == messageID }
    }

    /// Every checkpoint's card, by teammate, for the interface.
    public func messageIDs() -> [UUID: Set<UUID>] {
        var all: [UUID: Set<UUID>] = [:]
        for agentID in agents() { all[agentID] = Set(load(agentID).compactMap(\.messageID)) }
        return all
    }

    /// Puts the file back as the checkpoint kept it, through the workspace's own write rules.
    /// First keeps the file as it is now, under `undoMessageID`, so the restore can be undone.
    public func restore(_ id: UUID, agentID: UUID, in space: Workspace, undoMessageID: UUID, now: Date = .now) throws -> Restored {
        guard let checkpoint = load(agentID).first(where: { $0.id == id }) else { throw CheckpointError.gone }
        guard checkpoint.destination == nil, checkpoint.root == Self.rootPath(of: space) else { throw CheckpointError.movedOn(checkpoint.path) }
        let file = try space.writable(checkpoint.path)
        let changedSince = checkpoint.after.map { $0 != Self.fingerprint(of: file) } ?? false
        // Read the kept copy before recording the undo, whose pruning may drop this checkpoint.
        let kept = checkpoint.existed
            ? try Data(contentsOf: folder(for: agentID).appendingPathComponent(checkpoint.id.uuidString))
            : nil
        let undo = try record(before: checkpoint.path, in: space, agentID: agentID, messageID: undoMessageID, now: now)
        if let data = kept {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        settle(undo.id, agentID: agentID, in: space)
        return Restored(path: checkpoint.path, changedSince: changedSince, undo: undo)
    }

    /// Keeps the newest 100 per teammate and 200 MB in all, dropping the oldest first.
    public func prune() {
        var everyone: [Checkpoint] = []
        for agentID in agents() {
            var index = load(agentID)
            if index.count > Self.perTeammate {
                let old = index.prefix(index.count - Self.perTeammate)
                for checkpoint in old { remove(checkpoint) }
                index.removeFirst(old.count)
                try? save(index, for: agentID)
            }
            everyone += index
        }
        var total = everyone.reduce(0) { $0 + $1.size }
        guard total > Self.totalBytes else { return }
        var dropped: Set<UUID> = []
        for checkpoint in everyone.sorted(by: { $0.createdAt < $1.createdAt }) where total > Self.totalBytes {
            remove(checkpoint)
            dropped.insert(checkpoint.id)
            total -= checkpoint.size
        }
        for agentID in agents() {
            try? save(load(agentID).filter { !dropped.contains($0.id) }, for: agentID)
        }
    }

    /// A teammate was deleted: its checkpoints go with it.
    public func forget(_ agentID: UUID) {
        try? FileManager.default.removeItem(at: folder(for: agentID))
    }

    private func remove(_ checkpoint: Checkpoint) {
        let file = folder(for: checkpoint.agentID).appendingPathComponent(checkpoint.id.uuidString)
        try? FileManager.default.removeItem(at: file)
        if checkpoint.destination != nil { try? FileManager.default.removeItem(at: file.appendingPathExtension("after")) }
    }

    private func folder(for agentID: UUID) -> URL {
        root.appendingPathComponent(agentID.uuidString, isDirectory: true)
    }

    private func agents() -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap(UUID.init(uuidString:))
    }

    func load(_ agentID: UUID) -> [Checkpoint] {
        guard let data = try? Data(contentsOf: folder(for: agentID).appendingPathComponent("index.json")) else { return [] }
        return (try? Self.decoder.decode([Checkpoint].self, from: data)) ?? []
    }

    private func save(_ index: [Checkpoint], for agentID: UUID) throws {
        try FileManager.default.createDirectory(at: folder(for: agentID), withIntermediateDirectories: true)
        try Self.encoder.encode(index).write(to: folder(for: agentID).appendingPathComponent("index.json"), options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func rootPath(of space: Workspace) -> String {
        space.root.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func relative(_ file: URL, in space: Workspace) -> String {
        let root = rootPath(of: space)
        return String(file.path.dropFirst(root.count).drop { $0 == "/" })
    }

    /// Nil when the file is not there.
    static func fingerprint(of file: URL) -> String? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
