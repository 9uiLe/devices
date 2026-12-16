import Foundation

public struct Device: Codable, Identifiable, Hashable, Sendable {
    public enum Platform: String, Codable, Sendable {
        case simulator
        case android
    }

    public let identifier: String
    public let name: String
    public let platform: Platform
    public let state: String
    public let isReady: Bool

    public var id: String { "\(platform.rawValue):\(identifier)" }
    public var canBoot: Bool { platform == .simulator }

    private enum IdentityKey: String, CodingKey { case id }

    public func encode(to encoder: Encoder) throws {
        var identity = encoder.container(keyedBy: IdentityKey.self)
        try identity.encode(id, forKey: .id)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(identifier, forKey: .identifier)
        try fields.encode(name, forKey: .name)
        try fields.encode(platform, forKey: .platform)
        try fields.encode(state, forKey: .state)
        try fields.encode(isReady, forKey: .isReady)
    }

    private enum CodingKeys: String, CodingKey {
        case identifier, name, platform, state, isReady
    }

    public init(identifier: String, name: String, platform: Platform, state: String, isReady: Bool) {
        self.identifier = identifier
        self.name = name
        self.platform = platform
        self.state = state
        self.isReady = isReady
    }
}

public struct Inventory: Codable, Equatable, Sendable {
    public let devices: [Device]
    public let issues: [String]

    public init(devices: [Device], issues: [String]) {
        self.devices = devices
        self.issues = issues
    }
}

public struct InstalledApp: Encodable, Sendable {
    public let id: String
    public let name: String?
}

public enum Devices {
    private static let fixtureIDs = (Bundle.main.object(forInfoDictionaryKey: "DevicesFixtureIDs") as? [String]).map(Set.init)

    @discardableResult
    static func xcrun(_ arguments: [String]) throws -> Data {
        try run("/usr/bin/xcrun", arguments)
    }

    public static func inventory(reuseAndroidReadiness: Bool = false) -> Inventory {
        do {
            let simulators = Set(try ManagedDevices.simulators().map(\.uuidString))
            let emulators = try ManagedDevices.connectedEmulators()
            let inventory: Inventory = try RustCore.decode(.inventory(adb: adbPath, simulators: simulators, emulators: emulators,
                                                                     reuseAndroidReadiness: reuseAndroidReadiness))
            guard let fixtureIDs else { return inventory }
            return Inventory(devices: inventory.devices.filter { fixtureIDs.contains($0.id) }, issues: inventory.issues)
        } catch {
            return Inventory(devices: [], issues: [error.localizedDescription])
        }
    }

    public static func execute(
        _ action: DeviceAction, members: [GroupMember], inventory: Inventory
    ) throws -> [OperationReceipt] {
        let jobs = members.map { member in
            let device = inventory.devices.first(where: member.matches).flatMap { device in
                (try? ManagedDevices.require(device)) != nil ? device : nil
            }
            return RustCore.Job(member: member, device: device, action: action)
        }
        return try RustCore.decode(.execute(jobs: jobs, adb: adbPath, axe: axePath))
    }

    private static func execute(_ action: DeviceAction, on device: Device) throws {
        let member = GroupMember(device: device)
        let receipts = try execute(action, members: [member], inventory: Inventory(devices: [device], issues: []))
        guard let receipt = receipts.first else { throw DeviceError("Missing device operation result.") }
        switch receipt.outcome {
        case .completed: return
        case .unavailable(let reason), .failed(let reason): throw DeviceError(reason)
        }
    }

    private static func inputCoordinate(_ value: Int) throws -> UInt32 {
        guard let coordinate = UInt32(exactly: value) else {
            throw DeviceError("Invalid input coordinate.")
        }
        return coordinate
    }

    public static func boot(_ device: Device, wait: Bool = true) throws {
        guard device.canBoot else { throw DeviceError("Only simulators support boot.") }
        if wait {
            try xcrun(["simctl", "bootstatus", device.identifier, "-b"])
        } else if device.state != "Booted" && device.state != "Booting" {
            do {
                try xcrun(["simctl", "boot", device.identifier])
            } catch {
                let state = inventory().devices.first { $0.id == device.id }?.state
                if state != "Booted" && state != "Booting" { throw error }
            }
        }
    }

    public static func operationTarget(_ id: String) throws -> Device {
        let device = try parseDeviceID(id)
        try ManagedDevices.require(device)
        return device
    }

    static func parseDeviceID(_ id: String) throws -> Device {
        let parts = id.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let platform = Device.Platform(rawValue: String(parts[0])) else {
            throw DeviceError("Use a device ID from 'devices list'.")
        }
        let value = String(parts[1])
        let identifier: String
        switch platform {
        case .simulator:
            guard let uuid = UUID(uuidString: value) else { throw DeviceError("Invalid simulator UUID.") }
            identifier = uuid.uuidString
        case .android:
            guard value.range(of: #"^emulator-[0-9]{4,5}$"#, options: .regularExpression) != nil else {
                throw DeviceError("Invalid Android emulator serial.")
            }
            identifier = value
        }
        return Device(identifier: identifier, name: identifier, platform: platform, state: "", isReady: true)
    }

    public static func screenshot(_ device: Device) throws -> Data {
        let image: Data
        switch device.platform {
        case .simulator:
            image = try capturePNG { path in
                try xcrun(["simctl", "io", device.identifier, "screenshot", path])
            }
        case .android:
            image = try android(device, ["exec-out", "screencap", "-p"])
        }
        guard image.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) else {
            throw DeviceError("The device did not return a PNG screenshot.")
        }
        return image
    }

    public static func record(_ device: Device, seconds: Int, to destination: URL) throws {
        guard (1...30).contains(seconds), destination.pathExtension.lowercased() == "mp4" else {
            throw DeviceError("Choose a recording length from 1 to 30 seconds and an .mp4 filename.")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw DeviceError("A file already exists at the recording destination.")
        }
        try withTemporaryDirectory { directory in
            let output = directory.appendingPathComponent("recording.mp4")
            switch device.platform {
            case .simulator:
                try coreDevice(
                    device, ["capture", "screen-record"],
                    ["--destination", output.path, "--duration", String(seconds)],
                    timeout: seconds + 25
                )
            case .android:
                let remote = "/data/local/tmp/devices-\(UUID().uuidString).mp4"
                defer { _ = try? androidShell(device, ["rm", "-f", remote]) }
                try androidShell(device, ["screenrecord", "--time-limit", String(seconds), remote])
                try android(device, ["pull", remote, output.path])
            }
            let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let bytes, bytes > 0 else { throw DeviceError("The device did not return a recording.") }
            try FileManager.default.copyItem(at: output, to: destination)
        }
    }

    public static func launch(_ device: Device, bundleID: String) throws {
        let identifierCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_")
        guard !bundleID.isEmpty, !bundleID.hasPrefix("-"),
              bundleID.unicodeScalars.allSatisfy(identifierCharacters.contains) else {
            throw DeviceError("Enter an application bundle identifier or Android package name.")
        }
        switch device.platform {
        case .simulator:
            try xcrun(["simctl", "launch", device.identifier, bundleID])
        case .android:
            let launcher = ["-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER"]
            let resolution = try androidShell(device, ["cmd", "package", "resolve-activity", "--brief"] + launcher + ["-p", bundleID])
            guard let component = String(decoding: resolution, as: UTF8.self).split(whereSeparator: \.isNewline).last,
                  component.hasPrefix(bundleID + "/") else {
                throw DeviceError("Android could not find a launcher activity for \(bundleID).")
            }
            let output = try androidShell(device, [
                "am", "start", "-W",
            ] + launcher + ["-n", String(component)])
            guard String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).contains("Status: ok") else {
                throw DeviceError("Android could not launch \(bundleID).")
            }
        }
    }

    public static func installAPK(_ device: Device, from file: URL) throws {
        guard device.platform == .android else {
            throw DeviceError("Installing an APK requires an Android emulator.")
        }
        guard file.pathExtension.lowercased() == "apk",
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw DeviceError("Select an APK file to install.")
        }
        let output = try android(device, ["install", "-r", file.path])
        guard String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).contains("Success") else {
            throw DeviceError("Android did not report a successful installation.")
        }
    }

    public static func installedApps(_ device: Device) throws -> [InstalledApp] {
        let apps: [InstalledApp]
        switch device.platform {
        case .simulator:
            let data = try coreDevice(device, ["info", "apps"], ["--include-default-apps", "--quiet", "--json-output", "-"])
            apps = try JSONDecoder().decode(AppleApps.self, from: data).result.apps.map {
                InstalledApp(id: $0.bundleIdentifier, name: $0.name)
            }
        case .android:
            let data = try androidShell(device, ["pm", "list", "packages"])
            apps = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
                guard line.hasPrefix("package:") else { return nil }
                return InstalledApp(id: String(line.dropFirst("package:".count)), name: nil)
            }
        }
        return apps.sorted { $0.id < $1.id }
    }

    public static func openURL(_ device: Device, url: URL) throws {
        guard url.scheme != nil else { throw DeviceError("Enter a URL with a scheme.") }
        switch device.platform {
        case .simulator:
            try xcrun(["simctl", "openurl", device.identifier, url.absoluteString])
        case .android:
            try androidShell(device, ["am", "start", "-a", "android.intent.action.VIEW", "-d", url.absoluteString])
        }
    }

    public static func appearance(_ device: Device, dark: Bool) throws {
        try execute(.appearance(dark: dark), on: device)
    }

    public static func toggleAppearance(_ device: Device) throws {
        let dark: Bool
        switch device.platform {
        case .simulator:
            let current = String(decoding: try xcrun(["simctl", "ui", device.identifier, "appearance"]), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            switch current {
            case "light": dark = false
            case "dark": dark = true
            default: throw DeviceError("The simulator did not report a light or dark appearance.")
            }
        case .android:
            let state = String(decoding: try androidShell(device, ["dumpsys", "uimode"]), as: UTF8.self)
            if let effective = state.split(whereSeparator: \.isWhitespace)
                .first(where: { $0 == "mComputedNightMode=true" || $0 == "mComputedNightMode=false" }) {
                dark = effective == "mComputedNightMode=true"
            } else {
                let current = String(decoding: try androidShell(device, ["cmd", "uimode", "night"]), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                switch current {
                case "Night mode: yes": dark = true
                case "Night mode: no": dark = false
                default: throw DeviceError("The emulator did not report a light or dark appearance.")
                }
            }
        }
        try appearance(device, dark: !dark)
    }

    public static var androidExecutable: URL? {
        adbPath.map { URL(fileURLWithPath: $0) }
    }

    public static func inputAvailable(_ device: Device) -> Bool {
        switch device.platform {
        case .simulator: axePath != nil && axeIdentifier(device) != nil
        case .android: adbPath != nil
        }
    }

    public static func describe(_ device: Device) throws -> Data {
        switch device.platform {
        case .simulator:
            return try axe(device, ["describe-ui"])
        case .android:
            let path = "/data/local/tmp/devices-\(UUID().uuidString).xml"
            defer { _ = try? androidShell(device, ["rm", "-f", path]) }
            try androidShell(device, ["uiautomator", "dump", path])
            return try androidShell(device, ["cat", path])
        }
    }

    public static func simulatorInputSize(_ device: Device) throws -> CGSize {
        guard device.platform == .simulator else { throw DeviceError("Expected an iOS simulator.") }
        struct Node: Decodable {
            let frame: Bounds

            struct Bounds: Decodable {
                let width: CGFloat
                let height: CGFloat
            }
        }
        let nodes = try JSONDecoder().decode([Node].self, from: describe(device))
        guard let frame = nodes.first?.frame, frame.width > 0, frame.height > 0 else {
            throw DeviceError("AXe did not report the simulator screen size.")
        }
        return CGSize(width: frame.width, height: frame.height)
    }

    public static func tap(_ device: Device, x: Int, y: Int) throws {
        try execute(.tap(x: inputCoordinate(x), y: inputCoordinate(y)), on: device)
    }

    public static func tapLabel(_ device: Device, label: String) throws {
        guard device.platform != .android else {
            throw DeviceError("Tapping by accessibility label requires AXe on an Apple device.")
        }
        try axe(device, ["tap", "--label=\(label)"])
    }

    public static func home(_ device: Device) throws {
        try execute(.home, on: device)
    }

    public static func streamCommand(_ device: Device) -> (executable: URL, arguments: [String])? {
        guard (try? ManagedDevices.require(device)) != nil else { return nil }
        guard let axePath, let udid = axeIdentifier(device) else { return nil }
        return (URL(fileURLWithPath: axePath), ["stream-video", "--udid", udid, "--format", "raw", "--fps", "30", "--scale", "0.5"])
    }

    public static func swipe(_ device: Device, fromX: Int, fromY: Int, toX: Int, toY: Int) throws {
        try execute(.swipe(
            x: inputCoordinate(fromX), y: inputCoordinate(fromY),
            endX: inputCoordinate(toX), endY: inputCoordinate(toY)
        ), on: device)
    }

    public static func type(_ device: Device, text: String) throws {
        switch device.platform {
        case .simulator:
            try withTemporaryDirectory { directory in
                let path = directory.appendingPathComponent("text.txt")
                try Data(text.utf8).write(to: path)
                try axe(device, ["type", "--file", path.path], inputBytes: text.utf8.count)
            }
        case .android:
            guard text.utf8.allSatisfy({ (32...126).contains($0) }) else {
                throw DeviceError("Android keyboard input supports printable ASCII characters.")
            }
            // Android's input command replaces %s with a space. Split literal percent
            // sequences across invocations so the device receives the original text.
            let segments = text.split(separator: "%", omittingEmptySubsequences: false)
            for (index, segment) in segments.enumerated() {
                let prefix = index == 0 ? "" : "%"
                if !prefix.isEmpty {
                    try androidShell(device, ["input", "text", prefix])
                }
                if !segment.isEmpty {
                    try androidShell(device, ["input", "text", segment.replacingOccurrences(of: " ", with: "%s")])
                }
            }
        }
    }
}

private extension Devices {
    struct AppleApps: Decodable {
        struct Result: Decodable {
            struct App: Decodable {
                let bundleIdentifier: String
                let name: String?
            }
            let apps: [App]
        }
        let result: Result
    }

    static func capturePNG(_ capture: (String) throws -> Data) throws -> Data {
        try withTemporaryDirectory { directory in
            let path = directory.appendingPathComponent("screenshot.png")
            _ = try capture(path.path)
            return try Data(contentsOf: path)
        }
    }

    @discardableResult
    static func coreDevice(_ device: Device, _ command: [String], _ arguments: [String], timeout: Int = 20) throws -> Data {
        try xcrun(["devicectl", "device"] + command + ["--timeout", String(timeout), "--device", device.identifier] + arguments)
    }

    @discardableResult
    static func axe(_ device: Device, _ arguments: [String], inputBytes: Int? = nil) throws -> Data {
        guard let axePath else { throw DeviceError("AXe is required for Apple UI controls. Set DEVICES_AXE to its executable path.") }
        guard let udid = axeIdentifier(device) else { throw DeviceError("The Apple device's hardware UDID is unavailable.") }
        return try RustCore.call(.axe(executable: axePath, arguments: arguments + ["--udid", udid], inputBytes: inputBytes))
    }

    static func axeIdentifier(_ device: Device) -> String? {
        switch device.platform {
        case .simulator: device.identifier
        case .android: nil
        }
    }

}

extension Devices {
    @discardableResult
    static func android(_ device: Device, _ arguments: [String]) throws -> Data {
        try ManagedDevices.require(device)
        return try androidCommand(device, arguments)
    }

    @discardableResult
    static func androidCommand(_ device: Device, _ arguments: [String]) throws -> Data {
        try run(adbExecutable(), ["-s", device.identifier] + arguments)
    }

    @discardableResult
    static func androidShell(_ device: Device, _ arguments: [String]) throws -> Data {
        // adb shell interprets its command on the device, so quote every argument
        // for that remote shell even though the local process has no shell.
        let escaped = arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
        return try android(device, ["shell", escaped.joined(separator: " ")])
    }
}

private extension Devices {
    static var adbPath: String? {
        let environment = ProcessInfo.processInfo.environment
        if let pinned = environment["DEVICES_ADB"] ?? Bundle.main.object(forInfoDictionaryKey: "DevicesADBPath") as? String {
            return pinned.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: pinned) ? pinned : nil
        }
        let sdkRoots: [String?] = [environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"],
                        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk").path]
        let sdkCandidates = sdkRoots.compactMap { $0 }.map { $0 + "/platform-tools/adb" }
        return executable("adb", candidates: sdkCandidates)
    }

    static func adbExecutable() throws -> String {
        guard let adbPath else { throw DeviceError("adb was not found. Install Android SDK Platform-Tools or set ANDROID_HOME.") }
        return adbPath
    }

    static var axePath: String? {
        if let pinned = Bundle.main.object(forInfoDictionaryKey: "DevicesAXePath") as? String {
            return pinned.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: pinned) ? pinned : nil
        }
        let candidates = [ProcessInfo.processInfo.environment["DEVICES_AXE"], "/opt/homebrew/bin/axe", "/usr/local/bin/axe"]
        return executable("axe", candidates: candidates.compactMap { $0 })
    }

    static func executable(_ tool: String, candidates: [String]) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let paths = path.split(separator: ":").map { String($0) + "/" + tool }
        return (candidates + paths).first { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func withTemporaryDirectory<T>(_ work: (URL) throws -> T) throws -> T {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("devices-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        return try work(directory)
    }

    static func run(_ executable: String, _ arguments: [String]) throws -> Data {
        try RustCore.call(.run(executable: executable, arguments: arguments))
    }

}

internal struct DeviceError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}
