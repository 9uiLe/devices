import Darwin
import Foundation
import SimulatorDisplay

/// A preview owns one connection and submits one event at a time off the main actor.
public final class LiveTouch {
    public enum Phase: String, Sendable { case down = "DOWN", move = "MOVE", up = "UP" }

    private enum Connection {
        case simulator(SimulatorTouch, metadata: URL, modified: Date?)
        case console(AndroidConsole)
        case android(AndroidShell)
    }

    private let connection: Connection

    public init(device: Device, androidRotation: Int? = nil) throws {
        switch device.platform {
        case .simulator:
            try ManagedDevices.require(device)
            guard let identifier = UUID(uuidString: device.identifier) else { throw DeviceError("Invalid simulator UUID.") }
            let metadata = SimulatorFrames.metadata(identifier)
            let modified = Self.modificationDate(metadata)
            connection = .simulator(try SimulatorTouch.open(
                developerDirectory: SimulatorFrames.developerDirectory, deviceIdentifier: identifier
            ), metadata: metadata, modified: modified)
        case .android:
            if let androidRotation, let console = try? AndroidConsole(serial: device.identifier, rotation: androidRotation) {
                connection = .console(console)
                return
            }
            try ManagedDevices.require(device)
            guard let adb = Devices.androidExecutable else { throw DeviceError("adb was not found.") }
            connection = .android(try AndroidShell(adb: adb, serial: device.identifier))
        }
    }

    // CoreSimulator rewrites device.plist on shutdown/boot even if the UI misses the transition.
    private static func modificationDate(_ metadata: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: metadata.path)[.modificationDate]) as? Date
    }

    public var canReuse: Bool {
        guard case .simulator(_, let metadata, let modified) = connection else { return true }
        return modified != nil && Self.modificationDate(metadata) == modified
    }

    var simulatorPointSize: CGSize? {
        guard case .simulator(let client, _, _) = connection,
              client.pointSize.width > 0, client.pointSize.height > 0 else { return nil }
        return client.pointSize
    }

    func pressLockButton() throws {
        try pressSimulatorButton { try $0.pressLockButton() }
    }

    func pressHomeButton() throws {
        try pressSimulatorButton { try $0.pressHomeButton() }
    }

    private func pressSimulatorButton(_ press: (SimulatorTouch) throws -> Void) throws {
        try Task.checkCancellation()
        guard case .simulator(let client, _, _) = connection, canReuse else {
            throw DeviceError("Simulator input connection changed.")
        }
        try press(client)
    }

    public func send(_ phase: Phase, x: Int, y: Int, in size: CGSize) throws {
        guard x >= 0, y >= 0, CGFloat(x) < size.width, CGFloat(y) < size.height else {
            throw DeviceError("Invalid input coordinate.")
        }
        switch connection {
        case .simulator(let client, _, _):
            try client.send(CGPoint(x: x, y: y), size: size, lifted: phase == .up)
        case .console(let console):
            try console.send(phase, x: x, y: y, size: size)
        case .android(let shell):
            try shell.send(phase, x: x, y: y)
        }
    }
}

private final class AndroidShell {
    private let process = Process()
    private let commands = Pipe()
    private let replies = Pipe()

    init(adb: URL, serial: String) throws {
        let fd = commands.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) != -1 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        process.executableURL = adb
        process.arguments = ["-s", serial, "shell", "-T"]
        process.standardInput = commands
        process.standardOutput = replies
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    deinit {
        try? commands.fileHandleForWriting.close()
        try? replies.fileHandleForReading.close()
        if process.isRunning { process.terminate() }
    }

    func send(_ phase: LiveTouch.Phase, x: Int, y: Int) throws {
        let command = "cmd input motionevent \(phase.rawValue) \(x) \(y) >&2 && printf Y || printf N\n"
        try commands.fileHandleForWriting.write(contentsOf: Data(command.utf8))
        var reply = pollfd(fd: replies.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var acknowledgement: UInt8 = 0
        guard poll(&reply, 1, 2000) > 0, read(reply.fd, &acknowledgement, 1) == 1,
              acknowledgement == UInt8(ascii: "Y") else {
            throw DeviceError("Android did not acknowledge the \(phase.rawValue) touch event.")
        }
    }
}

extension Devices {
    static func performSimulatorInput(_ action: DeviceAction, on device: Device) throws {
        let fallback: SimulatorAutomation.Command
        let start: (Int, Int)
        let end: (Int, Int)
        switch action {
        case .home:
            _ = try SimulatorAutomation.run(device, .home)
            return
        case .appearance:
            throw DeviceError("Appearance is not a touch operation.")
        case .tap(let x, let y):
            start = (Int(x), Int(y))
            end = start
            fallback = .tap(start.0, start.1)
        case .swipe(let x, let y, let u, let v):
            start = (Int(x), Int(y))
            end = (Int(u), Int(v))
            fallback = .swipe(start.0, start.1, end.0, end.1)
        }
        guard let touch = try? LiveTouch(device: device), let size = touch.simulatorPointSize else {
            _ = try SimulatorAutomation.run(device, fallback)
            return
        }
        guard CGFloat(end.0) < size.width, CGFloat(end.1) < size.height else {
            throw DeviceError("Invalid input coordinate.")
        }
        try touch.gesture(from: start, to: end, in: size)
    }
}

extension LiveTouch {
    enum Swipe: Int { case standard = 15, unlock = 9 }

    func gesture(from start: (Int, Int), to end: (Int, Int), in size: CGSize, swipe: Swipe = .standard) throws {
        try send(.down, x: start.0, y: start.1, in: size)
        do {
            if start == end {
                Thread.sleep(forTimeInterval: 0.04)
            } else {
                let steps = swipe.rawValue
                for step in 1...steps {
                    Thread.sleep(forTimeInterval: 1.0 / 60)
                    try send(.move, x: start.0 + (end.0 - start.0) * step / steps,
                             y: start.1 + (end.1 - start.1) * step / steps, in: size)
                }
            }
        } catch {
            try? send(.up, x: end.0, y: end.1, in: size)
            throw error
        }
        try send(.up, x: end.0, y: end.1, in: size)
    }
}
