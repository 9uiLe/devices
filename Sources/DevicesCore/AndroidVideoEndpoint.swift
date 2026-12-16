import Foundation

package struct AndroidVideoEndpoint: Sendable {
    // MMAP streaming can crash older emulators on Apple Silicon (Google issue 537802959).
    private static let supportedBuild = "16970787"

    static func supports(emulator: String) -> Bool {
        let properties = URL(filePath: emulator).deletingLastPathComponent().appending(path: "source.properties")
        guard let text = try? String(contentsOf: properties, encoding: .utf8) else { return false }
        return text.split(whereSeparator: \.isNewline).contains("Pkg.BuildId=\(supportedBuild)")
    }

    private let instance: ManagedDevices.AndroidInstance
    package let port: UInt16
    package let token: String

    package init?(serial: String, startedAt: UInt64) {
        guard let instance = try? ManagedDevices.runningEmulators()[serial], instance.sessionID != nil,
              instance.ready, instance.startSeconds * 1_000_000 + instance.startMicroseconds == startedAt,
              instance.ownsConsole(serial) else { return nil }
        let home = ProcessInfo.processInfo.environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        let path = URL(filePath: home).appending(path: "Library/Caches/TemporaryItems/avd/running/pid_\(instance.pid).ini")
        guard let record = try? String(contentsOf: path, encoding: .utf8) else { return nil }
        var fields = [Substring: Substring]()
        for line in record.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            fields[line[..<separator]] = line[line.index(after: separator)...]
        }
        guard fields["emulator.build"] == Substring(Self.supportedBuild),
              let console = fields["port.serial"], serial == "emulator-" + console,
              fields["avd.name"] == Substring(instance.avd),
              let rawPort = fields["grpc.port"], let port = UInt16(rawPort), port != 0,
              let token = fields["grpc.token"], !token.isEmpty, token.utf8.count <= 1024,
              token.utf8.allSatisfy({ (33...126).contains($0) }),
              instance.ownsSocket(port: port) else { return nil }
        self.instance = instance
        self.port = port
        self.token = String(token)
    }

    package func ownsConnection(clientPort: UInt16) -> Bool {
        // A successful TCP connect can precede accept() in the emulator.
        let deadline = ContinuousClock.now + .milliseconds(100)
        repeat {
            if instance.ownsSocket(port: port, clientPort: clientPort) { return true }
            Thread.sleep(forTimeInterval: 0.001)
        } while ContinuousClock.now < deadline
        return false
    }
}
