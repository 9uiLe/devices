import Foundation

public final class InteractiveRecording: Sendable {
    private enum Recorder: Sendable {
        case simulator(Process, AsyncStream<Int32>)
        case android(AndroidRecording)
    }

    private let recorder: Recorder
    private let androidUse: AndroidUse?
    private let directory: URL
    public let file: URL

    public init(device: Device) throws {
        try ManagedDevices.require(device)
        androidUse = try Devices.beginAndroidUse(device)
        let manager = FileManager.default
        directory = manager.temporaryDirectory.appendingPathComponent("devices-\(UUID())", isDirectory: true)
        file = directory.appendingPathComponent(device.platform == .simulator ? "recording.mov" : "recording.mp4")
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            switch device.platform {
            case .simulator:
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
                process.arguments = ["simctl", "io", device.identifier, "recordVideo", "--codec=h264", file.path]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                let diagnostics = directory.appendingPathComponent("diagnostics")
                try Data().write(to: diagnostics)
                let errors = try FileHandle(forWritingTo: diagnostics)
                defer { try? errors.close() }
                process.standardError = errors
                let (statuses, continuation) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
                process.terminationHandler = { process in
                    continuation.yield(process.terminationStatus)
                    continuation.finish()
                }
                try process.run()
                recorder = .simulator(process, statuses)
            case .android:
                recorder = .android(try AndroidRecording(device: device))
            }
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    public func stop() {
        switch recorder {
        case .simulator(let process, _):
            if process.isRunning { process.interrupt() }
        case .android(let recording):
            recording.stop()
        }
    }

    public func finish() async throws {
        switch recorder {
        case .simulator(_, let statuses):
            var iterator = statuses.makeAsyncIterator()
            guard let status = await iterator.next() else { throw CancellationError() }
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
                let diagnostics = directory.appendingPathComponent("diagnostics")
                let message = (try? String(contentsOf: diagnostics, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw DeviceError(message.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "The device did not return a recording (status \(status)).")
            }
        case .android(let recording):
            try await recording.finish(to: file)
        }
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(at: directory)
    }
}
