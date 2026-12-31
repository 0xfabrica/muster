import Foundation

/// Where a teammate's tools act: this Mac, or a remote workspace (ADR 0075). It says nothing about
/// where the answer itself runs, which is always this Mac for now.
///
/// It travels with every answer and every waiting approval, and is compared whole: a destination
/// that changed in any part is another destination.
public enum Destination: Equatable, Sendable {
    case local
    case remote(RemoteDestination)
    /// What was saved is not one this Muster can read. It is kept as it was and nothing runs: a
    /// destination nobody understands is never taken for this Mac.
    case unreadable(JSONValue)
    /// Nowhere yet: a copy of a teammate that works in a remote workspace, which has one teammate. Nothing
    /// runs until the person chooses.
    case undecided

    public var isLocal: Bool { self == .local }

    public var remote: RemoteDestination? {
        if case let .remote(destination) = self { destination } else { nil }
    }
}

/// The remote workspace a teammate was pointed at, exactly as it was then.
public struct RemoteDestination: Codable, Equatable, Hashable, Sendable {
    public let workspaceID: UUID
    /// The folder on that machine. A path there, never a file URL here.
    public let root: String
    /// The workspace's settings when it was chosen; see `RemoteWorkspace.revision`.
    public let revision: Int

    public init(workspaceID: UUID, root: String, revision: Int) {
        self.workspaceID = workspaceID
        self.root = root
        self.revision = revision
    }
}

extension Destination: Codable {
    private enum Kind: String, Codable { case local, remote, undecided }

    private struct Saved: Codable {
        var kind: Kind
        var remote: RemoteDestination?
    }

    /// Never throws for a value it does not know: one teammate's damaged destination must not keep
    /// the rest of the state from opening, and must not turn into this Mac either.
    public init(from decoder: Decoder) throws {
        switch try? Saved(from: decoder) {
        case let saved? where saved.kind == .local && saved.remote == nil:
            self = .local
        case let saved? where saved.kind == .undecided && saved.remote == nil:
            self = .undecided
        case let saved?:
            if saved.kind == .remote, let remote = saved.remote, RemoteWorkspace.isUsable(root: remote.root) {
                self = .remote(remote)
            } else {
                fallthrough
            }
        default:
            self = .unreadable((try? JSONValue(from: decoder)) ?? .null)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .local: try Saved(kind: .local).encode(to: encoder)
        case let .remote(remote): try Saved(kind: .remote, remote: remote).encode(to: encoder)
        case let .unreadable(raw): try raw.encode(to: encoder)
        case .undecided: try Saved(kind: .undecided).encode(to: encoder)
        }
    }
}

extension KeyedDecodingContainer {
    /// Saved before there were destinations is this Mac. Saved as anything else, `null` included,
    /// is what `Destination` makes of it.
    func decodeDestination(forKey key: Key) throws -> Destination {
        guard contains(key) else { return .local }
        if try decodeNil(forKey: key) { return .unreadable(.null) }
        return try decode(Destination.self, forKey: key)
    }
}

/// A folder on a machine of the person's that teammates can work in. No secrets here: how Muster
/// signs in to it belongs to the Keychain.
public struct RemoteWorkspace: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public internal(set) var root: String
    /// Goes up when anything that decides where or how work runs changes. A teammate pointed at an
    /// earlier revision stops until the person points it there again.
    public internal(set) var revision: Int
    /// Its SSH server, the key that server proves itself with, and the public half of the key Muster
    /// signs in with. Nil until the person sets each up.
    public internal(set) var endpoint: RemoteEndpoint?
    public internal(set) var hostKey: RemoteHostKey?
    public internal(set) var publicKey: String?
    /// Its key was to be deleted and the Keychain has not confirmed it. The workspace is shut and stays
    /// in the list, so that there is something to try again on.
    public internal(set) var keyToForget: KeyToForget?

    public enum KeyToForget: String, Codable, Sendable { case revoked, removed }

    public init(id: UUID = UUID(), name: String, root: String) throws {
        guard Self.isUsable(root: root) else { throw DestinationError.badRoot(root) }
        self.id = id
        self.name = name
        self.root = root
        revision = 1
    }

    public var destination: RemoteDestination {
        RemoteDestination(workspaceID: id, root: root, revision: revision)
    }

    /// An absolute path below `/`, already in its plain form, with nothing in it that a terminal or
    /// a card would show as something else.
    static func isUsable(root: String) -> Bool {
        let parts = root.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count > 1 && parts[0].isEmpty
            && parts.dropFirst().allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
            && !root.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }
}

/// Reads a list one entry at a time and leaves out the ones it cannot read. A teammate pointed at
/// one that was left out finds no such workspace, and stops.
struct ReadableEntries<Entry: Decodable>: Decodable {
    var entries: [Entry]

    private struct Attempt: Decodable {
        let entry: Entry?
        init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        entries = try [Attempt](from: decoder).compactMap(\.entry)
    }
}

/// Why nothing can run where a teammate is pointed.
public enum DestinationError: Error, Equatable, LocalizedError {
    case badRoot(String)
    case unreadable
    case missing
    case changed
    case disconnected(String)
    case localFiles
    case undecided
    /// On a server, a teammate with no workspace.
    case nowhereHere
    /// A remote workspace has one teammate, and it is already this one's.
    case taken(String)
    case shared([String])

    public var errorDescription: String? {
        switch self {
        case .badRoot: "The folder must be an absolute path on the remote machine, like /home/me/project."
        case .unreadable: "Muster cannot read where this teammate works, so nothing runs. Choose its workspace again."
        case .missing: "The remote workspace this teammate works in is no longer set up, so nothing runs. Choose its workspace again."
        case .changed: "The remote workspace this teammate works in changed since it was chosen, so nothing runs. Choose it again."
        case let .disconnected(name): "\(name) is not connected, so nothing ran, there or on this Mac."
        case .nowhereHere: "This teammate has no workspace, and Muster Server runs nothing on itself."
        case .undecided: "Choose where this teammate works. The one it was copied from keeps its remote workspace, so nothing runs yet."
        case let .taken(name): "\(name) works in that remote workspace, and each has one teammate. Point \(name) somewhere else first."
        case let .shared(names): "\(names.joined(separator: " and ")) are set to work in the same remote workspace, and each has one teammate, so nothing runs there. Point all but one somewhere else."
        case .localFiles: "This teammate works in a remote workspace, which has no files on this Mac."
        }
    }
}
