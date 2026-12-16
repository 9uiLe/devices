import Foundation
import IOSurface
import SimulatorDisplay

public enum SimulatorFrames {
    public static func open(
        _ device: Device, receive: @escaping @Sendable (IOSurfaceRef) -> Void
    ) throws -> SimulatorDisplayCapture {
        guard device.platform == .simulator, let identifier = UUID(uuidString: device.identifier) else {
            throw SimulatorFrameError.invalidTarget
        }
        return try SimulatorDisplayCapture.open(
            developerDirectory: developerDirectory,
            deviceIdentifier: identifier,
            frame: receive
        )
    }

    static func metadata(_ identifier: UUID) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Developer/CoreSimulator/Devices/\(identifier.uuidString)/device.plist")
    }

    static let developerDirectory: String = {
        if let configured = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !configured.isEmpty {
            return configured.hasSuffix(".app") ? configured + "/Contents/Developer" : configured
        }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    private enum SimulatorFrameError: LocalizedError {
        case invalidTarget

        var errorDescription: String? { "Select an Apple simulator." }
    }
}
