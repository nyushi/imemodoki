import Darwin
import Foundation

/// TIS and the optional login item may launch the server concurrently. The
/// no-argument server owns this advisory lock for its lifetime; setup, MCP,
/// dictionary and conversion/prediction helpers do not acquire it. Kernel
/// close/exit releases it without relying on a stale PID or deleting the file.
final class ServerRunLock {
    private let fd: Int32
    private init(_ fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func acquire(in directory: URL) throws -> ServerRunLock? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("server.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw posixError() }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let error = posixError()
            close(fd)
            throw error
        }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_uid == getuid() else {
            close(fd)
            throw POSIXError(.EACCES)
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            close(fd)
            if error == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        return ServerRunLock(fd)
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
