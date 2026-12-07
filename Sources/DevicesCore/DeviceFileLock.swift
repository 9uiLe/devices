import Darwin
import Foundation

enum DeviceFileLockError: Error { case busy }

func withDeviceFileLock<T>(at file: URL, wait: Bool = true, _ body: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let descriptor = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    defer { close(descriptor) }
    while flock(descriptor, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
        if !wait && errno == EWOULDBLOCK { throw DeviceFileLockError.busy }
        if errno != EINTR { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
    return try body()
}
