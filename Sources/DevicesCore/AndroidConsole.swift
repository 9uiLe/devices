import Darwin
import Foundation

/// One authenticated local connection per preview. The console takes physical screen coordinates.
final class AndroidConsole {
    private let socketFile: FileHandle
    private let rotation: Int
    private static let failure = DeviceError("Android emulator touch input is unavailable.")

    init(serial: String, rotation: Int) throws {
        guard (0...3).contains(rotation), let port = UInt16(serial.dropFirst("emulator-".count)),
              let instance = try ManagedDevices.runningEmulators()[serial],
              instance.ready, instance.ownsConsole(serial) else { throw Self.failure }
        self.rotation = rotation
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Self.failure }
        socketFile = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var enabled: Int32 = 1
        var timeout = timeval(tv_sec: 0, tv_usec: 500_000)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
        else { throw Self.failure }

        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_port = port.bigEndian
        let connected = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        // Verify the accepted socket before sending a token. A listening port alone can be reused.
        guard connected, try reply().contains("Authentication required"),
              instance.ownsConsole(serial, clientPort: UInt16(bigEndian: address.sin_port)) else { throw Self.failure }
        let path = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".emulator_console_auth_token")
        let token = try String(contentsOf: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains(where: \.isWhitespace) else { throw Self.failure }
        try command("auth \(token)")
        guard try command("help event mouse").contains("event mouse") else { throw Self.failure }
    }

    static func position(x: Int, y: Int, size: CGSize, rotation: Int) -> (Int, Int) {
        switch rotation {
        case 1: (Int(size.height) - 1 - y, x)
        case 2: (Int(size.width) - 1 - x, Int(size.height) - 1 - y)
        case 3: (y, Int(size.width) - 1 - x)
        default: (x, y)
        }
    }

    func send(_ phase: LiveTouch.Phase, x: Int, y: Int, size: CGSize) throws {
        let (px, py) = Self.position(x: x, y: y, size: size, rotation: rotation)
        try command("event mouse \(px) \(py) 0 \(phase == .up ? 0 : 1)")
    }

    @discardableResult
    private func command(_ text: String) throws -> String {
        try socketFile.write(contentsOf: Data((text + "\n").utf8))
        return try reply()
    }

    private func reply() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 1024)
        var response = Data()
        while response.count < 8192 {
            let count = recv(socketFile.fileDescriptor, &bytes, bytes.count, 0)
            guard count > 0 else { throw Self.failure }
            response.append(contentsOf: bytes.prefix(count))
            guard response.last == 10 else { continue }
            let text = String(decoding: response, as: UTF8.self)
            let last = text.split(whereSeparator: \.isNewline).last
            if last == "OK" { return text }
            if last?.hasPrefix("KO") == true { break }
        }
        throw Self.failure
    }
}
