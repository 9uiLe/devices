import Darwin
import Foundation
import SimulatorDisplay

/// A preview owns one connection and submits one event at a time off the main actor.
public final class LiveTouch {
    public enum Phase: String, Sendable { case down = "DOWN", move = "MOVE", up = "UP" }

    private enum Connection {
        case simulator(SimulatorTouch)
        case console(AndroidConsole)
        case android(AndroidShell)
    }

    private let connection: Connection

    public init(device: Device, androidRotation: Int? = nil) throws {
        switch device.platform {
        case .simulator:
            try ManagedDevices.require(device)
            guard let identifier = UUID(uuidString: device.identifier) else { throw DeviceError("Invalid simulator UUID.") }
            connection = .simulator(try SimulatorTouch.open(
                developerDirectory: SimulatorFrames.developerDirectory, deviceIdentifier: identifier
            ))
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

    public func send(_ phase: Phase, x: Int, y: Int, in size: CGSize) throws {
        guard x >= 0, y >= 0, CGFloat(x) < size.width, CGFloat(y) < size.height else {
            throw DeviceError("Invalid input coordinate.")
        }
        switch connection {
        case .simulator(let client):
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
