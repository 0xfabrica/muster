import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A file that is either the old one or the new one, whole, whenever the power goes.
enum DurableFile {
    static func write(_ data: Data, to file: URL) throws {
        let folder = file.deletingLastPathComponent().path
        let new = file.path + ".new"
        unlink(new)
        let fd = open(new, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXProblem("open", new) }
        do {
            defer { close(fd) }
            try data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    #if canImport(Darwin)
                    let count = Darwin.write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                    #else
                    let count = Glibc.write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                    #endif
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw POSIXProblem("write", new)
                    }
                    sent += count
                }
            }
            guard fsync(fd) == 0 else { throw POSIXProblem("fsync", new) }
        } catch {
            unlink(new)
            throw error
        }
        guard rename(new, file.path) == 0 else {
            let problem = POSIXProblem("rename", file.path)
            unlink(new)
            throw problem
        }
        // The new name is in the folder, which has to reach the disk too.
        let parent = open(folder, O_RDONLY | O_CLOEXEC)
        guard parent >= 0 else { throw POSIXProblem("open", folder) }
        defer { close(parent) }
        guard fsync(parent) == 0 else { throw POSIXProblem("fsync", folder) }
    }
}

/// What the system said, without saying more than where.
struct POSIXProblem: LocalizedError {
    let errorDescription: String?
    let code: Int32

    init(_ call: String, _ path: String) {
        code = errno
        errorDescription = "\((path as NSString).lastPathComponent): \(call) failed, \(String(cString: strerror(code)))"
    }
}

/// Held for as long as the process lives, so two servers never run on the same data. The system lets go
/// of it however the process ends.
final class ServerLock {
    private let fd: Int32

    init(_ file: URL) throws {
        fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXProblem("open", file.path) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw ServerProblem("Another Muster Server is already running on this data.")
        }
    }

    deinit { close(fd) }
}
