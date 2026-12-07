import Foundation

public enum DeviceCapacity {
    public struct Report: Encodable {
        let settingsPath: String
        let ios: Usage
        let android: Usage
    }

    struct Usage: Encodable {
        let used: Int
        let limit: Int
        let remaining: Int

        init(used: Int, limit: Int) {
            self.used = used
            self.limit = limit
            self.remaining = max(0, limit - used)
        }
    }

    private struct Limits: Decodable {
        let iosSimulators: Int
        let androidInstances: Int

        static let defaults = Self(iosSimulators: 4, androidInstances: 2)

        func limit(for platform: Device.Platform) -> Int {
            platform == .simulator ? iosSimulators : androidInstances
        }
    }

    private static var directory: URL { ManagedDevices.directory }

    private static var settings: URL { directory.appending(path: "Capacity.json") }

    public static func report() throws -> Report {
        let limits = try loadLimits()
        return Report(settingsPath: settings.path,
                      ios: try usage(.simulator, limits: limits), android: try usage(.android, limits: limits))
    }

    static func withLock<T>(_ platform: Device.Platform, _ body: () throws -> T) throws -> T {
        try withDeviceFileLock(at: directory.appending(path: "capacity-\(platform.rawValue).lock"), body)
    }

    static func requireSlot(_ platform: Device.Platform) throws {
        let current = try usage(platform, limits: loadLimits())
        guard current.remaining > 0 else {
            let kind = platform == .simulator ? "iOS simulator" : "Android emulator"
            let action = platform == .simulator ? "Reuse a simulator from 'devices list'."
                : "Reuse a running emulator or stop one with 'devices shutdown <device>'."
            throw DeviceError("\(kind) capacity reached (\(current.used)/\(current.limit)). \(action) See 'devices capacity'.")
        }
    }

    private static func loadLimits() throws -> Limits {
        do {
            let limits = try JSONDecoder().decode(Limits.self, from: Data(contentsOf: settings))
            guard limits.iosSimulators >= 0 && limits.androidInstances >= 0 else {
                throw DeviceError("An upper limit cannot be negative.")
            }
            return limits
        } catch CocoaError.fileReadNoSuchFile {
            return .defaults
        } catch {
            throw DeviceError("Cannot read capacity settings at \(settings.path). Set 'iosSimulators' and 'androidInstances' to non-negative integers. \(error.localizedDescription)")
        }
    }

    private static func usage(_ platform: Device.Platform, limits: Limits) throws -> Usage {
        let used = switch platform {
        case .simulator: try countSimulators()
        case .android: try ManagedDevices.runningEmulators().count
        }
        return Usage(used: used, limit: limits.limit(for: platform))
    }

    private static func countSimulators() throws -> Int {
        let managed = try ManagedDevices.simulators()
        guard !managed.isEmpty else { return 0 }
        struct Inventory: Decodable {
            struct Entry: Decodable { let udid: UUID }
            let devices: [String: [Entry]]
        }
        let output = try Devices.xcrun(["simctl", "list", "devices", "--json"])
        let inventory = try JSONDecoder().decode(Inventory.self, from: output)
        let identifiers = inventory.devices
            .filter { $0.key.hasPrefix("com.apple.CoreSimulator.SimRuntime.iOS-") }
            .values.joined().map(\.udid)
        return managed.intersection(identifiers).count
    }
}
