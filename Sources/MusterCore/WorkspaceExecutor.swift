import Foundation

/// One thing to do in a workspace, wherever it is. Paths are relative to the workspace's root, and
/// it carries no permissions and no destination: whoever runs it was made for one.
public enum WorkspaceOperation: Codable, Equatable, Sendable {
    case list(path: String)
    case find(pattern: String, path: String, limit: Int)
    case read(path: String, offset: Int, limit: Int)
    case write(path: String, content: String)
    case edit(path: String, edits: [Workspace.TextEdit])
    case search(pattern: String, path: String, glob: String?, filesOnly: Bool, context: Int)
    case git(Git.View, path: String?, ref: String?, limit: Int?)
    case command(String, timeout: TimeInterval)
    /// A command that goes on by itself in a server's workspace (ADR 0078). On a Mac those are `JobRegistry`'s.
    case job(String)
}

/// What came of it.
public struct WorkspaceOutcome: Equatable, Sendable {
    /// What the teammate reads.
    public var text: String
    /// What its card shows when that differs: an edit's changed lines.
    public var shown: String?
    /// How a command ended.
    public var command: CommandResult?

    public init(_ text: String, shown: String? = nil) {
        self.text = text
        self.shown = shown
    }

    public init(_ command: CommandResult) {
        text = command.summary
        self.command = command
    }
}

/// One step, worked out before anyone is asked about it: what will be done, and what a card shows of it.
/// The yes is for exactly this, and `id` is spent with it.
public struct PreparedStep: Codable, Equatable, Sendable {
    public let id: UUID
    public let operation: WorkspaceOperation
    /// The change it makes to a file, whole.
    public var preview: String?
    /// The request it becomes in a remote workspace.
    let wire: RemoteConnection.Operation?
    /// The file before and after, to put it back. Nil where there is no file.
    var before: String?
    var after: String?
    /// What the teammate reads when it is done, if not the usual.
    var summary: String?

    init(_ operation: WorkspaceOperation, wire: RemoteConnection.Operation? = nil) {
        id = UUID()
        self.operation = operation
        self.wire = wire
    }
}

/// Files, git and commands in one workspace. An executor is made for one destination and can only
/// act there; when it cannot, it throws, and nobody tries somewhere else.
public protocol WorkspaceExecutor: Sendable {
    func perform(_ operation: WorkspaceOperation) async throws -> WorkspaceOutcome
    /// Works the step out for a card. Changes nothing and asks nobody.
    func prepare(_ operation: WorkspaceOperation) throws -> PreparedStep
    func perform(_ step: PreparedStep) async throws -> WorkspaceOutcome
}

extension WorkspaceExecutor {
    public func prepare(_ operation: WorkspaceOperation) throws -> PreparedStep { PreparedStep(operation) }
    public func perform(_ step: PreparedStep) async throws -> WorkspaceOutcome { try await perform(step.operation) }
}

/// The folder on this Mac, with the fences of ADR 0006.
public struct LocalWorkspaceExecutor: WorkspaceExecutor {
    let space: Workspace
    /// Runs commands with the Mac's own permissions instead of Muster's profile.
    let fullAccess: Bool

    public init(space: Workspace, fullAccess: Bool) {
        self.space = space
        self.fullAccess = fullAccess
    }

    public func perform(_ operation: WorkspaceOperation) async throws -> WorkspaceOutcome {
        let space = space
        switch operation {
        case let .git(view, path, ref, limit):
            var scope: String?
            if let path, !path.trimmingCharacters(in: .whitespaces).isEmpty {
                let real = try space.resolve(path).path
                let rootPath = space.root.resolvingSymlinksInPath().standardizedFileURL.path
                scope = real == rootPath ? nil : String(real.dropFirst(rootPath.count + 1))
            }
            return WorkspaceOutcome(await Git.read(view, path: scope, ref: ref, limit: limit, in: space.root))
        case .job:
            throw DestinationError.nowhereHere
        case let .command(line, timeout):
            // Full access runs with the Mac's own permissions. Everyone else gets Muster's fence,
            // the outer one when Muster already runs inside a sandbox, and a refusal when there is
            // no sandbox at all.
            return WorkspaceOutcome(fullAccess
                ? await CommandRunner.run(line, in: space.root, timeout: timeout, sandboxed: false)
                : await CommandRunner.runFenced(line, in: space.root, timeout: timeout))
        default:
            return try await Task.detached(priority: .userInitiated) { try Self.files(operation, in: space) }.value
        }
    }

    private static func files(_ operation: WorkspaceOperation, in space: Workspace) throws -> WorkspaceOutcome {
        switch operation {
        case let .list(path):
            return WorkspaceOutcome(try space.list(path))
        case let .find(pattern, path, limit):
            return WorkspaceOutcome(try space.find(pattern, in: path, limit: limit))
        case let .read(path, offset, limit):
            return WorkspaceOutcome(try space.readSlice(path, offset: offset, limit: limit))
        case let .write(path, content):
            return WorkspaceOutcome("Saved \(try space.write(path, content)) bytes.")
        case let .edit(path, edits):
            let edit = try space.editMultiple(path, edits: edits)
            return WorkspaceOutcome(edit.summary, shown: edit.diff)
        case let .search(pattern, path, glob, filesOnly, context):
            return WorkspaceOutcome(try space.search(pattern, in: path, glob: glob, filesOnly: filesOnly, context: context))
        case .git, .command, .job:
            preconditionFailure("Git and commands run as programs, not as file work.")
        }
    }
}
