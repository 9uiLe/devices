import Darwin
import Foundation
import os

enum ScreenFrames {
    private static let readers = DispatchQueue(
        label: "screen-frame-readers", qos: .userInitiated, attributes: .concurrent
    )

    static func open(
        executable: URL, arguments: [String],
        initialTimeout: Duration = .seconds(5), frameTimeout: Duration = .seconds(3)
    ) throws -> AsyncThrowingStream<Data, any Error> {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { throw posixError(errno) }
        let reader = descriptors[0]
        let writer = descriptors[1]
        defer { close(writer) }

        let child: pid_t
        do {
            guard fcntl(reader, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(writer, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else { throw posixError(errno) }
            child = try spawn(executable: executable, arguments: arguments, writer: writer)
        } catch {
            close(reader)
            throw error
        }
        let firstDeadline = ContinuousClock.now + initialTimeout
        let cancellation = OSAllocatedUnfairLock(initialState: false)

        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.onTermination = { _ in cancellation.withLock { $0 = true } }
            readers.async {
                let result = Result {
                    var deadline = firstDeadline
                    while true {
                        let header = try read(4, from: reader, until: deadline, cancellation: cancellation)
                        let length = header.reduce(0) { ($0 << 8) | Int($1) }
                        guard (1...16_777_216).contains(length) else { throw StreamError.ended }
                        let frame = try read(length, from: reader, until: deadline, cancellation: cancellation)
                        if case .terminated = continuation.yield(frame) { return }
                        deadline = ContinuousClock.now + frameTimeout
                    }
                }

                close(reader)
                // This worker alone reaps the child, so its PID cannot be reused before the signal.
                kill(child, SIGKILL)
                while waitpid(child, nil, 0) == -1 && errno == EINTR {}
                switch result {
                case .success: continuation.finish()
                case .failure(let error): continuation.finish(throwing: error)
                }
            }
        }
    }

    private static func spawn(executable: URL, arguments: [String], writer: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0))

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))

        let path = executable.path
        var argv = ([path] + arguments).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        guard argv.allSatisfy({ $0 != nil }) else { throw posixError(ENOMEM) }
        argv.append(nil)
        var child: pid_t = 0
        try check(posix_spawn(&child, path, &actions, &attributes, &argv, environ))
        return child
    }

    private static func read(
        _ size: Int, from reader: Int32, until deadline: ContinuousClock.Instant,
        cancellation: OSAllocatedUnfairLock<Bool>
    ) throws -> Data {
        var data = Data(count: size)
        try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let base = buffer.baseAddress else { throw StreamError.ended }
            var offset = 0
            var descriptor = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
            while offset < size {
                let remaining = try timeRemaining(until: deadline, cancellation: cancellation)
                let slice = (min(remaining, .milliseconds(50)) * 1_000).components
                let milliseconds = slice.seconds + (slice.attoseconds > 0 ? 1 : 0)
                let ready = poll(&descriptor, 1, Int32(milliseconds))
                if ready == 0 || (ready == -1 && errno == EINTR) { continue }
                guard ready > 0 else { throw posixError(errno) }

                let count = Darwin.read(reader, base.advanced(by: offset), size - offset)
                if count == -1 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count >= 0 else { throw posixError(errno) }
                guard count > 0 else { throw StreamError.ended }
                offset += count
            }
            _ = try timeRemaining(until: deadline, cancellation: cancellation)
        }
        return data
    }

    private static func timeRemaining(
        until deadline: ContinuousClock.Instant, cancellation: OSAllocatedUnfairLock<Bool>
    ) throws -> Duration {
        if cancellation.withLock({ $0 }) { throw CancellationError() }
        let remaining = deadline - ContinuousClock.now
        guard remaining > .zero else { throw StreamError.timedOut }
        return remaining
    }

    private static func check(_ status: Int32) throws {
        if status != 0 { throw posixError(status) }
    }

    private static func posixError(_ status: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO)
    }

    private enum StreamError: LocalizedError {
        case ended
        case timedOut

        var errorDescription: String? {
            switch self {
            case .ended: "ライブ映像が停止しました。"
            case .timedOut: "ライブ映像の受信がタイムアウトしました。"
            }
        }
    }
}
