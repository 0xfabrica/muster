import Foundation
@testable import MusterCore
import Testing

/// Muster's transport against a real OpenSSH server on this Mac, with throwaway keys and folders:
/// ./scripts/test-ssh.sh. It shows how a connection is made, refused and lost. It cannot show Linux
/// isolation, which this Mac does not have; that is scripts/remote-lab.py.
@Suite("Real SSH on this Mac", .serialized, .enabled(if: ProcessInfo.processInfo.environment["MUSTER_SSH"] != nil))
struct RemoteSSHTests {
    @Test func filesAndCommandsGoThere() async throws {
        let server = try SSHServer()
        defer { server.stop() }
        let connection = server.connection()
        let text = "línea ñ\n" + String(repeating: "x", count: 1_500_000)
        let wrote = try await connection.ask(.write(path: "mi carpeta/ñ.txt", content: text))
        let read = try await connection.ask(.read(path: "mi carpeta/ñ.txt"))
        // Compared apart: showing how two long texts differ takes minutes.
        let same = read.text == text
        #expect(same, "\(read.text?.utf8.count ?? -1) of \(text.utf8.count) bytes")
        #expect(read.version == wrote.version)
        #expect(try await connection.ask(.list(path: "")).entries?.map(\.name) == ["mi carpeta"])
        let ran = try await connection.ask(.command("pwd; echo bad >&2; exit 3", timeout: 10))
        #expect(ran.output == "\(server.root)\nbad\n")
        #expect(ran.exitCode == 3)
        await #expect(throws: RemoteError.remote(code: "outside", message: "The path is outside the workspace.")) {
            try await connection.ask(.read(path: "/etc/passwd"))
        }
        server.expectNothingLeft()
    }

    /// The real facts of this Mac: no container, so not a word gets done.
    @Test func thisMacIsNotAnIsolatedWorkspace() async throws {
        let server = try SSHServer(isolated: false)
        defer { server.stop() }
        await #expect { try await server.connection().verify() } throws: {
            if case let .notIsolated(problems)? = $0 as? RemoteError { problems.count > 5 } else { false }
        }
        await #expect { try await server.connection().ask(.command("touch ran", timeout: 5)) } throws: {
            if case .remote(code: "isolation", _)? = $0 as? RemoteError { true } else { false }
        }
        #expect(!FileManager.default.fileExists(atPath: server.root + "/ran"))
    }

    @Test func anotherHostKeyIsRefusedBeforeSigningIn() async throws {
        let server = try SSHServer()
        defer { server.stop() }
        let other = try #require(RemoteHostKey(line: RemoteKeyPair(comment: "other").publicLine))
        await #expect(throws: RemoteError.hostKeyChanged) { try await server.connection(hostKey: other).ask(.list(path: "")) }
        #expect(server.log.contains("Connection"))
        #expect(!server.log.contains("publickey"))
        server.expectNothingLeft()
    }

    @Test func aRevokedKeyIsRefusedFromTheNextRequest() async throws {
        let server = try SSHServer()
        defer { server.stop() }
        _ = try await server.connection().ask(.list(path: ""))
        try server.authorize("")
        await #expect(throws: RemoteError.refused) { try await server.connection().ask(.command("touch ran", timeout: 5)) }
        #expect(!FileManager.default.fileExists(atPath: server.root + "/ran"))
        server.expectNothingLeft()
    }

    @Test func oneKeyOpensOneWorkspace() async throws {
        let (a, b) = (try SSHServer(), try SSHServer())
        defer { a.stop(); b.stop() }
        await #expect(throws: RemoteError.refused) {
            try await b.connection(keys: a.keys).ask(.list(path: ""))
        }
        // Even let in by mistake, it is told apart.
        try b.authorize(a.keys.publicLine)
        await #expect(throws: RemoteError.wrongWorkspace) {
            try await b.connection(keys: a.keys, workspace: a.workspace).ask(.list(path: ""))
        }
    }

    @Test func nobodyThereAndNobodyAnsweringEndSoon() async throws {
        let server = try SSHServer()
        let connection = server.connection()
        server.stop()
        await #expect(throws: RemoteError.unreachable) { try await connection.ask(.list(path: "")) }

        // Takes the call and never says a word.
        let silent = try SilentServer()
        defer { silent.stop() }
        let transport = OpenSSHTransport(
            endpoint: try RemoteEndpoint(host: "127.0.0.1", port: silent.port, user: "muster"), hostKey: server.hostKey,
            publicLine: server.keys.publicLine, privateText: { server.keys.privateText }
        )
        let before = Date()
        await #expect(throws: RemoteError.timedOut) { _ = try await transport.exchange(Data("{}".utf8), timeout: 2) }
        #expect(Date().timeIntervalSince(before) < 6)
        server.expectNothingLeft()
    }

    @Test func aServerLostHalfwayIsSaidAndNotTriedAgain() async throws {
        let server = try SSHServer()
        defer { server.stop() }
        let connection = server.connection()
        let running = Task { try await connection.ask(.command("echo x >> count; sleep 20", timeout: 30)) }
        await until { FileManager.default.fileExists(atPath: server.root + "/count") }
        server.stop()
        await #expect(throws: RemoteError.dropped) { try await running.value }
        #expect(try String(contentsOfFile: server.root + "/count", encoding: .utf8) == "x\n")
        server.expectNothingLeft()
    }

    @Test func stoppingHereStopsItThere() async throws {
        let server = try SSHServer()
        defer { server.stop() }
        let connection = server.connection()
        let running = Task { try await connection.ask(.command("touch started; sleep 2; touch late", timeout: 30)) }
        await until { FileManager.default.fileExists(atPath: server.root + "/started") }
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        try await Task.sleep(for: .seconds(2.5))
        #expect(!FileManager.default.fileExists(atPath: server.root + "/late"))
        server.expectNothingLeft()
    }

    @Test func thePrivateKeyIsNeverInAnArgumentOrAFile() async throws {
        let server = try SSHServer()
        defer { server.stop() }
        let connection = server.connection()
        // It runs until everything has been looked at: finding its folder among all the temporary ones can take a second.
        let running = Task { try await connection.ask(.command("touch started; until [ -e seen ]; do sleep 0.05; done", timeout: 30)) }
        defer { running.cancel() }
        await until { FileManager.default.fileExists(atPath: server.root + "/started") }
        let secret = server.keys.privateText.split(separator: "\n").filter { $0.count > 40 && !$0.hasPrefix("-") }
        let processes = try SSHServer.run("/bin/ps", ["-axwwEo", "command"])
        let folder = try #require(SSHServer.folders().first)
        var files = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) where name != "agent" {
            let text = try String(contentsOfFile: folder + "/" + name, encoding: .utf8)
            #expect(!text.contains("PRIVATE"))
            for line in secret { #expect(!text.contains(line)) }
            files += 1
        }
        #expect(files == 3)
        #expect(processes.contains(folder + "/known"))
        for line in secret { #expect(!processes.contains(line)) }
        #expect(try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int == 0o700)
        #expect(FileManager.default.createFile(atPath: server.root + "/seen", contents: nil))
        _ = try await running.value
        server.expectNothingLeft()
    }

    @Test func theFingerprintReadIsTheServers() async throws {
        let server = try SSHServer()
        #expect(try await OpenSSHTransport.scan(server.endpoint) == server.hostKey)
        server.stop()
        await #expect(throws: RemoteError.unreachable) { _ = try await OpenSSHTransport.scan(server.endpoint) }
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
}

extension RemoteConnection {
    /// As `perform`, for a test that does not care which run of the workspace answers.
    func ask(_ operation: Operation) async throws -> Result { try await perform(operation, boot: hello().boot) }
}

/// Muster itself against the Linux lab: `MUSTER_LAB=<lab.json> ./scripts/test-ssh.sh`, with the file
/// that `scripts/remote-lab.py up` names. The lab's own tests are the ones that attack it.
@Suite("Muster and the Linux lab", .serialized, .enabled(if: ProcessInfo.processInfo.environment["MUSTER_LAB"] != nil))
struct RemoteLabTests {
    private struct Place: Decodable {
        let environment, root, host, user, hostKey, publicKey, key: String
        let port: Int

        func connection(to other: Place? = nil) throws -> RemoteConnection {
            let place = other ?? self
            let id = try #require(UUID(uuidString: environment)), secret = try String(contentsOfFile: key, encoding: .utf8)
            return RemoteConnection(
                workspace: try RemoteWorkspace(id: id, name: "Lab", root: root),
                transport: OpenSSHTransport(
                    endpoint: try RemoteEndpoint(host: place.host, port: place.port, user: place.user),
                    hostKey: try #require(RemoteHostKey(line: place.hostKey)), publicLine: publicKey, privateText: { secret }
                )
            )
        }
    }

    private func places() throws -> [String: Place] {
        let file = try #require(ProcessInfo.processInfo.environment["MUSTER_LAB"])
        return try JSONDecoder().decode([String: Place].self, from: Data(contentsOf: URL(fileURLWithPath: file)))
    }

    @Test func aWorkspaceSetUpByTheRecipeIsAccepted() async throws {
        for (name, place) in try places() where ["a", "b"].contains(name) {
            let connection = try place.connection()
            try await connection.verify()
            _ = try await connection.ask(.write(path: "de Muster/ñ.txt", content: name))
            #expect(try await connection.ask(.read(path: "de Muster/ñ.txt")).text == name)
            let ran = try await connection.ask(.command("id -u; rm -r 'de Muster'; exit 4", timeout: 10))
            #expect(ran.output == "10002\n")
            #expect(ran.exitCode == 4)
        }
    }

    @Test func oneWorkspacesKeyIsRefusedByTheOther() async throws {
        let places = try places()
        let (a, b) = (try #require(places["a"]), try #require(places["b"]))
        await #expect(throws: RemoteError.refused) { try await a.connection(to: b).verify() }
    }

    /// The whole of it with nothing made up but the brain: Muster, SSH, the containers and a teammate that
    /// reads, changes, tests, looks at the diff and puts it back, with the line cut in the middle.
    @Test @MainActor func aTeammateWorksThere() async throws {
        let place = try #require(try places()["a"]), id = try #require(UUID(uuidString: place.environment))
        func step(_ line: String) -> StreamEvent {
            call("run_command", String(decoding: try! JSONEncoder().encode(["command": line, "reason": "r"]), as: UTF8.self))
        }
        let setUp = "rm -rf demo; mkdir demo; cd demo; printf 'def suma(a, b):\\n    return a - b\\n' > 'suma ñ.py'; echo ready"
        let brain = ScriptedProvider([
            [step(setUp)], [call("read_file", #"{"path":"demo/suma ñ.py"}"#)],
            [call("edit_file", #"{"path":"demo/suma ñ.py","old_text":"a - b","new_text":"a + b"}"#)],
            [step("cd demo && python3 -c \"import runpy; assert runpy.run_path('suma ñ.py')['suma'](2,3)==5; print('1 passed')\"; id -u")],
            [step("echo x >> demo/count; echo denied")], [step("echo x >> demo/count; echo ran")], [.text("Fixed.")],
            [step("echo x >> demo/slow; sleep 6; echo x >> demo/late")], [.text("I do not know how it ended.")],
            [step("cat demo/count demo/slow; ls demo")], [.text("Seen.")],
        ])
        let workspace = try RemoteWorkspace(id: id, name: "Lab", root: place.root)
        let scene = try RemoteScene(brain, isRemote: false) { $0.remoteWorkspaces = [workspace] }
        defer { scene.cleanUp() }
        let secrets = MemorySecrets.keyed, local = scene.local
        let model = AppModel.offline(store: scene.store, secrets: secrets, makeProvider: { _, _ in brain }, macApps: scene.macApps)
        model.makeLocalExecutor = { _, _ in local }
        model.makeRemoteTransport = { $0 }
        model.scanRemoteHostKey = OpenSSHTransport.scan
        let endpoint = try RemoteEndpoint(host: place.host, port: place.port, user: place.user)
        try model.setRemoteEndpoint(endpoint, for: id)
        // The lab's own key in place of the one Muster made, since the lab already lets it in.
        try model.rememberSecret(String(contentsOfFile: place.key, encoding: .utf8), for: AppModel.remoteKeyName(id))
        model.state.remoteWorkspaces[0].publicKey = place.publicKey
        let read = try await model.readRemoteHostKey(for: id)
        #expect(read == RemoteHostKey(line: place.hostKey))
        try model.trustRemoteHostKey(read, at: endpoint, for: id)
        try model.setDestination(id, for: scene.worker)
        try await model.connectRemoteWorkspace(id)

        func answer(_ approve: Bool = true) async throws -> (UUID, Activity) {
            for _ in 0..<2_000 where model.pendingApproval(of: scene.worker) == nil { try await Task.sleep(for: .milliseconds(5)) }
            let pending = try #require(model.pendingApproval(of: scene.worker))
            model.resolveApproval(pending.id, approve: approve)
            model.resolveApproval(pending.id, approve: approve)
            return pending
        }
        func card(_ id: UUID) -> Activity? { model.messages(for: scene.worker).first { $0.id == id }?.activity }
        func lab(_ action: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let vm = ProcessInfo.processInfo.environment["MUSTER_LAB_VM"].map { ["--vm", $0] } ?? []
            process.arguments = ["PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "python3", "-B", root.path + "/scripts/remote-lab.py", action] + vm
            try process.run()
            while process.isRunning { usleep(5_000) }
            #expect(process.terminationStatus == 0)
        }

        model.send("fix the sum", to: scene.worker)
        _ = try await answer()
        _ = try await answer()
        let edit = try await answer()
        #expect(edit.1.remote?.preview == "@@ -1,2 +1,2 @@\n def suma(a, b):\n-    return a - b\n+    return a + b")
        let tests = try await answer()
        _ = try await answer(false)
        let counted = try await answer()
        await model.waitForReply(scene.worker)
        #expect(card(tests.0)?.output == "1 passed\n10002\n")
        #expect(card(counted.0)?.output == "ran\n")

        // The line goes while a command runs. Nobody can say how it ended until it is back.
        model.send("and the slow one", to: scene.worker)
        let slow = try await answer()
        try await Task.sleep(for: .seconds(1.5))
        try lab("cut")
        await model.waitForReply(scene.worker)
        #expect(card(slow.0)?.remote?.canBeAsked == true)
        #expect(card(slow.0)?.status == .failed)
        try lab("mend")
        for _ in 0..<40 {
            if (try? await model.connectRemoteWorkspace(id)) != nil { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(model.remoteStatus(of: id) == .connected)
        #expect(card(slow.0)?.remote?.fate == .known)
        #expect(card(slow.0)?.output?.contains("(stopped)") == true)
        model.send("look", to: scene.worker)
        let look = try await answer()
        await model.waitForReply(scene.worker)
        // Counted there: one yes, one run. The one that was cut started once and never finished.
        #expect(card(look.0)?.output == "x\nx\ncount\nslow\nsuma ñ.py\n")

        model.restore(edit.0, of: scene.worker)
        let restore = try await answer()
        for _ in 0..<1_000 where card(restore.0)?.status != .done { try await Task.sleep(for: .milliseconds(5)) }
        #expect(card(restore.0)?.status == .done)
        let session = try #require(model.remoteSessions[id])
        #expect(try await session.connection.ask(.read(path: "demo/suma ñ.py")).text == "def suma(a, b):\n    return a - b\n")

        // Another run of the workspace does not know this one's steps.
        try lab("restart")
        try await Task.sleep(for: .seconds(1))
        await #expect(throws: (any Error).self) { _ = try await session.perform(.command("echo x >> demo/count", timeout: 5)) }
        #expect(try await session.connection.ask(.command("cat demo/count; rm -r demo", timeout: 5)).output == "x\n")
        #expect(scene.local.operations.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: scene.directory.appendingPathComponent("Workspaces").path))
    }

    /// The door is the right one and what is behind it changed: the same id over another folder, and a
    /// workspace.py from before a request said which folder it was for. The lab then checks from inside
    /// that nothing was put in either.
    @Test func nothingIsDoneWhereItWasNotMeant() async throws {
        let places = try places()
        let (a, moved, old) = (try #require(places["a"]), try #require(places["moved"]), try #require(places["old"]))
        for (connection, reason) in [(try a.connection(to: moved), RemoteError.wrongWorkspace), (try old.connection(), .badAnswer)] {
            await #expect(throws: reason) { try await connection.verify() }
            for operation in [.write(path: "planted", content: "x"), .command("touch planted", timeout: 5), .list(path: "")] as [RemoteConnection.Operation] {
                await #expect(throws: reason) { try await connection.ask(operation) }
            }
        }
        #expect(try await moved.connection().ask(.list(path: "")).entries == [])
    }
}

/// macOS's own `sshd`, as this user, on a free port of this Mac, in front of `remote/workspace.py`.
private final class SSHServer: @unchecked Sendable {
    let folder: String
    let root: String
    let workspace: RemoteWorkspace
    let keys = RemoteKeyPair(comment: "test")
    let hostKey: RemoteHostKey
    let endpoint: RemoteEndpoint
    private var processes: [Process] = []

    init(isolated: Bool = true) throws {
        // Short: a Unix socket's path has room for about a hundred characters.
        folder = "/tmp/mssh-\(UUID().uuidString.prefix(8))"
        let files = FileManager.default
        try files.createDirectory(atPath: folder + "/w", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        root = try #require(realpath(folder + "/w", nil).map { path in defer { free(path) }; return String(cString: path) })
        workspace = try RemoteWorkspace(name: "Test", root: root)
        let host = RemoteKeyPair(comment: "host")
        hostKey = try #require(RemoteHostKey(line: host.publicLine))
        endpoint = try RemoteEndpoint(host: "127.0.0.1", port: Self.freePort(), user: NSUserName())

        let remote = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("remote").path
        try write("host_key", host.privateText)
        try write("authorized", keys.publicLine + "\n")
        try write("serve.py", """
        import os, sys
        sys.path.insert(0, \(quoted(remote)))
        import workspace as W
        facts = W.isolation(\(quoted(root)), 0)
        space = W.Workspace(\(quoted(root)), \(quoted(workspace.id.uuidString)), facts, \(isolated ? "True" : "W.is_isolated(facts)"))
        class Handler(W.socketserver.BaseRequestHandler):
            def handle(self): W.handle(space, self.request)
        W.Server(\(quoted(folder + "/s")), Handler).serve_forever()
        """)
        try write("relay.py", """
        import sys
        sys.path.insert(0, \(quoted(remote)))
        import workspace
        workspace.relay(\(quoted(folder + "/s")))
        """)
        try write("config", """
        ListenAddress 127.0.0.1
        Port \(endpoint.port)
        HostKey \(folder)/host_key
        AuthorizedKeysFile \(folder)/authorized
        PidFile none
        UsePAM no
        StrictModes no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        DisableForwarding yes
        PermitTTY no
        PermitUserRC no
        LogLevel VERBOSE
        ForceCommand /usr/bin/python3 -B \(folder)/relay.py
        """)
        try start("/usr/bin/python3", ["-B", folder + "/serve.py"], log: "serve.log")
        try start("/usr/sbin/sshd", ["-D", "-e", "-f", folder + "/config"], log: "sshd.log")
        for _ in 0..<600 where !(log.contains("Server listening") && files.fileExists(atPath: folder + "/s")) { usleep(5_000) }
        guard log.contains("Server listening") else { throw RemoteError.unreachable }
    }

    var log: String { (try? String(contentsOfFile: folder + "/sshd.log", encoding: .utf8)) ?? "" }

    func connection(keys: RemoteKeyPair? = nil, hostKey: RemoteHostKey? = nil, workspace: RemoteWorkspace? = nil) -> RemoteConnection {
        let keys = keys ?? self.keys
        return RemoteConnection(workspace: workspace ?? self.workspace, transport: OpenSSHTransport(
            endpoint: endpoint, hostKey: hostKey ?? self.hostKey, publicLine: keys.publicLine, privateText: { keys.privateText }
        ))
    }

    func authorize(_ line: String) throws { try write("authorized", line + "\n") }

    /// Ends the server and every connection it is serving, as a machine going down would.
    func stop() {
        for process in processes where process.isRunning {
            for child in (try? Self.run("/usr/bin/pgrep", ["-P", "\(process.processIdentifier)"]))?.split(separator: "\n") ?? [] {
                for grandchild in (try? Self.run("/usr/bin/pgrep", ["-P", String(child)]))?.split(separator: "\n") ?? [] {
                    if let pid = Int32(grandchild) { kill(pid, SIGKILL) }
                }
                if let pid = Int32(child) { kill(pid, SIGKILL) }
            }
            kill(process.processIdentifier, SIGKILL)
            while process.isRunning { usleep(2_000) }
        }
        processes = []
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// No agent, no ssh and no folder of Muster's is left behind.
    func expectNothingLeft(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(Self.folders().isEmpty, sourceLocation: sourceLocation)
        let running = (try? Self.run("/bin/ps", ["-axwwo", "command"])) ?? ""
        #expect(!running.contains("/muster-") || !running.contains("ssh-agent -D -a \(NSTemporaryDirectory())muster-"), sourceLocation: sourceLocation)
    }

    static func folders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? [])
            .filter { $0.wholeMatch(of: /muster-[A-Za-z0-9]{6}/) != nil }.map { NSTemporaryDirectory() + $0 }
            .filter { FileManager.default.fileExists(atPath: $0 + "/key.pub") }
    }

    static func run(_ program: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private static func freePort() -> Int {
        SilentServer.bound().map { close($0.socket); return $0.port } ?? 0
    }

    private func start(_ program: String, _ arguments: [String], log: String) throws {
        FileManager.default.createFile(atPath: folder + "/" + log, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle(forWritingAtPath: folder + "/" + log)
        try process.run()
        processes.append(process)
    }

    private func write(_ name: String, _ text: String) throws {
        let path = folder + "/" + name
        try text.write(toFile: path, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    private func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "\\'") + "'" }
}

/// Listens on this Mac and never answers.
private final class SilentServer {
    let port: Int
    private let socket: Int32

    init() throws {
        guard let bound = Self.bound() else { throw RemoteError.unreachable }
        (socket, port) = bound
        listen(socket, 4)
    }

    func stop() { close(socket) }

    static func bound() -> (socket: Int32, port: Int)? {
        let made = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port: Int? = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard bind(made, raw, size) == 0, getsockname(made, raw, &size) == 0 else { return nil }
                return Int(UInt16(bigEndian: raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_port }))
            }
        }
        guard let port else { close(made); return nil }
        return (made, port)
    }
}
