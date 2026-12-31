import Foundation

#if os(macOS)
/// Reaches one remote workspace with the OpenSSH that comes with macOS (ADR 0076). Programs are run
/// with their arguments, no shell, and `ssh` reads no configuration but what is written here. Each
/// request is a connection of its own, so a revoked key or a changed server counts from the next one.
struct OpenSSHTransport: RemoteTransport {
    let endpoint: RemoteEndpoint
    let hostKey: RemoteHostKey
    let publicLine: String
    /// Read when it is needed and handed to `ssh-agent` alone, through a pipe.
    let privateText: @Sendable () -> String?

    /// The name the trusted key is filed under, whatever the address says.
    private static let alias = "muster-remote"

    /// Everything `ssh` is told besides where to go. `scripts/remote-lab.py` signs in to the Linux lab with
    /// the same options, and a test compares the two.
    static let options = [
        "BatchMode=yes", "StrictHostKeyChecking=yes", "GlobalKnownHostsFile=/dev/null", "KnownHostsCommand=none",
        "HostKeyAlias=\(alias)", "HostKeyAlgorithms=ssh-ed25519", "UpdateHostKeys=no", "VerifyHostKeyDNS=no", "CheckHostIP=no",
        "IdentitiesOnly=yes", "PreferredAuthentications=publickey", "PubkeyAuthentication=yes",
        "PasswordAuthentication=no", "KbdInteractiveAuthentication=no", "HostbasedAuthentication=no",
        "GSSAPIAuthentication=no", "NumberOfPasswordPrompts=0", "AddKeysToAgent=no",
        "ProxyCommand=none", "ProxyJump=none", "PermitLocalCommand=no", "CanonicalizeHostname=no",
        "ForwardAgent=no", "ForwardX11=no", "ClearAllForwardings=yes", "Tunnel=no",
        "ControlMaster=no", "ControlPath=none", "ControlPersist=no",
        "RequestTTY=no", "EscapeChar=none", "LogLevel=ERROR",
        "ConnectTimeout=10", "ConnectionAttempts=1", "ServerAliveInterval=15", "ServerAliveCountMax=2",
    ]

    static func arguments(to endpoint: RemoteEndpoint, folder: String) -> [String] {
        ["-F", "/dev/null", "-T"] + options.flatMap { ["-o", $0] } + [
            "-o", "UserKnownHostsFile=\"\(folder)/known\"", "-o", "IdentityFile=\"\(folder)/key.pub\"",
            "-o", "IdentityAgent=\"\(folder)/agent\"", "-p", String(endpoint.port), "-l", endpoint.user, "--", endpoint.host,
        ]
    }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
        // It becomes a whole number of seconds below, which one that is not finite cannot.
        guard timeout.isFinite, timeout > 0, timeout <= 3_600 else { throw RemoteError.badLimit }
        guard let secret = privateText(), !secret.isEmpty else { throw RemoteError.noKey }
        let session = Session()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Its own thread: it waits on pipes, and the shared ones must not run out.
                Thread.detachNewThread {
                    continuation.resume(with: Swift.Result {
                        defer { session.end() }
                        return try converse(request, secret: secret, timeout: timeout, in: session)
                    })
                }
            }
        } onCancel: {
            session.stop(because: CancellationError())
        }
    }

    private func converse(_ request: Data, secret: String, timeout: TimeInterval, in session: Session) throws -> Data {
        session.limit(to: timeout)
        let folder = try session.makeFolder()
        try Data("\(Self.alias) \(hostKey.line)\n".utf8).write(to: URL(fileURLWithPath: folder + "/known"))
        try Data((publicLine + "\n").utf8).write(to: URL(fileURLWithPath: folder + "/key.pub"))

        // The key lives in an agent of its own, in memory, and forgets it by itself if Muster dies.
        let agent = "\(folder)/agent"
        try session.start("/usr/bin/ssh-agent", ["-D", "-a", agent, "-t", String(Int(timeout) + 30)])
        while !FileManager.default.fileExists(atPath: agent) {
            try session.check()
            usleep(5_000)
        }
        let add = try session.start("/usr/bin/ssh-add", ["-q", "-"], environment: ["SSH_AUTH_SOCK": agent])
        try? add.input.write(contentsOf: Data(secret.utf8))
        try? add.input.close()
        add.wait()
        try session.check()
        guard add.process.terminationStatus == 0 else { throw RemoteError.noKey }

        let ssh = try session.start("/usr/bin/ssh", Self.arguments(to: endpoint, folder: folder), keepingErrors: true)
        var length = UInt32(request.count).bigEndian
        // Refused before it was all written: the reason is in what ssh says, read below.
        try? ssh.input.write(contentsOf: Data(bytes: &length, count: 4) + request)

        let answer = Self.frame(from: ssh.output)
        if case let .success(data)? = answer { return data }
        try session.check()
        if case .failure? = answer { throw RemoteError.badAnswer }
        // The far side is done with us. Ours is still open, so close it or ssh may wait.
        try? ssh.input.close()
        ssh.wait()
        try session.check()
        throw Self.reason(for: session.errors())
    }

    /// One whole answer; nil when it ended before that; a failure when its length makes no sense.
    private static func frame(from output: FileHandle) -> Swift.Result<Data, RemoteError>? {
        func exactly(_ count: Int) -> Data? {
            var data = Data()
            while data.count < count {
                guard let piece = try? output.read(upToCount: count - data.count), !piece.isEmpty else { return nil }
                data += piece
            }
            return data
        }
        guard let head = exactly(4) else { return nil }
        let length = head.reduce(0) { $0 << 8 | Int($1) }
        guard (1...RemoteConnection.maxFrame).contains(length) else { return .failure(.badAnswer) }
        return exactly(length).map { .success($0) }
    }

    /// What ssh's own messages mean. They are matched, never shown.
    static func reason(for errors: String) -> RemoteError {
        let means: [(String, RemoteError)] = [
            ("HOST IDENTIFICATION HAS CHANGED", .hostKeyChanged), ("Host key verification failed", .hostKeyChanged),
            ("no matching host key type", .hostKeyChanged), ("Permission denied", .refused),
            ("Too many authentication failures", .refused), ("timed out", .timedOut), ("Connection refused", .unreachable),
            ("Could not resolve hostname", .unreachable), ("No route to host", .unreachable),
            ("Network is unreachable", .unreachable), ("Host is down", .unreachable), ("Operation not permitted", .unreachable),
        ]
        return means.first { errors.contains($0.0) }?.1 ?? .dropped
    }

    /// The server's key as it offers it now, for the person to compare. It proves nothing by itself.
    static func scan(_ endpoint: RemoteEndpoint) async throws -> RemoteHostKey {
        let session = Session()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(with: Swift.Result {
                        defer { session.end() }
                        _ = try session.makeFolder()
                        session.limit(to: 15)
                        let scan = try session.start(
                            "/usr/bin/ssh-keyscan", ["-T", "8", "-t", "ed25519", "-p", String(endpoint.port), "--", endpoint.host]
                        )
                        try? scan.input.close()
                        let said = String(decoding: (try? scan.output.read(upToCount: 65_536)) ?? Data(), as: UTF8.self)
                        try session.check()
                        for line in said.split(separator: "\n") where !line.hasPrefix("#") {
                            if let key = RemoteHostKey(line: line.split(separator: " ").dropFirst().joined(separator: " ")) { return key }
                        }
                        throw RemoteError.unreachable
                    })
                }
            }
        } onCancel: {
            session.stop(because: CancellationError())
        }
    }
}

/// Every exchange going on, for quitting.
public enum OpenSSHConnections {
    /// Only ever touched with `lock` held.
    nonisolated(unsafe) private static let open = NSHashTable<Session>.weakObjects()
    private static let lock = NSLock()

    fileprivate static func add(_ session: Session) { lock.withLock { open.add(session) } }

    /// Hangs up on all of them now. There is no later to wait for.
    public static func endAll() {
        for session in lock.withLock({ open.allObjects }) { session.end() }
    }
}

/// The programs and the private folder of one exchange. Whatever way it ends, they all go.
private final class Session: @unchecked Sendable {
    struct Running {
        let process: Process
        let input: FileHandle
        let output: FileHandle
        fileprivate let gone: DispatchSemaphore

        /// `waitUntilExit` turns a run loop, which these threads do not have, and takes about a second.
        func wait() { gone.wait() }
    }

    private let lock = NSLock()
    private var processes: [Process] = []
    private var folder: String?
    private var ended: Error?

    init() { OpenSSHConnections.add(self) }

    /// `mkdtemp` makes it for this user alone.
    func makeFolder() throws -> String {
        var template = Array((NSTemporaryDirectory() + "muster-XXXXXX").utf8CString)
        guard mkdtemp(&template) != nil else { throw CocoaError(.fileWriteUnknown) }
        let path = String(decoding: template.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        lock.withLock { folder = path }
        return path
    }

    @discardableResult
    func start(
        _ program: String, _ arguments: [String], environment: [String: String] = [:], keepingErrors: Bool = false
    ) throws -> Running {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        // Nothing of this Mac's environment goes along: not its agent, not a helper to ask passwords.
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"].merging(environment) { $1 }
        let (input, output) = (Pipe(), Pipe())
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if keepingErrors, let folder = lock.withLock({ folder }) {
            FileManager.default.createFile(atPath: folder + "/errors", contents: nil)
            process.standardError = FileHandle(forWritingAtPath: folder + "/errors") ?? .nullDevice
        }
        // Writing to a program that has gone is an error to handle, not a signal that ends Muster.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let gone = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in gone.signal() }
        try lock.withLock {
            if let ended { throw ended }
            try process.run()
            processes.append(process)
        }
        return Running(process: process, input: input.fileHandleForWriting, output: output.fileHandleForReading, gone: gone)
    }

    func errors() -> String {
        guard let folder = lock.withLock({ folder }), let file = FileHandle(forReadingAtPath: folder + "/errors") else { return "" }
        defer { try? file.close() }
        return String(decoding: (try? file.read(upToCount: 8_192)) ?? Data(), as: UTF8.self)
    }

    func check() throws {
        if let ended = lock.withLock({ ended }) { throw ended }
    }

    func limit(to seconds: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.stop(because: RemoteError.timedOut)
        }
    }

    func stop(because reason: Error) {
        lock.withLock {
            if ended == nil { ended = reason }
            for process in processes where process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Nothing here has anything to save, so nothing is waited for: `ssh` closing is what tells the far
    /// side to stop, and an agent gone takes the key with it.
    func end() {
        let (left, folder) = lock.withLock {
            if ended == nil { ended = CancellationError() }
            return (processes, self.folder)
        }
        for process in left where process.isRunning { kill(process.processIdentifier, SIGKILL) }
        if let folder { try? FileManager.default.removeItem(atPath: folder) }
    }
}
#endif
