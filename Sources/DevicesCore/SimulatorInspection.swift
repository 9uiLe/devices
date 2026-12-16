import Darwin
import Foundation

/// A read-only sample of one simulator, including on-demand jobs that have no PID yet.
public struct SimulatorInspection: Encodable, Sendable {
    public enum Feature: String, CaseIterable, Sendable {
        case push, storekit, icloud, widgets
        case universalLinks = "universal-links"

        var services: [String] {
            switch self {
            case .push: ["com.apple.apsd"]
            case .storekit: ["com.apple.storekitd", "com.apple.itunesstored", "com.apple.amsaccountsd"]
            case .icloud: ["com.apple.cloudd"]
            case .widgets: ["com.apple.chronod", "com.apple.liveactivitiesd"]
            case .universalLinks: ["com.apple.swcd"]
            }
        }
    }

    struct Check: Encodable, Sendable {
        let registered: [String]
        let disabled: [String]
        let unverified: [String]
        var passes: Bool { disabled.isEmpty && unverified.isEmpty }
    }

    let device: String
    let runtime: String
    let physicalFootprintBytes: UInt64
    let sampledProcesses: Int
    let skippedProcesses: Int
    let features: [String: Check]
    public let unmetRequirements: [String]

    public static func capture(_ device: Device, requiring requirements: Set<Feature>) async throws -> Self {
        guard device.platform == .simulator else { throw DeviceError("Choose an iOS simulator.") }
        try ManagedDevices.require(device)
        let id = device.identifier
        struct Inventory: Decodable {
            struct Entry: Decodable {
                let udid: String
                let state: String
            }
            let devices: [String: [Entry]]
        }
        @Sendable func launchctl(_ arguments: String...) throws -> String {
            let output = try Devices.xcrun(["simctl", "spawn", id, "launchctl"] + arguments)
            return String(decoding: output, as: UTF8.self)
        }

        let started = mach_absolute_time()
        async let data = Devices.xcrun(["simctl", "list", "devices", id, "--json"])
        async let manager = launchctl("managerpid")
        async let jobs = launchctl("list")
        async let overrides = launchctl("print-disabled", "user/foreground")
        let inventory = try await JSONDecoder().decode(Inventory.self, from: data)
        guard let runtime = inventory.devices.first(where: { runtime, entries in
            runtime.hasPrefix("com.apple.CoreSimulator.SimRuntime.iOS-")
                && entries.contains { $0.udid == id && $0.state == "Booted" }
        })?.key else { throw DeviceError("Choose a booted iOS simulator. Inspection never boots a device.") }

        guard let pid = pid_t(try await manager.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1, let root = usage(pid), root.ri_proc_start_abstime <= started else {
            throw DeviceError("Could not identify the simulator's launchd process.")
        }
        let checks = try await Services(jobs: jobs, overrides: overrides).checks
        let pids = try descendants(of: pid)
        let samples = pids.compactMap(usage)
        guard let current = usage(pid), current.ri_proc_start_abstime == root.ri_proc_start_abstime else {
            throw DeviceError("The simulator restarted during inspection.")
        }
        let missing = requirements.map(\.rawValue).filter { checks[$0]?.passes != true }.sorted()
        return Self(device: device.id, runtime: runtime,
                    physicalFootprintBytes: samples.reduce(current.ri_phys_footprint) { $0 + $1.ri_phys_footprint },
                    sampledProcesses: samples.count + 1, skippedProcesses: pids.count - samples.count,
                    features: checks, unmetRequirements: missing)
    }

    struct Services: Sendable {
        let registered: Set<String>
        let disabled: Set<String>

        init(jobs: String, overrides: String) throws {
            let rows = jobs.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace) }
            guard rows.first == ["PID", "Status", "Label"] else {
                throw DeviceError("Unrecognized simulator launchctl output.")
            }
            registered = Set(rows.dropFirst().compactMap { $0.count == 3 ? String($0[2]) : nil })
            let lines = overrides.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if lines == ["disabled services = (no disabled services)"] {
                disabled = []
                return
            }
            guard lines.first == "disabled services = {", lines.last == "}" else {
                throw DeviceError("Unrecognized simulator service overrides.")
            }
            disabled = try Set(lines.dropFirst().dropLast().compactMap { line -> String? in
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count == 3, fields[1] == "=>", ["disabled", "enabled"].contains(fields[2]) else {
                    throw DeviceError("Unrecognized simulator service override.")
                }
                guard fields[2] == "disabled" else { return nil }
                return fields[0].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            })
        }

        var checks: [String: Check] {
            Dictionary(uniqueKeysWithValues: Feature.allCases.map { feature in
                let off = feature.services.filter(disabled.contains)
                let unknown = feature.services.filter { !registered.contains($0) && !disabled.contains($0) }
                let available = feature.services.filter { registered.contains($0) && !disabled.contains($0) }
                return (feature.rawValue, Check(registered: available, disabled: off, unverified: unknown))
            })
        }
    }

    private static func usage(_ pid: pid_t) -> rusage_info_v2? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return status == 0 ? info : nil
    }

    private static func descendants(of root: pid_t) throws -> Set<pid_t> {
        var found: Set<pid_t> = []
        var pending = [root]
        var children = [pid_t](repeating: 0, count: 128)
        while let parent = pending.popLast() {
            var count: Int
            repeat {
                let bytes = Int32(children.count * MemoryLayout<pid_t>.stride)
                count = Int(proc_listchildpids(parent, &children, bytes))
                if count < children.count { break }
                children = [pid_t](repeating: 0, count: children.count * 2)
            } while true
            guard count >= 0 else {
                if parent == root { throw DeviceError("Could not enumerate simulator processes.") }
                continue
            }
            for pid in children.prefix(count) where pid > 1 && pid != root && found.insert(pid).inserted {
                pending.append(pid)
            }
        }
        return found
    }
}
