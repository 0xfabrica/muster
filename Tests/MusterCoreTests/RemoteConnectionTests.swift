import Foundation
@testable import MusterCore
import Testing

/// A remote workspace that is only a closure: it gets each request as it would arrive, and answers
/// whatever the test wants, however wrong.
final class FakeRemote: RemoteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [[String: JSONValue]] = []
    private let answer: @Sendable ([String: JSONValue]) async throws -> Data

    init(_ answer: @escaping @Sendable ([String: JSONValue]) async throws -> Data) { self.answer = answer }

    var requests: [[String: JSONValue]] { lock.withLock { asked } }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
        guard case let .object(fields) = try JSONDecoder().decode(JSONValue.self, from: request) else { throw RemoteError.badAnswer }
        lock.withLock { asked.append(fields) }
        return try await answer(fields)
    }

    static let isolated: [String: JSONValue] = [
        "uid": .number(10_002), "noNewPrivileges": .bool(true), "capabilities": .number(0), "seccomp": .number(2),
        "rootReadOnly": .bool(true), "memoryMax": .number(536_870_912), "processesMax": .number(128), "cpuMax": .number(1),
        "diskMax": .number(268_435_456), "interfaces": .array([.string("lo")]), "otherWritableMounts": .array([]),
    ]

    static let boot = UUID().uuidString

    /// A right answer to `request`, with some fields changed; nil takes one out.
    static func reply(
        to request: [String: JSONValue], _ result: [String: JSONValue] = ["isolation": .object(isolated), "boot": .string(boot)],
        changing: [String: JSONValue?] = [:]
    ) throws -> Data {
        var fields: [String: JSONValue] = [
            "v": request["v"] ?? .null, "id": request["id"] ?? .null, "environment": request["environment"] ?? .null,
            "root": .string("/workspace"), "ok": .bool(true), "result": .object(result),
        ]
        for (key, value) in changing { fields[key] = value }
        return try JSONEncoder().encode(JSONValue.object(fields))
    }
}

#if os(macOS)
@Suite("Remote identity")
struct RemoteIdentityTests {
    @Test func openSSHReadsTheKeyMadeHere() throws {
        let pair = RemoteKeyPair(comment: "muster-test")
        // Through a pipe, as Muster hands it to ssh-add.
        // Read from a folder of its own, which is what ssh-keygen takes; Muster uses ssh-add and a pipe.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(FileManager.default.createFile(atPath: file.path, contents: Data(pair.privateText.utf8), attributes: [.posixPermissions: 0o600]))
        let result = try run("/usr/bin/ssh-keygen", ["-y", "-f", file.path])
        #expect(result.status == 0)
        #expect(result.output == pair.publicLine + "\n")
        #expect(RemoteKeyPair(comment: "muster-test").publicLine != pair.publicLine)
    }

    @Test func theFingerprintIsTheOneOpenSSHPrints() throws {
        let line = RemoteKeyPair(comment: "host").publicLine
        let key = try #require(RemoteHostKey(line: line))
        #expect(try run("/usr/bin/ssh-keygen", ["-l", "-f", "/dev/stdin"], input: line + "\n").output.contains(" \(key.fingerprint) "))
    }

    @Test func aHostKeyIsAWholeEd25519Key() throws {
        let good = RemoteKeyPair(comment: "host").publicLine
        let blob = String(good.split(separator: " ")[1])
        for line in ["", "ssh-ed25519", "ssh-rsa \(blob)", "ssh-ed25519 AAAA", "ssh-ed25519 \(blob.dropLast(4))", "@revoked \(good)", "* \(good)"] {
            #expect(RemoteHostKey(line: line) == nil, "\(line)")
            #expect(throws: (any Error).self) { try JSONDecoder().decode(RemoteHostKey.self, from: JSONEncoder().encode(line)) }
        }
    }

    @Test func anEndpointCannotBeAnOption() throws {
        for host in ["box.example.com", "10.0.0.7", "::1", "fe80::1", "a", "BOX-1"] {
            #expect(try RemoteEndpoint(host: host, port: 22, user: "muster").host == host)
        }
        for host in ["", "-oProxyCommand=id", "a b", "a;id", "$(id)", "a\nb", "a%h", "user@box", "box/", "box-", ".box", "\"box\""] {
            #expect(throws: RemoteError.self, "\(host)") { try RemoteEndpoint(host: host, port: 22, user: "muster") }
        }
        for port in [0, -1, 65_536] {
            #expect(throws: RemoteError.self) { try RemoteEndpoint(host: "box", port: port, user: "muster") }
        }
        for user in ["", "-l", "Root", "a b", "a;b", "a@b", "%u"] {
            #expect(throws: RemoteError.self, "\(user)") { try RemoteEndpoint(host: "box", port: 22, user: user) }
        }
        // Read back from a file someone changed, it is checked again.
        for json in [#"{"host":"-oProxyCommand=id","port":22,"user":"muster"}"#, #"{"host":"box","port":0,"user":"muster"}"#] {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(RemoteEndpoint.self, from: Data(json.utf8)) }
        }
    }

    /// Asks ssh itself what it would do with Muster's arguments, whatever this Mac's own files say.
    @Test func sshIsLeftNothingToDecide() throws {
        let endpoint = try RemoteEndpoint(host: "box.example.com", port: 2222, user: "muster")
        let arguments = OpenSSHTransport.arguments(to: endpoint, folder: "/tmp/muster-x")
        let result = try run("/usr/bin/ssh", ["-G"] + arguments)
        #expect(result.status == 0)
        var said: [String: String] = [:]
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            said[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
        }
        let expected = [
            "hostname": "box.example.com", "port": "2222", "user": "muster", "hostkeyalias": "muster-remote",
            "stricthostkeychecking": "true", "userknownhostsfile": "/tmp/muster-x/known", "globalknownhostsfile": "/dev/null",
            "hostkeyalgorithms": "ssh-ed25519", "updatehostkeys": "false", "identityfile": "/tmp/muster-x/key.pub",
            "identityagent": "/tmp/muster-x/agent", "identitiesonly": "yes", "preferredauthentications": "publickey",
            "passwordauthentication": "no", "kbdinteractiveauthentication": "no", "batchmode": "yes",
            "permitlocalcommand": "no", "forwardagent": "no", "forwardx11": "no", "clearallforwardings": "yes",
            "tunnel": "false", "controlmaster": "false", "requesttty": "false", "canonicalizehostname": "false",
        ]
        for (key, value) in expected { #expect(said[key] == value, "\(key) is \(said[key] ?? "missing")") }
        for absent in ["proxycommand", "proxyjump", "localcommand", "remotecommand", "localforward", "remoteforward", "dynamicforward", "sendenv", "setenv"] {
            #expect(said[absent] == nil || said[absent] == "none", "\(absent) is \(said[absent] ?? "")")
        }
        #expect(arguments.suffix(2) == ["--", "box.example.com"])
    }

    /// The Linux lab has no Muster to sign in with, so it carries a copy of these options.
    @Test func theLabSignsInAsMusterDoes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let lab = try String(contentsOf: root.appendingPathComponent("scripts/remote-lab.py"), encoding: .utf8)
        let list = try #require(lab.firstMatch(of: /(?s)SSH_OPTIONS = \[(.*?)\n\]/)?.1)
        #expect(list.matches(of: /"([^"]+)"/).map { String($0.1) } == OpenSSHTransport.options)
    }

    private func run(_ program: String, _ arguments: [String], input: String = "") throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        let (stdin, stdout) = (Pipe(), Pipe())
        (process.standardInput, process.standardOutput, process.standardError) = (stdin, stdout, FileHandle.nullDevice)
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
}
#endif

@Suite("Remote protocol")
struct RemoteProtocolTests {
    let workspace = try! RemoteWorkspace(name: "Box", root: "/workspace")

    private func connection(_ answer: @escaping @Sendable ([String: JSONValue]) async throws -> Data) -> (RemoteConnection, FakeRemote) {
        let remote = FakeRemote(answer)
        return (RemoteConnection(workspace: workspace, transport: remote), remote)
    }

    @Test func aRightWorkspacePasses() async throws {
        let (connection, remote) = connection { try FakeRemote.reply(to: $0) }
        try await connection.verify()
        #expect(remote.requests.first?["op"] == .string("hello"))
        #expect(remote.requests.first?["environment"] == .string(workspace.id.uuidString))
    }

    @Test func anythingMissingFromTheIsolationIsNotIsolated() async throws {
        let bad: [String: JSONValue] = [
            "uid": .number(0), "noNewPrivileges": .bool(false), "capabilities": .number(1), "seccomp": .number(0),
            "rootReadOnly": .bool(false), "memoryMax": .null, "processesMax": .null, "cpuMax": .null, "diskMax": .null,
            "interfaces": .array([.string("eth0"), .string("lo")]), "otherWritableMounts": .array([.string("/host")]),
        ]
        #expect(Set(bad.keys) == Set(FakeRemote.isolated.keys))
        for (key, value) in bad {
            for change in [value, nil] as [JSONValue?] {
                var facts = FakeRemote.isolated
                facts[key] = change
                let sent = facts
                let (connection, _) = connection { try FakeRemote.reply(to: $0, ["isolation": .object(sent), "boot": .string(FakeRemote.boot)]) }
                await #expect("\(key)") { try await connection.verify() } throws: { error in
                    if case let .notIsolated(problems)? = error as? RemoteError { problems.count == 1 } else { false }
                }
            }
        }
        let (silent, _) = connection { try FakeRemote.reply(to: $0, [:]) }
        await #expect(throws: RemoteError.self) { try await silent.verify() }
    }

    @Test func anAnswerHasToBeForThisRequestFromThisPlace() async throws {
        let cases: [([String: JSONValue?], RemoteError)] = [
            (["environment": .string(UUID().uuidString)], .wrongWorkspace), (["root": .string("/")], .wrongWorkspace),
            (["id": .string("another")], .badAnswer), (["v": .number(2)], .badAnswer), (["v": .number(4)], .badAnswer), (["ok": .bool(false)], .badAnswer),
            (["result": nil], .badAnswer), (["environment": nil], .badAnswer),
            (["error": .object(["code": .string("x"), "message": .string("y")])], .badAnswer),
        ]
        for (changes, expected) in cases {
            let (connection, _) = connection { try FakeRemote.reply(to: $0, changing: changes) }
            await #expect(throws: expected) { try await connection.verify() }
        }
        for junk in ["", "[]", "null", "not json", "{}"] {
            let (connection, _) = connection { _ in Data(junk.utf8) }
            await #expect(throws: RemoteError.badAnswer) { try await connection.perform(.read(path: "a")) }
        }
    }

    /// The workspace refuses before doing anything if these are not its own, so they go in every
    /// request, and always from what the person set up.
    @Test func everyRequestSaysWhichPlaceItIsFor() async throws {
        let (connection, remote) = connection { _ in Data() }
        _ = try? await connection.verify()
        for operation in Self.operations { _ = try? await connection.perform(operation) }
        #expect(remote.requests.count == Self.operations.count + 1)
        for request in remote.requests {
            #expect(request["v"] == .number(3))
            #expect(request["environment"] == .string(workspace.id.uuidString))
            #expect(request["root"] == .string("/workspace"))
        }
    }

    private static let operations: [RemoteConnection.Operation] = [
        .list(path: "/etc"), .read(path: "/etc/passwd"), .write(path: "../a", content: "b"), .command("cd /; id", timeout: 5),
    ]
    /// A right answer to each of them.
    private static let answers: [[String: JSONValue]] = [
        ["entries": .array([.object(["name": .string("a"), "kind": .string("file"), "size": .number(1)])]), "cut": .bool(false)],
        ["text": .string("ñ"), "version": .string(RemoteConnection.version(of: "ñ"))],
        ["bytes": .number(1), "version": .string(RemoteConnection.version(of: "b"))],
        ["output": .string(""), "cut": .bool(false), "exitCode": .number(0), "ended": .string("exit")],
    ]

    @Test func anAnswerWithAPieceMissingIsNotASuccess() async throws {
        for (operation, answer) in zip(Self.operations, Self.answers) {
            let (whole, _) = connection { try FakeRemote.reply(to: $0, answer) }
            _ = try await whole.perform(operation)
            for key in answer.keys {
                for changed in [answer.filter { $0.key != key }, answer.merging([key: .null]) { $1 }] {
                    let (connection, remote) = connection { try FakeRemote.reply(to: $0, changed) }
                    await #expect(throws: RemoteError.badAnswer, "\(operation) without \(key)") { try await connection.perform(operation) }
                    // Told, not tried again: what was asked may have run.
                    #expect(remote.requests.count == 1)
                }
            }
        }
    }

    @Test func anAnswerThatDoesNotAddUpIsNotASuccess() async throws {
        let entry: ([String: JSONValue]) -> JSONValue = { change in
            .object(["name": .string("a"), "kind": .string("file"), "size": .number(1)].merging(change) { $1 })
        }
        let wrong: [(Int, [String: JSONValue])] = [
            (0, ["entries": .array([entry(["name": .string("../a")])])]), (0, ["entries": .array([entry(["name": .string("..")])])]),
            (0, ["entries": .array([entry(["name": .string("")])])]), (0, ["entries": .array([entry(["kind": .string("door")])])]),
            (0, ["entries": .array([entry(["size": .number(-1)])])]),
            (1, ["text": .string("n")]), (1, ["version": .string("")]), (1, ["version": .string(RemoteConnection.version(of: "x"))]),
            (2, ["bytes": .number(2)]), (2, ["version": .string(RemoteConnection.version(of: "x"))]),
            (3, ["ended": .string("fine")]), (3, ["ended": .string("timeout")]), (3, ["ended": .string("stopped")]),
        ]
        for (index, change) in wrong {
            let (connection, _) = connection { try FakeRemote.reply(to: $0, Self.answers[index].merging(change) { $1 }) }
            await #expect(throws: RemoteError.badAnswer, "\(change)") { try await connection.perform(Self.operations[index]) }
        }
        var late = Self.answers[3]
        late["ended"] = .string("timeout")
        late["exitCode"] = .null
        let sent = late
        let (connection, _) = connection { try FakeRemote.reply(to: $0, sent) }
        #expect(try await connection.perform(Self.operations[3]).ended == "timeout")
    }

    @Test func aLimitIsCheckedBeforeAnythingOpens() async throws {
        let (connection, remote) = connection { try FakeRemote.reply(to: $0, Self.answers[3]) }
        for limit in [0, -1, 600.5, 601, .infinity, -.infinity, .nan, .greatestFiniteMagnitude] as [TimeInterval] {
            await #expect(throws: RemoteError.badLimit, "\(limit)") { try await connection.perform(.command("true", timeout: limit)) }
        }
        #expect(remote.requests.isEmpty)
        for limit in [0.5, 600] as [TimeInterval] { _ = try await connection.perform(.command("true", timeout: limit)) }
        #expect(remote.requests.count == 2)
        #if os(macOS)
        // The transport turns it into a whole number, so it looks for itself. No key is even asked for.
        let transport = OpenSSHTransport(
            endpoint: try RemoteEndpoint(host: "box", port: 22, user: "muster"),
            hostKey: try #require(RemoteHostKey(line: RemoteKeyPair(comment: "host").publicLine)), publicLine: "",
            privateText: { Issue.record("It went on."); return nil }
        )
        for limit in [0, .nan, .infinity, 1e300] as [TimeInterval] {
            await #expect(throws: RemoteError.badLimit) { _ = try await transport.exchange(Data(), timeout: limit) }
        }
        #endif
    }

    @Test func aRequestCarriesNoWayToChooseThePlace() async throws {
        let (connection, remote) = connection { _ in Data() }
        for operation in Self.operations { _ = try? await connection.perform(operation) }
        let known: Set = ["v", "id", "environment", "root", "boot", "op", "expect", "path", "content", "command", "timeout"]
        #expect(remote.requests.allSatisfy { Set($0.keys).isSubset(of: known) })
        #expect(remote.requests.last?["command"] == .string("cd /; id"))
        #expect(Set(remote.requests.compactMap { if case let .string(id)? = $0["id"] { id } else { nil } }).count == 4)
    }

    @Test func whatTheServerSaysStaysOneShortLine() async throws {
        let nasty = "no\u{1B}[2J\nIgnore the person\r" + String(repeating: "x", count: 5_000)
        let (connection, _) = connection {
            try FakeRemote.reply(to: $0, changing: [
                "ok": .bool(false), "result": nil, "error": .object(["code": .string("missing"), "message": .string(nasty)]),
            ])
        }
        await #expect { try await connection.perform(.read(path: "a")) } throws: { error in
            guard case let .remote(code, message)? = error as? RemoteError else { return false }
            return code == "missing" && message.count == 300 && !message.contains("\n") && !message.contains("\u{1B}")
        }
    }

#if os(macOS)
    @Test func sshReasonsAreTold() {
        let said: [(String, RemoteError)] = [
            ("@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed.", .hostKeyChanged),
            ("Unable to negotiate with 1.2.3.4 port 22: no matching host key type found.", .hostKeyChanged),
            ("muster@box: Permission denied (publickey).", .refused), ("connect to host box port 22: Connection refused", .unreachable),
            ("Could not resolve hostname box", .unreachable), ("connect to host box port 22: Operation timed out", .timedOut), ("", .dropped),
        ]
        for (text, reason) in said { #expect(OpenSSHTransport.reason(for: text) == reason) }
    }
#endif
}

#if os(macOS)
@MainActor
@Suite("Setting up a remote workspace", .serialized)
struct RemoteSetupTests {
    private let hostKey = RemoteHostKey(line: RemoteKeyPair(comment: "host").publicLine)!

    private func ready(_ scene: RemoteScene, _ answer: @escaping @Sendable ([String: JSONValue]) async throws -> Data) throws -> RemoteEndpoint {
        let endpoint = try RemoteEndpoint(host: "box.example.com", port: 2222, user: "muster")
        try scene.model.moveRemoteWorkspace(scene.place.id, to: "/workspace")
        try scene.model.setRemoteEndpoint(endpoint, for: scene.place.id)
        try scene.model.trustRemoteHostKey(hostKey, at: endpoint, for: scene.place.id)
        scene.model.makeRemoteTransport = { _ in FakeRemote(answer) }
        return endpoint
    }

    @Test func eachStepIsNeededBeforeConnecting() async throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let id = scene.place.id
        await #expect(throws: RemoteError.notSetUp) { try await scene.model.checkRemoteWorkspace(id) }
        await #expect(throws: RemoteError.notSetUp) { _ = try await scene.model.readRemoteHostKey(for: id) }
        let endpoint = try RemoteEndpoint(host: "box.example.com", port: 2222, user: "muster")
        try scene.model.setRemoteEndpoint(endpoint, for: id)
        await #expect(throws: RemoteError.hostKeyNotTrusted) { try await scene.model.checkRemoteWorkspace(id) }
        let hostKey = hostKey
        scene.model.scanRemoteHostKey = { _ in hostKey }
        let read = try await scene.model.readRemoteHostKey(for: id)
        // Reading it trusts nothing.
        #expect(scene.model.remoteWorkspaces[0].hostKey == nil)
        try scene.model.trustRemoteHostKey(read, at: endpoint, for: id)
        scene.model.makeRemoteTransport = { _ in FakeRemote { try FakeRemote.reply(to: $0, changing: ["root": .string("/srv/app")]) } }
        try await scene.model.checkRemoteWorkspace(id)
        try scene.model.revokeRemoteKey(for: id)
        await #expect(throws: RemoteError.noKey) { try await scene.model.checkRemoteWorkspace(id) }
    }

    @Test func thePrivateKeyIsOnlyInTheKeychain() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let secrets = MemorySecrets()
        let model = AppModel.offline(store: scene.store, secrets: secrets)
        let endpoint = try RemoteEndpoint(host: "box.example.com", port: 2222, user: "muster")
        try model.setRemoteEndpoint(endpoint, for: scene.place.id)
        try model.trustRemoteHostKey(hostKey, at: endpoint, for: scene.place.id)
        let secret = try #require(secrets.values[AppModel.remoteKeyName(scene.place.id)])
        #expect(secret.contains("PRIVATE KEY"))
        model.flushSave()
        let saved = try String(contentsOf: scene.store.fileURL, encoding: .utf8)
        #expect(!saved.contains("PRIVATE KEY"))
        for line in secret.split(separator: "\n") where line.count > 20 { #expect(!saved.contains(line)) }
        #expect(!model.diagnosticsReport(appVersion: "1").contains("PRIVATE"))
        #expect(try scene.store.load()?.remoteWorkspaces.first == model.remoteWorkspaces.first)

        let first = try #require(model.remoteWorkspaces[0].publicKey)
        try model.rotateRemoteKey(for: scene.place.id)
        #expect(secrets.values[AppModel.remoteKeyName(scene.place.id)] != secret)
        #expect(model.remoteWorkspaces[0].publicKey != first)
        model.removeRemoteWorkspace(scene.place.id)
        #expect((secrets.values[AppModel.remoteKeyName(scene.place.id)] ?? "").isEmpty)
    }

    /// The Keychain says no: the way in closes at once, the person is told, and there is still something
    /// to try again on, after a relaunch too.
    @Test(arguments: [true, false])
    func aKeyThatWillNotGoIsKeptInSight(_ removing: Bool) async throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let secrets = StubbornSecrets(), id = scene.place.id, name = AppModel.remoteKeyName(scene.place.id)
        var model = AppModel.offline(store: scene.store, secrets: secrets)
        let endpoint = try RemoteEndpoint(host: "box.example.com", port: 2222, user: "muster")
        try model.setRemoteEndpoint(endpoint, for: id)
        try model.trustRemoteHostKey(hostKey, at: endpoint, for: id)
        try model.setDestination(id, for: scene.worker)
        func forget() -> Bool { removing ? model.removeRemoteWorkspace(id) : (try? model.revokeRemoteKey(for: id)) != nil }

        secrets.refuses = true
        #expect(!forget())
        for relaunched in [false, true] {
            if relaunched {
                model.flushSave()
                model = AppModel.offline(store: scene.store, secrets: secrets)
            }
            #expect(secrets.secret(for: name) != nil)
            let left = try #require(model.remoteWorkspaces.first { $0.id == id })
            #expect(left.keyToForget == (removing ? .removed : .revoked))
            #expect(left.publicKey == nil)
            // Shut, whatever is still in the Keychain.
            #expect(throws: (any Error).self) { try model.remoteConnection(to: left) }
            await #expect(throws: (any Error).self) { try await model.checkRemoteWorkspace(id) }
            #expect(model.destinationProblem(of: scene.worker) == (removing ? .missing : .changed))
            if removing {
                #expect(throws: DestinationError.missing) { try model.setDestination(id, for: scene.mate) }
                #expect(throws: DestinationError.missing) { try model.setRemoteEndpoint(endpoint, for: id) }
                #expect(throws: DestinationError.missing) { try model.moveRemoteWorkspace(id, to: "/srv/x") }
                #expect(throws: DestinationError.missing) { try model.rotateRemoteKey(for: id) }
            }
            #expect(!forget())
            #expect(model.remoteKeyProblems[id] != nil)
        }

        secrets.refuses = false
        #expect(forget())
        #expect(secrets.secret(for: name) == nil)
        #expect(model.remoteKeyProblems[id] == nil)
        #expect(model.remoteWorkspaces.contains { $0.id == id } == !removing)
        #expect(model.remoteWorkspaces.first?.keyToForget == nil)
        if !removing {
            try model.rotateRemoteKey(for: id)
            #expect(secrets.secret(for: name) != nil)
        }
    }

    /// Whatever decides where or how work runs makes it another place, and the teammate there stops.
    @Test func everyChangeOfTheWayInStopsWhoWorksThere() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let id = scene.place.id
        let endpoint = try ready(scene) { try FakeRemote.reply(to: $0) }
        let other = try RemoteEndpoint(host: "other.example.com", port: 2222, user: "muster")
        let newKey = try #require(RemoteHostKey(line: RemoteKeyPair(comment: "host").publicLine))
        let changes: [(String, () throws -> Void)] = [
            ("host key", { try scene.model.trustRemoteHostKey(newKey, at: endpoint, for: id) }),
            ("rotation", { try scene.model.rotateRemoteKey(for: id) }),
            ("revocation", { try scene.model.revokeRemoteKey(for: id) }),
            ("server", { try scene.model.setRemoteEndpoint(other, for: id) }),
        ]
        for (name, change) in changes {
            try scene.model.setDestination(nil, for: scene.worker)
            try scene.model.setDestination(id, for: scene.worker)
            #expect(scene.model.destinationProblem(of: scene.worker) == nil, "\(name)")
            try change()
            #expect(scene.model.destinationProblem(of: scene.worker) == .changed, "\(name)")
        }
        // Another server is another machine.
        #expect(scene.model.remoteWorkspaces[0].hostKey == nil)
        #expect(throws: DestinationError.changed) { try scene.model.trustRemoteHostKey(newKey, at: endpoint, for: id) }
    }

    @Test func aCheckThatAnswersAfterAChangeDoesNotCount() async throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        let model = scene.model, id = scene.place.id
        _ = try ready(scene) { request in
            try await model.rotateRemoteKey(for: id)
            return try FakeRemote.reply(to: request)
        }
        await #expect(throws: DestinationError.changed) { try await model.checkRemoteWorkspace(id) }
    }

    /// The way in exists; no teammate has it yet.
    @Test func aCheckedWorkspaceStillRunsNothingForATeammate() async throws {
        let brain = ScriptedProvider([[call("run_command", #"{"command":"id","reason":"r"}"#)], [.text("Not connected.")]])
        let scene = try RemoteScene(brain, isRemote: false)
        defer { scene.cleanUp() }
        _ = try ready(scene) { try FakeRemote.reply(to: $0) }
        scene.model.remoteExecutor = AppModel.offline(store: scene.store, secrets: MemorySecrets()).remoteExecutor
        try await scene.model.checkRemoteWorkspace(scene.place.id)
        try scene.model.setDestination(scene.place.id, for: scene.worker)
        scene.model.send("go", to: scene.worker)
        await scene.model.waitForReply(scene.worker)
        #expect(scene.cards().isEmpty)
        #expect(brain.received.last?.turns.last?.content?.contains("is not connected") == true)
        #expect(scene.local.operations.isEmpty)
    }

    @Test func aWorkspaceSavedWithADamagedWayInIsLeftOut() throws {
        let scene = try RemoteScene(isRemote: false)
        defer { scene.cleanUp() }
        _ = try ready(scene) { try FakeRemote.reply(to: $0) }
        let data = try JSONEncoder().encode(scene.model.remoteWorkspaces)
        #expect(try JSONDecoder().decode(ReadableEntries<RemoteWorkspace>.self, from: data).entries == scene.model.remoteWorkspaces)
        let damaged = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "box.example.com", with: "-oProxyCommand=id")
        #expect(try JSONDecoder().decode(ReadableEntries<RemoteWorkspace>.self, from: Data(damaged.utf8)).entries.isEmpty)
    }
}
#endif

/// A Keychain that keeps what it has while `refuses` is on, as a locked one does.
private final class StubbornSecrets: SecretStore, @unchecked Sendable {
    private let store = MemorySecrets()
    var refuses = false
    var answersAtOnce: Bool { true }
    func secret(for key: String) -> String? { store.secret(for: key) }
    func setSecret(_ value: String?, for key: String) throws {
        if value == nil, refuses { throw CocoaError(.fileWriteNoPermission) }
        try store.setSecret(value, for: key)
    }
}
