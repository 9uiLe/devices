import Darwin
import Foundation

extension DeviceSession {
    public struct Preboot: Codable, Equatable, Sendable {
        public let expiresAt: Date
        public let launchBundleID: String?
        public internal(set) var ready = false
        var boot: SimulatorBoot?
    }
}

/// A UDID can be stopped and booted again during a reservation. Never stop the replacement.
struct SimulatorBoot: Codable, Equatable, Sendable {
    let identifier: String
    let pid: pid_t
    let started: UInt64

    static func identify(_ device: Device) throws -> Self {
        let data = try Devices.xcrun(["simctl", "spawn", device.identifier, "launchctl", "managerpid"])
        guard let pid = pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              let started = startTime(pid) else {
            throw DeviceError("Could not identify the simulator boot.")
        }
        return Self(identifier: device.identifier, pid: pid, started: started)
    }

    private static func startTime(_ pid: pid_t) -> UInt64? {
        guard pid > 1 else { return nil }
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return status == 0 ? info.ri_proc_start_abstime : nil
    }

    func matches(_ device: Device) -> Bool {
        device.platform == .simulator && identifier == device.identifier && Self.startTime(pid) == started
    }

    func shutdown(_ device: Device) throws {
        guard matches(device) else { return }
        try Devices.shutdownSimulator(identifier, state: "Booted", ownedBoot: self)
    }
}

extension DeviceSessions {
    static func prebootTarget(in inventory: Inventory, target: String, excluding claimed: Set<Device.ID>) throws -> Device {
        guard let device = inventory.devices.first(where: {
            $0.platform == .simulator && $0.state == "Shutdown" && !claimed.contains($0.id)
                && (target == "simulator:auto" || $0.id == target)
        }) else {
            throw DeviceError("No unassigned stopped iOS simulator matches '\(target)'.")
        }
        return device
    }
}
