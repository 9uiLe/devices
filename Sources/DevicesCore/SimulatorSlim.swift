import Foundation
import os

public enum SimulatorSlim {
    static let runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"

    public enum Group: String, Codable, CaseIterable, Sendable {
        case siri, spotlight, health, home, weather, news

        var labels: [String] {
            let suffixes: [String] = switch self {
            case .siri: ["assistantd", "assistant_cdmd", "corespeechd", "siriactionsd", "siriinferenced",
                         "siriknowledged", "sirittsd", "modelcatalogd", "intelligenceflowd", "intelligenceplatformd"]
            case .spotlight: ["searchd", "spotlightknowledged", "spotlightknowledged.updater"]
            case .health: ["fitnesscoachingd", "healthd", "fitcore"]
            case .home: ["homed"]
            case .weather: ["weatherd"]
            case .news: ["newsd"]
            }
            return suffixes.map { "com.apple." + $0 }
        }
    }

    struct Plan {
        let unload: [String]
        let required: Set<String>

        init(keeping: Set<Group>) {
            unload = Group.allCases.filter { !keeping.contains($0) }.flatMap(\.labels)
            required = Set(SimulatorInspection.Feature.allCases.flatMap(\.services) + keeping.flatMap(\.labels))
        }

        func verify(_ services: SimulatorInspection.Services, applied: Bool) throws {
            let expected = applied ? required : required.union(unload)
            let missing = expected.subtracting(services.registered.subtracting(services.disabled))
            guard missing.isEmpty else {
                throw DeviceError("Required simulator services unavailable: " + missing.sorted().joined(separator: ", "))
            }
            if applied, !services.registered.isDisjoint(with: unload) || !services.disabled.isDisjoint(with: unload) {
                throw DeviceError("Could not verify temporary removal of simulator services.")
            }
        }
    }

    static func apply(to device: Device, in session: DeviceSession) throws -> [String] {
        guard let slim = session.slim, slim.simulatorID == device.id, device.platform == .simulator,
              device.name == Devices.slimSimulatorName(session.id), session.startup == .requesting,
              session.members.contains(GroupMember(device: device)) else {
            throw DeviceError("Only a newly allocated session simulator can be slimmed.")
        }
        struct Inventory: Decodable {
            struct Runtime: Decodable { let identifier: String; let runtimeRoot: String? }
            struct Entry: Decodable { let udid: String; let name: String; let state: String }
            let runtimes: [Runtime]
            let devices: [String: [Entry]]
        }
        let inventory = try JSONDecoder().decode(Inventory.self, from: Devices.xcrun(["simctl", "list", "--json"]))
        guard let root = inventory.runtimes.first(where: { $0.identifier == runtime })?.runtimeRoot,
              root.hasPrefix("/"), inventory.devices[runtime]?.contains(where: {
                  $0.udid == device.identifier && $0.name == device.name && $0.state == "Booted"
              }) == true else { throw DeviceError("Could not verify the dedicated iOS 27.0 simulator.") }

        let plan = Plan(keeping: Set(slim.keeping))
        let directory = URL(filePath: root).appending(path: "System/Library/LaunchDaemons")
        let paths = try plan.unload.map { label in
            let url = directory.appending(path: label + ".plist")
            let job = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            guard (job as? [String: Any])?["Label"] as? String == label else { throw DeviceError("Unexpected simulator service in \(url.lastPathComponent).") }
            return url.path
        }
        let command = ["simctl", "spawn", device.identifier, "launchctl"]
        func services() throws -> SimulatorInspection.Services {
            let output = OSAllocatedUnfairLock(initialState: [Int: Result<Data, any Error>]())
            DispatchQueue.concurrentPerform(iterations: 2) { i in
                let arguments = i == 0 ? ["list"] : ["print-disabled", "user/foreground"]
                let result = Result { try Devices.xcrun(command + arguments) }
                output.withLock { $0[i] = result }
            }
            let results = output.withLock { $0 }
            guard let jobs = try results[0]?.get(), let overrides = try results[1]?.get() else {
                throw DeviceError("Missing simulator service information.")
            }
            return try SimulatorInspection.Services(jobs: String(decoding: jobs, as: UTF8.self),
                                                    overrides: String(decoding: overrides, as: UTF8.self))
        }
        try plan.verify(services(), applied: false)
        guard !paths.isEmpty else { return [] }
        // bootout without a persistent override affects only this simulator's current boot.
        try Devices.xcrun(command + ["bootout", "user/foreground"] + paths)
        try plan.verify(services(), applied: true)
        return plan.unload
    }
}
