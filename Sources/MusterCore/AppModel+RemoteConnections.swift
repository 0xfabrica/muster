import Foundation

/// Setting up the way in to a remote workspace: its server, its key and the server's fingerprint
/// (ADR 0076). Only the person does this. No tool, and nothing a teammate or a server says, reaches it.
extension AppModel {
    static func remoteKeyName(_ workspaceID: UUID) -> String { "remote.\(workspaceID.uuidString).key" }

    /// Points a remote workspace at its server and makes its own key, whose public half the person
    /// adds there. Another server is another machine: its fingerprint has to be compared again.
    public func setRemoteEndpoint(_ endpoint: RemoteEndpoint, for id: UUID) throws {
        guard let workspace = remoteWorkspace(id) else { throw DestinationError.missing }
        guard workspace.endpoint != endpoint else { return }
        // Before anything changes: without a key kept there is nothing to add to the server.
        let publicLine = try workspace.publicKey ?? makeRemoteKey(for: workspace)
        changeRemoteWorkspace(id) {
            $0.endpoint = endpoint
            $0.hostKey = nil
            $0.publicKey = publicLine
            $0.keyToForget = nil
        }
    }

    /// The key the server offers now, for the person to compare with the one on the machine itself.
    public func readRemoteHostKey(for id: UUID) async throws -> RemoteHostKey {
        guard let workspace = remoteWorkspace(id) else { throw DestinationError.missing }
        guard let endpoint = workspace.endpoint else { throw RemoteError.notSetUp }
        let key = try await scanRemoteHostKey(endpoint)
        guard remoteWorkspace(id)?.endpoint == endpoint else { throw DestinationError.changed }
        return key
    }

    /// The person says this fingerprint is that machine's. `endpoint` is the one it was read from.
    public func trustRemoteHostKey(_ key: RemoteHostKey, at endpoint: RemoteEndpoint, for id: UUID) throws {
        guard let workspace = remoteWorkspace(id) else { throw DestinationError.missing }
        guard workspace.endpoint == endpoint else { throw DestinationError.changed }
        guard workspace.hostKey != key else { return }
        changeRemoteWorkspace(id) { $0.hostKey = key }
    }

    /// A new key for a remote workspace. The old one stops being used here at once; the person takes it
    /// off the server.
    public func rotateRemoteKey(for id: UUID) throws {
        guard let workspace = remoteWorkspace(id) else { throw DestinationError.missing }
        guard workspace.endpoint != nil else { throw RemoteError.notSetUp }
        let publicLine = try makeRemoteKey(for: workspace)
        changeRemoteWorkspace(id) {
            $0.publicKey = publicLine
            $0.keyToForget = nil
        }
    }

    /// Forgets the key: Muster cannot sign in to this workspace until it has a new one. It throws while
    /// the Keychain still has the old one, and can be asked again. The line on the server is the
    /// person's to take off: this does not touch it.
    public func revokeRemoteKey(for id: UUID) throws {
        guard remoteWorkspace(id) != nil else { throw DestinationError.missing }
        changeRemoteWorkspace(id) {
            $0.publicKey = nil
            $0.keyToForget = .revoked
        }
        try forgetRemoteKey(of: id)
        changeRemoteWorkspace(id) { $0.keyToForget = nil }
    }

    /// Takes a remote workspace off the list, once its key is off the Keychain. Until then this returns
    /// false, the workspace stays listed and shut with the reason in `remoteKeyProblems`, and it can
    /// be asked again. Nothing on the server changes.
    @discardableResult
    public func removeRemoteWorkspace(_ id: UUID) -> Bool {
        guard rest.remoteWorkspaces.contains(where: { $0.id == id }) else { return true }
        changeRemoteWorkspace(id) {
            $0.publicKey = nil
            $0.keyToForget = .removed
        }
        guard (try? forgetRemoteKey(of: id)) != nil else { return false }
        state.remoteWorkspaces.removeAll { $0.id == id }
        save()
        return true
    }

    /// Deletes the private half and reads back that it is gone. This run stops using it either way.
    private func forgetRemoteKey(of id: UUID) throws {
        let name = Self.remoteKeyName(id)
        secretCache[name] = ""
        do {
            try secrets.setSecret(nil, for: name)
            guard secrets.secret(for: name)?.contains("PRIVATE KEY") != true else { throw RemoteError.keyNotForgotten }
            remoteKeyProblems[id] = nil
        } catch {
            remoteKeyProblems[id] = RemoteError.keyNotForgotten.localizedDescription
            save()
            throw RemoteError.keyNotForgotten
        }
    }

    /// Signs in and checks that it is the right workspace and that it is held in. Runs nothing there.
    public func checkRemoteWorkspace(_ id: UUID) async throws {
        guard let workspace = remoteWorkspace(id) else { throw DestinationError.missing }
        let connection = try remoteConnection(to: workspace)
        try await connection.verify()
        guard remoteWorkspace(id) == workspace else { throw DestinationError.changed }
    }

    func remoteConnection(to workspace: RemoteWorkspace) throws -> RemoteConnection {
        if isServer {
            guard let transport = reachWorkspace?(workspace) else { throw RemoteError.notSetUp }
            return RemoteConnection(workspace: workspace, transport: transport)
        }
        guard workspace.keyToForget == nil else { throw RemoteError.noKey }
        guard let endpoint = workspace.endpoint else { throw RemoteError.notSetUp }
        guard let publicLine = workspace.publicKey, let secret = cachedSecret(Self.remoteKeyName(workspace.id)) else {
            throw RemoteError.noKey
        }
        guard let hostKey = workspace.hostKey else { throw RemoteError.hostKeyNotTrusted }
        return RemoteConnection(workspace: workspace, transport: makeRemoteTransport(
            OpenSSHTransport(endpoint: endpoint, hostKey: hostKey, publicLine: publicLine, privateText: { secret })
        ))
    }

    /// One that can be used or changed: not one that is only waiting for its key to be deleted.
    func remoteWorkspace(_ id: UUID) -> RemoteWorkspace? {
        rest.remoteWorkspaces.first { $0.id == id && $0.keyToForget != .removed }
    }

    private func makeRemoteKey(for workspace: RemoteWorkspace) throws -> String {
#if os(macOS)
        let pair = RemoteKeyPair(comment: "muster-\(workspace.id.uuidString.prefix(8).lowercased())")
        try rememberSecret(pair.privateText, for: Self.remoteKeyName(workspace.id))
        remoteKeyProblems[workspace.id] = nil
        return pair.publicLine
#else
        // A server signs in nowhere: its workspaces are beside it (ADR 0078).
        throw RemoteError.noKey
#endif
    }

    /// Any change to the way in is another revision: teammates there stop, and wait to be pointed again.
    private func changeRemoteWorkspace(_ id: UUID, _ change: (inout RemoteWorkspace) -> Void) {
        guard let index = rest.remoteWorkspaces.firstIndex(where: { $0.id == id }) else { return }
        change(&state.remoteWorkspaces[index])
        state.remoteWorkspaces[index].revision += 1
        stopTeammates(in: id)
        close(id)
    }

    /// Its connection was to how it was set up before.
    func close(_ id: UUID) {
        remoteAttempts[id] = nil
        remoteSessions[id] = nil
        remoteStatuses[id] = nil
    }

    /// Keeps the connection and forgets what was read over it. It is another session: a step worked out
    /// in the one before is not taken.
    func startOver(_ id: UUID) {
        guard let session = remoteSessions[id] else { return }
        remoteSessions[id] = RemoteSession(connection: session.connection, boot: session.boot, pause: pause)
    }
}
