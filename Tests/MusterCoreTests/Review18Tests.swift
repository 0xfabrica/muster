import Foundation
@testable import MusterCore
import Testing

private final class DeletionRefused: SecretStore, @unchecked Sendable {
    let store = MemorySecrets()
    var answersAtOnce: Bool { true }
    func secret(for key: String) -> String? { store.secret(for: key) }
    func setSecret(_ value: String?, for key: String) throws {
        if value == nil { throw CocoaError(.fileWriteNoPermission) }
        try store.setSecret(value, for: key)
    }
}

@MainActor struct Review18Tests {
    @Test(.needsAMac) func keyDeletionCanBeRetried() throws {
        let scene = try RemoteScene(isRemote:false)
        defer { scene.cleanUp() }
        let secrets = DeletionRefused()
        let model = AppModel.offline(store:scene.store, secrets:secrets)
        let id = scene.place.id
        try model.setRemoteEndpoint(RemoteEndpoint(host:"example.invalid", port:2222, user:"muster"),for:id)
        model.removeRemoteWorkspace(id)
        let retained = secrets.secret(for:AppModel.remoteKeyName(id)) != nil
        let stillListed = model.remoteWorkspaces.contains { $0.id == id }
        #expect(!retained || stillListed)
    }
    @Test func actionReplyHasRequiredFields() async throws {
        let workspace = try RemoteWorkspace(name:"Box",root:"/workspace")
        let remote = FakeRemote { try FakeRemote.reply(to:$0, [:]) }
        let connection = RemoteConnection(workspace:workspace,transport:remote)
        await #expect(throws: RemoteError.badAnswer) { try await connection.perform(.read(path:"README")) }
    }
    @Test func rejectsInvalidLimitBeforeTransport() async throws {
        let workspace = try RemoteWorkspace(name:"Box",root:"/workspace")
        let remote = FakeRemote { try FakeRemote.reply(to:$0, [:]) }
        let connection = RemoteConnection(workspace:workspace,transport:remote)
        _ = try? await connection.perform(.command("true",timeout:601))
        #expect(remote.requests.isEmpty)
    }
}
