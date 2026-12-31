import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Sockets that are files on this machine, for what must not be on a network: the workspace beside the
/// server, and its owner's commands. One connection carries one request and one answer, each a 4-byte
/// big-endian length and that much JSON, as `remote/workspace.py` has it.
enum UnixSocket {
    enum Problem: Error, Equatable { case unreachable, dropped, timedOut, tooLarge }

    private static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path), !bytes.contains(0) else {
            throw ServerProblem("The path of a socket is too long: \(path)")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    private static func make() throws -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        #endif
        guard fd >= 0 else { throw POSIXProblem("socket", "") }
        #if canImport(Darwin)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Writing to someone who has gone is an error to handle, not a signal that ends the process.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return fd
    }

    static func connect(to path: String) throws -> Int32 {
        let fd = try make()
        #if canImport(Darwin)
        let joined = try withAddress(path) { Darwin.connect(fd, $0, $1) }
        #else
        let joined = try withAddress(path) { Glibc.connect(fd, $0, $1) }
        #endif
        guard joined == 0 else {
            close(fd)
            throw Problem.unreachable
        }
        return fd
    }

    /// Listens where only this user can knock. What an earlier run left at `path` is taken away, and only if
    /// it is a socket.
    static func listen(at path: String) throws -> Int32 {
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK else { throw ServerProblem("There is something else at \(path).") }
            unlink(path)
        }
        let fd = try make()
        // Nobody else ever sees it open, not even for a moment.
        let mask = umask(0o177)
        defer { umask(mask) }
        #if canImport(Darwin)
        let bound = try withAddress(path) { Darwin.bind(fd, $0, $1) } == 0 && Darwin.listen(fd, 16) == 0
        #else
        let bound = try withAddress(path) { Glibc.bind(fd, $0, $1) } == 0 && Glibc.listen(fd, 16) == 0
        #endif
        guard bound else {
            let problem = POSIXProblem("bind", path)
            close(fd)
            throw problem
        }
        return fd
    }

    /// Who is at the other end, as the kernel knows it.
    static func user(at fd: Int32) -> uid_t? {
        #if canImport(Darwin)
        var (user, group) = (uid_t(), gid_t())
        return getpeereid(fd, &user, &group) == 0 ? user : nil
        #else
        // `struct ucred`: a process, a user and a group, 32 bits each.
        var peer: [UInt32] = [0, 0, 0]
        var size = socklen_t(12)
        return getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0 && size == 12 ? peer[1] : nil
        #endif
    }

    /// Waits until `fd` can be read or written. `deadline` is when to give up.
    private static func wait(_ fd: Int32, for event: Int32, until deadline: Date) throws {
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw Problem.timedOut }
            var one = pollfd(fd: fd, events: Int16(event), revents: 0)
            let ready = poll(&one, 1, Int32(min(left * 1_000 + 1, 60_000)))
            if ready > 0 { return }
            if ready < 0, errno != EINTR { throw Problem.dropped }
        }
    }

    static func send(_ data: Data, on fd: Int32, until deadline: Date) throws {
        var size = UInt32(data.count).bigEndian
        let all = Data(bytes: &size, count: 4) + data
        try all.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                try wait(fd, for: Int32(POLLOUT), until: deadline)
                #if canImport(Darwin)
                let count = Darwin.send(fd, bytes.baseAddress! + sent, bytes.count - sent, 0)
                #else
                let count = Glibc.send(fd, bytes.baseAddress! + sent, bytes.count - sent, Int32(MSG_NOSIGNAL))
                #endif
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                guard count > 0 else { throw Problem.dropped }
                sent += count
            }
        }
    }

    static func receive(on fd: Int32, atMost limit: Int, until deadline: Date) throws -> Data {
        func exactly(_ wanted: Int) throws -> Data {
            var data = Data(capacity: min(wanted, 1 << 20))
            var piece = [UInt8](repeating: 0, count: 65_536)
            while data.count < wanted {
                try wait(fd, for: Int32(POLLIN), until: deadline)
                let count = recv(fd, &piece, min(piece.count, wanted - data.count), 0)
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                guard count > 0 else { throw Problem.dropped }
                data.append(contentsOf: piece.prefix(count))
            }
            return data
        }
        let size = try exactly(4).reduce(0) { $0 << 8 | Int($1) }
        guard size <= limit else { throw Problem.tooLarge }
        return try exactly(size)
    }

    /// Ends whatever waits on `fd`, from another thread. Closing it is for whoever opened it.
    static func hangUp(_ fd: Int32) {
        #if canImport(Darwin)
        _ = shutdown(fd, SHUT_RDWR)
        #else
        _ = shutdown(fd, Int32(SHUT_RDWR))
        #endif
    }
}

/// Reaches a workspace that is beside the server, through its socket (ADR 0078). The workspace has no
/// network, and this is all the two share.
struct SocketTransport: RemoteTransport {
    let path: String

    /// The connection of one request, so that it can be hung up on: that is how the workspace is told to stop.
    private final class Line: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32?
        private var isOver = false

        func open(_ path: String) throws -> Int32 {
            let new = try UnixSocket.connect(to: path)
            return try lock.withLock {
                guard !isOver else {
                    close(new)
                    throw CancellationError()
                }
                fd = new
                return new
            }
        }

        func end() {
            lock.withLock {
                if let fd { close(fd) }
                fd = nil
            }
        }

        func hangUp() {
            lock.withLock {
                isOver = true
                if let fd { UnixSocket.hangUp(fd) }
            }
        }

        var wasHungUp: Bool { lock.withLock { isOver } }
    }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
        let (line, path) = (Line(), path)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(with: Swift.Result {
                        defer { line.end() }
                        do {
                            let deadline = Date().addingTimeInterval(timeout)
                            let fd = try line.open(path)
                            try UnixSocket.send(request, on: fd, until: deadline)
                            return try UnixSocket.receive(on: fd, atMost: RemoteConnection.maxFrame, until: deadline)
                        } catch {
                            if line.wasHungUp { throw CancellationError() }
                            switch error as? UnixSocket.Problem {
                            case .unreachable?: throw RemoteError.unreachable
                            case .timedOut?: throw RemoteError.timedOut
                            case .tooLarge?: throw RemoteError.badAnswer
                            case .dropped?: throw RemoteError.dropped
                            case nil: throw error
                            }
                        }
                    })
                }
            }
        } onCancel: { line.hangUp() }
    }
}
