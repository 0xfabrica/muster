import Foundation

/// What the owner writes for Muster Server: one owner, one provider, and the workspaces its teammates work in
/// (ADR 0078). It holds no secret, only where to read it. Nothing here comes from a Mac by itself.
public struct ServerConfiguration: Codable, Equatable, Sendable {
    public struct Provider: Codable, Equatable, Sendable {
        public var name: String
        public var url: URL
        public var model: String
        /// The file with its key. Nobody but the server's user may read it.
        public var keyFile: String
        /// For a provider on a private network of its own. The key travels in the clear.
        public var allowsPlainHTTP: Bool?
    }

    public struct Workspace: Codable, Equatable, Sendable {
        /// The one its container was started with (`MUSTER_ENVIRONMENT`).
        public var id: UUID
        public var name: String
        public var root: String
        public var socket: String
    }

    public struct Teammate: Codable, Equatable, Sendable {
        public enum Reads: String, Codable, Sendable {
            case ask
            /// Its reads in its own workspace need no card. What changes something always does.
            case free
        }

        public var id: UUID
        public var name: String
        public var role: String?
        public var instructions: String?
        public var workspace: UUID
        public var reads: Reads?
    }

    public var owner: String
    /// The folder the server keeps everything in.
    public var data: String
    /// Where it listens for its owner: a socket only its own user can open. It listens nowhere else.
    public var control: String
    public var provider: Provider
    public var workspaces: [Workspace]
    public var teammates: [Teammate]
    /// How long a card waits for an answer. 24 when it is left out.
    public var approvalHours: Double?

    /// Always the same for the same configuration, so a restart finds the same provider.
    static let providerID = UUID(uuidString: "5E2FE200-0000-4000-8000-000000000001")!

    public static func read(_ file: String) throws -> ServerConfiguration {
        let data: Data
        do { data = try Data(contentsOf: URL(fileURLWithPath: file)) } catch { throw ServerProblem("Cannot read \(file).") }
        let configuration: ServerConfiguration
        do {
            configuration = try JSONDecoder().decode(ServerConfiguration.self, from: data)
        } catch let DecodingError.keyNotFound(key, _) {
            throw ServerProblem("\(file) does not say `\(key.stringValue)`.")
        } catch let DecodingError.typeMismatch(_, context), let DecodingError.dataCorrupted(context), let DecodingError.valueNotFound(_, context) {
            let place = context.codingPath.map(\.stringValue).joined(separator: ".")
            throw ServerProblem("\(file) has something else where `\(place)` should be.")
        }
        try configuration.check()
        return configuration
    }

    func check() throws {
        func not(_ bad: Bool, _ why: String) throws { if bad { throw ServerProblem(why) } }
        try not(owner.trimmingCharacters(in: .whitespaces).isEmpty, "Say who the owner is.")
        try not(!data.hasPrefix("/") || !control.hasPrefix("/"), "`data` and `control` have to be whole paths.")
        let scheme = provider.url.scheme?.lowercased()
        try not(scheme != "https" && !(scheme == "http" && provider.allowsPlainHTTP == true), "The provider has to be reached over https.")
        try not(provider.model.isEmpty, "Say which model the provider should use.")
        try not(workspaces.isEmpty || teammates.isEmpty, "There has to be a workspace and a teammate in it.")
        try not(Set(workspaces.map(\.id)).count != workspaces.count, "Two workspaces have the same id.")
        try not(Set(workspaces.map(\.socket)).count != workspaces.count, "Two workspaces have the same socket.")
        try not(Set(teammates.map(\.id)).count != teammates.count, "Two teammates have the same id.")
        try not(Set(teammates.map { $0.name.lowercased() }).count != teammates.count, "Two teammates have the same name.")
        for workspace in workspaces {
            try not(!RemoteWorkspace.isUsable(root: workspace.root), "\(workspace.root) cannot be a workspace's folder.")
            try not(teammates.count { $0.workspace == workspace.id } > 1, "\(workspace.name) has two teammates, and each workspace has one.")
        }
        for teammate in teammates {
            try not(teammate.name.trimmingCharacters(in: .whitespaces).isEmpty, "A teammate has no name.")
            try not(!workspaces.contains { $0.id == teammate.workspace }, "\(teammate.name) is in a workspace that is not here.")
        }
        try not(approvalHours.map { !($0 > 0 && $0 <= 24 * 30) } ?? false, "`approvalHours` goes from a moment to 720.")
    }

    /// The saved state as this configuration has it. What it no longer names stays, stopped, with its chat.
    func applied(to saved: AppState?, clock: Date) throws -> AppState {
        let config = ProviderConfig(id: Self.providerID, name: provider.name, baseURL: provider.url, defaultModel: provider.model)
        var state = saved ?? AppState(providers: [config], agents: [])
        state.providers = [config]
        state.userName = owner
        if state.server == nil { state.server = ServerRecord() }
        state.fillSentSteps(at: clock)
        state.remoteWorkspaces = try workspaces.map { wanted in
            var workspace = try RemoteWorkspace(id: wanted.id, name: wanted.name, root: wanted.root)
            if let old = state.remoteWorkspaces.first(where: { $0.id == wanted.id }) {
                // In another folder it is another place: a card from before is not for this one.
                workspace.revision = old.root == wanted.root ? old.revision : old.revision + 1
            }
            return workspace
        }
        for wanted in teammates {
            let place = Destination.remote(state.remoteWorkspaces.first { $0.id == wanted.workspace }!.destination)
            var agent = state.agents.first { $0.id == wanted.id }
                ?? Agent(id: wanted.id, name: wanted.name, providerID: config.id, model: provider.model)
            (agent.name, agent.role, agent.instructions) = (wanted.name, wanted.role ?? "", wanted.instructions ?? "")
            (agent.providerID, agent.model, agent.destination) = (config.id, provider.model, place)
            (agent.backupProviderID, agent.fullAccess, agent.trustsWeb, agent.connectors) = (nil, false, false, [])
            if let index = state.agents.firstIndex(where: { $0.id == wanted.id }) { state.agents[index] = agent } else { state.agents.append(agent) }
        }
        let known = Set(teammates.map(\.id))
        for index in state.agents.indices where !known.contains(state.agents[index].id) { state.agents[index].destination = .undecided }
        state.server!.readsFreely = Set(teammates.filter { $0.reads == .free }.map(\.id))
        return state
    }
}

/// The server's secrets: files its owner puts there, outside the repository and the data. It reads them and never
/// writes one, and nothing brings any from a Mac's Keychain.
struct FileSecretStore: SecretStore {
    let files: [String: String]
    var answersAtOnce: Bool { true }

    func secret(for key: String) -> String? { files[key].flatMap { try? Self.read($0) } }
    func setSecret(_ value: String?, for key: String) throws { throw ServerProblem("The server's secrets are changed in their files.") }

    /// Refuses one that others on the machine could read.
    static func read(_ file: String) throws -> String {
        let fd = open(file, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw ServerProblem("Cannot read the secret in \(file).") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ServerProblem("\(file) is not a file.") }
        guard info.st_mode & 0o077 == 0 else { throw ServerProblem("Others can read \(file). Make it readable by the server's user alone (chmod 400).") }
        let text = String(decoding: try handle.read(upToCount: 16_384) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ServerProblem("\(file) is empty.") }
        return text
    }
}
