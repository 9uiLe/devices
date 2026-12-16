import CryptoKit
import Darwin
import Foundation

public enum SimulatorAutomation {
    public enum Command {
        case home, describe, tapLabel(String), tapID(String), type(String)
        case tap(Int, Int), swipe(Int, Int, Int, Int)
        case preview(startX: Double, startY: Double, endX: Double, endY: Double, duration: Double)

        fileprivate var request: [String: Any] {
            switch self {
            case .home: ["command": "home"]
            case .describe: ["command": "describe"]
            case .tapLabel(let label): ["command": "tapLabel", "value": label]
            case .tapID(let identifier): ["command": "tapID", "value": identifier]
            case .type(let text): ["command": "type", "value": text]
            case .tap(let x, let y): ["command": "tap", "points": [x, y]]
            case .swipe(let x1, let y1, let x2, let y2): ["command": "swipe", "points": [x1, y1, x2, y2]]
            case .preview(let x1, let y1, let x2, let y2, let duration):
                ["command": "preview", "points": [x1, y1, x2, y2, duration]]
            }
        }
    }

    public static func run(_ device: Device, _ command: Command) throws -> Data {
        guard device.platform == .simulator, device.isReady, let id = UUID(uuidString: device.identifier) else {
            throw DeviceError("Choose a booted iOS simulator.")
        }
        try ManagedDevices.require(device)
        try requireBooted(id)
        let cache = ManagedDevices.directory.appending(path: "SimulatorAutomation", directoryHint: .isDirectory)
        let products = try runnerProducts(in: cache)
        return try withDeviceFileLock(at: cache.appending(path: "\(id.uuidString).lock")) {
            let mailbox = try activeMailbox(cache: cache, products: products, id: id)
            let response = try mailbox.send(JSONSerialization.data(withJSONObject: command.request))
            if let error = response["error"] as? String { throw DeviceError(error) }
            if let tree = response["tree"] { return try JSONSerialization.data(withJSONObject: tree, options: [.sortedKeys]) }
            return Data()
        }
    }

    private static func requireBooted(_ id: UUID) throws {
        struct SimulatorState: Decodable { let state: Int }
        let stateFile = SimulatorFrames.metadata(id)
        if let data = try? Data(contentsOf: stateFile),
           let metadata = try? PropertyListDecoder().decode(SimulatorState.self, from: data) {
            // CoreSimulator's persisted SimDeviceState value for a booted device.
            guard metadata.state == 3 else { throw DeviceError("Choose a booted iOS simulator.") }
            return
        }
        try timedXcrun(["simctl", "getenv", id.uuidString, "HOME"], timeout: 25, task: "check the booted iOS simulator")
    }

    private static func activeMailbox(cache: URL, products: URL, id: UUID) throws -> Mailbox {
        let manager = FileManager.default
        let devices = cache.appending(path: "workers", directoryHint: .isDirectory)
        let device = devices.appending(path: id.uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: device, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let existing = try manager.contentsOfDirectory(at: device, includingPropertiesForKeys: nil)
        let version = products.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        for directory in existing where directory.lastPathComponent.hasPrefix(version + "-") {
            let mailbox = Mailbox(directory: directory)
            if mailbox.isReady { return mailbox }
        }
        let retiring = existing.map { Mailbox(directory: $0) }.filter { !$0.hasEnded }
        for mailbox in retiring { mailbox.stop() }
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        while retiring.contains(where: { !$0.hasEnded }), ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
        for directory in existing where Mailbox(directory: directory).hasEnded {
            try? manager.removeItem(at: directory)
        }
        let directory = device.appending(path: version + "-" + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let mailbox = Mailbox(directory: directory)
        do {
            let configuration = directory.appending(path: "Command.xctestrun")
            try runnerConfiguration(products: products, mailbox: directory).write(to: configuration)
            let arguments = ["test-without-building", "-xctestrun", configuration.path,
                             "-destination", "platform=iOS Simulator,id=\(id.uuidString)", "-destination-timeout", "5",
                             "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                             "-resultBundlePath", directory.appending(path: "Tests.xcresult").path]
            // The short-lived CLI can exit while XCTest serves subsequent calls.
            try mailbox.launch("/usr/bin/xcrun", arguments: ["xcodebuild", "-quiet"] + arguments)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
        do {
            try mailbox.waitUntilReady()
            return mailbox
        } catch {
            mailbox.stop()
            throw error
        }
    }

    struct Mailbox {
        let directory: URL
        let manager = FileManager.default

        var hasEnded: Bool { manager.fileExists(atPath: directory.appending(path: "ended").path) }
        var isReady: Bool {
            let ready = directory.appending(path: "ready")
            let renewed = try? ready.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return renewed.map { Date().timeIntervalSince($0) < 40 } == true &&
                !manager.fileExists(atPath: directory.appending(path: "stop").path) && !hasEnded
        }

        func launch(_ executable: String, arguments: [String]) throws {
            let process = launchProcess()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            let script = try runnerResources().appending(path: "Supervise.sh")
            process.arguments = [script.path, directory.path, executable] + arguments
            try process.run()
        }

        func stop() { try? Data().write(to: directory.appending(path: "stop"), options: .atomic) }

        func waitUntilReady(timeout: TimeInterval = 40) throws {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while !hasEnded, ProcessInfo.processInfo.systemUptime < deadline {
                if isReady { return }
                Thread.sleep(forTimeInterval: 0.025)
            }
            throw DeviceError(hasEnded ? "Xcode could not start simulator automation." : "Timed out starting simulator automation.")
        }

        func send(_ data: Data, timeout: TimeInterval = 10) throws -> [String: Any] {
            let id = UUID().uuidString
            let command = directory.appending(path: "requests/\(id)", directoryHint: .isDirectory)
            try manager.createDirectory(at: command, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: command) }
            let request = command.appending(path: "request.json")
            let response = command.appending(path: "response.json")
            try data.write(to: request)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: request.path)
            try Data(id.utf8).write(to: directory.appending(path: "next"), options: .atomic)
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while !hasEnded, ProcessInfo.processInfo.systemUptime < deadline {
                if let output = try? Data(contentsOf: response) {
                    guard let decoded = try JSONSerialization.jsonObject(with: output) as? [String: Any] else {
                        throw DeviceError("Could not read the simulator automation response.")
                    }
                    return decoded
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            stop()
            throw DeviceError(hasEnded ? "Simulator automation exited before responding." : "Timed out waiting for simulator automation.")
        }
    }

    private final class ResourceLocator {}

    private static func runnerResources() throws -> URL {
        // A CLI copied without its resource bundle should report an error instead of trapping in Bundle.module.
        let host = Bundle(for: ResourceLocator.self)
        let roots = [Bundle.main.resourceURL, Bundle.main.bundleURL, host.resourceURL,
                     host.bundleURL.deletingLastPathComponent()]
        for root in roots.compactMap({ $0 }) {
            let url = root.appending(path: "Devices_DevicesCore.bundle", directoryHint: .isDirectory)
            if let resource = Bundle(url: url)?.url(forResource: "SimulatorRunner", withExtension: nil) {
                return resource
            }
        }
        #if DEBUG
        if let resource = Bundle.module.url(forResource: "SimulatorRunner", withExtension: nil) {
            return resource
        }
        #endif
        throw DeviceError("Simulator automation resources are missing. Copy Devices_DevicesCore.bundle alongside devices.")
    }

    private static func runnerProducts(in cache: URL) throws -> URL {
        let resource = try runnerResources()
        let project = resource.appending(path: "Runner.xcodeproj")
        var key = SHA256()
        key.update(data: try Data(contentsOf: project.appending(path: "project.pbxproj")))
        key.update(data: try Data(contentsOf: resource.appending(path: "Runner.m")))
        key.update(data: try Data(contentsOf: resource.appending(path: "Supervise.sh")))
        // The simulator test host contains XCTest libraries copied from this Xcode.
        let toolchain = try Devices.xcrun(["--find", "xcodebuild"])
        key.update(data: toolchain)
        let toolchainPath = String(decoding: toolchain, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let version = URL(fileURLWithPath: toolchainPath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "version.plist")
        if let versionData = try? Data(contentsOf: version) { key.update(data: versionData) }
        let digest = key.finalize().map { String(format: "%02x", $0) }.joined()
        return try withDeviceFileLock(at: cache.appending(path: "build.lock")) {
            let derived = cache.appending(path: digest)
            let products = derived.appending(path: "Build/Products")
            let ready = derived.appending(path: "ready")
            if !FileManager.default.fileExists(atPath: ready.path) {
                try timedXcrun(["xcodebuild", "-quiet", "build-for-testing", "-project", project.path, "-scheme", "DevicesSimulatorRunner",
                                "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived.path],
                               timeout: 120, task: "build simulator automation")
                try Data().write(to: ready, options: .atomic)
            }
            return products
        }
    }

    private static func runnerConfiguration(products: URL, mailbox: URL) throws -> Data {
        let files = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
        guard let template = files.first(where: { $0.pathExtension == "xctestrun" }),
              var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: template), format: nil) as? [String: Any],
              var configurations = plist["TestConfigurations"] as? [[String: Any]], configurations.count == 1,
              var targets = configurations[0]["TestTargets"] as? [[String: Any]], targets.count == 1 else {
            throw DeviceError("Xcode did not generate the expected simulator automation configuration.")
        }
        var environment = targets[0]["EnvironmentVariables"] as? [String: String] ?? [:]
        environment["DEVICES_SIMULATOR_MAILBOX"] = mailbox.path
        targets[0]["EnvironmentVariables"] = environment
        configurations[0]["TestTargets"] = targets
        plist["TestConfigurations"] = configurations
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let path = products.path.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return Data(String(decoding: xml, as: UTF8.self).replacingOccurrences(of: "__TESTROOT__", with: path).utf8)
    }

    private static func launchProcess() -> Process {
        let process = Process()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    private static func timedXcrun(_ arguments: [String], timeout: Double, task: String) throws {
        let process = launchProcess()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = arguments
        let completed = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in completed.signal() }
        try process.run()
        if completed.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if completed.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            throw DeviceError("Timed out trying to \(task).")
        }
        guard process.terminationStatus == 0 else {
            throw DeviceError("Could not \(task) (exit \(process.terminationStatus)).")
        }
    }
}
