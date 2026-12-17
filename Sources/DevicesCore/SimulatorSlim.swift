import CoreFoundation
import Foundation
import os

public enum SimulatorSlim {
    static let runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
    static let posterBoard = "com.apple.PosterBoard"

    public enum Group: String, Codable, CaseIterable, Sendable {
        case siri, spotlight, health, home, weather, news, wallpaper

        var labels: [String] {
            let suffixes: [String] = switch self {
            case .siri: ["assistantd", "assistant_cdmd", "corespeechd", "siriactionsd", "siriinferenced",
                         "siriknowledged", "sirittsd", "modelcatalogd", "intelligenceflowd", "intelligenceplatformd"]
            case .spotlight: ["searchd", "spotlightknowledged", "spotlightknowledged.updater"]
            case .health: ["fitnesscoachingd", "healthd", "fitcore"]
            case .home: ["homed"]
            case .weather: ["weatherd"]
            case .news: ["newsd"]
            case .wallpaper: []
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
                .union([SimulatorSlim.posterBoard])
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

    static func start(_ device: Device, in session: DeviceSession) throws -> [String] {
        guard let slim = session.slim, slim.simulatorID == device.id, device.platform == .simulator,
              device.name == Devices.slimSimulatorName(session.id), session.startup == .requesting,
              session.members.contains(GroupMember(device: device)) else {
            throw DeviceError("Only a newly allocated session simulator can be slimmed.")
        }
        try ManagedDevices.require(device)
        let reducesWallpaperWork = slim.ownsWallpaperPreference
        let plan = Plan(keeping: Set(slim.keeping))
        try Devices.boot(device, wait: !reducesWallpaperWork)
        let applied = OSAllocatedUnfairLock(initialState: false)
        if reducesWallpaperWork {
            try together({
                try Devices.xcrun(["simctl", "bootstatus", device.identifier])
            }, {
                let target = try verifiedTarget(device)
                guard target.entry.state == "Booted",
                      let before = try? services(device),
                      (try? plan.verify(before, applied: false)) != nil else { return }
                try apply(plan, to: device, runtime: target.runtime, reducesWallpaperWork: true)
                applied.withLock { $0 = true }
            })
        }

        let appliedDuringBoot = applied.withLock { $0 }
        if !appliedDuringBoot {
            let target = try verifiedTarget(device)
            guard target.entry.state == "Booted" else { throw DeviceError("The dedicated simulator did not boot.") }
            try plan.verify(services(device), applied: false)
            try apply(plan, to: device, runtime: target.runtime, reducesWallpaperWork: reducesWallpaperWork)
        }
        try together({
            try plan.verify(services(device), applied: true)
        }, {
            guard reducesWallpaperWork else { return }
            var preferences = try Wallpaper.preferences(device)
            if appliedDuringBoot, preferences[Wallpaper.key] == nil {
                try Wallpaper.apply(to: device)
                preferences = try Wallpaper.preferences(device)
            }
            try Wallpaper.verify(preferences)
        })
        return plan.unload
    }

    static func configureWallpaper(_ device: Device, name: String, owned: Bool, claim: () throws -> Void) throws -> Bool {
        guard let target = try Inventory.load().dedicatedTarget(device, name: name), target.entry.state == "Booted" else {
            throw DeviceError("The dedicated simulator did not boot.")
        }
        try ManagedDevices.require(device)
        try Wallpaper.requireSupportedBuild(target.runtime?.buildversion)
        let preferences = try Wallpaper.preferences(device)
        if preferences[Wallpaper.key] != nil {
            return owned && (try? Wallpaper.verify(preferences)) != nil
        }
        try claim()
        try Wallpaper.apply(to: device)
        try Wallpaper.verify(Wallpaper.preferences(device))
        return true
    }

    static func shutdown(_ device: Device, name: String, reducesWallpaperWork: Bool) throws {
        guard var target = try Inventory.load().dedicatedTarget(device, name: name) else { return }
        try ManagedDevices.require(device)
        if target.entry.state != "Shutdown" {
            let shutdown = Result { try Devices.shutdownSimulator(target.entry.udid, state: target.entry.state) }
            guard let current = try Inventory.load().dedicatedTarget(device, name: name) else { return }
            guard current.entry.state == "Shutdown" else {
                try shutdown.get()
                throw DeviceError("The dedicated simulator is still running. Retry session close.")
            }
            target = current
        }
        if reducesWallpaperWork {
            try Wallpaper.requireSupportedBuild(target.runtime?.buildversion)
            try Wallpaper.reset(on: device)
        }
    }

    private struct Inventory: Decodable {
        struct Runtime: Decodable, Sendable {
            let identifier: String
            let runtimeRoot: String?
            let buildversion: String?
        }

        struct Entry: Decodable {
            let udid: String
            let name: String
            let state: String
        }

        struct Target {
            let runtime: Runtime?
            let entry: Entry
        }

        let runtimes: [Runtime]
        let devices: [String: [Entry]]

        static func load() throws -> Self {
            try JSONDecoder().decode(Self.self, from: Devices.xcrun(["simctl", "list", "--json"]))
        }

        func dedicatedTarget(_ device: Device, name: String) throws -> Target? {
            for (identifier, entries) in devices {
                guard let entry = entries.first(where: { $0.udid == device.identifier }) else { continue }
                guard identifier == SimulatorSlim.runtime, entry.name == name else {
                    throw DeviceError("Simulator '\(device.id)' does not match the dedicated simulator '\(name)'.")
                }
                return Target(runtime: runtimes.first { $0.identifier == identifier }, entry: entry)
            }
            return nil
        }
    }

    private static func verifiedTarget(_ device: Device) throws -> (entry: Inventory.Entry, runtime: Inventory.Runtime) {
        guard let target = try Inventory.load().dedicatedTarget(device, name: device.name),
              let runtime = target.runtime else {
            throw DeviceError("Could not verify the dedicated iOS 27.0 simulator.")
        }
        return (target.entry, runtime)
    }

    private static func apply(_ plan: Plan, to device: Device, runtime: Inventory.Runtime, reducesWallpaperWork: Bool) throws {
        guard let root = runtime.runtimeRoot, root.hasPrefix("/") else {
            throw DeviceError("Could not verify the dedicated iOS 27.0 simulator runtime.")
        }
        if reducesWallpaperWork { try Wallpaper.requireSupportedBuild(runtime.buildversion) }
        let directory = URL(filePath: root).appending(path: "System/Library/LaunchDaemons")
        let paths = try plan.unload.map { label in
            let url = directory.appending(path: label + ".plist")
            let job = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            guard (job as? [String: Any])?["Label"] as? String == label else {
                throw DeviceError("Unexpected simulator service in \(url.lastPathComponent).")
            }
            return url.path
        }
        try together({
            guard !paths.isEmpty else { return }
            // bootout without a persistent override affects only this simulator's current boot.
            try Devices.xcrun(launchctl(device) + ["bootout", "user/foreground"] + paths)
        }, {
            guard reducesWallpaperWork else { return }
            try Wallpaper.apply(to: device)
        })
    }

    private static func together(_ first: @Sendable () throws -> Void, _ second: @Sendable () throws -> Void) throws {
        let failures = OSAllocatedUnfairLock(initialState: [Int: any Error]())
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do { try (index == 0 ? first : second)() }
            catch { failures.withLock { $0[index] = error } }
        }
        let errors = failures.withLock { $0 }
        if let error = errors[0] ?? errors[1] { throw error }
    }

    private static func launchctl(_ device: Device) -> [String] {
        ["simctl", "spawn", device.identifier, "launchctl"]
    }

    private static func services(_ device: Device) throws -> SimulatorInspection.Services {
        let command = launchctl(device)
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

    enum Wallpaper {
        private static let domain = "com.apple.PosterBoard.unprotectedUserDefaults"
        static let key = "KEYNOTE_MODE"

        static func supports(_ build: String?) -> Bool { build == "24A434" }

        static func requireSupportedBuild(_ build: String?) throws {
            guard supports(build) else { throw DeviceError("Cannot verify iOS build for the wallpaper preference.") }
        }

        static func canConfigure(_ device: Device, build: String?) -> Bool {
            guard supports(build), let initial = try? preferences(device, standalone: true) else { return false }
            return initial[key] == nil
        }

        static func apply(to device: Device) throws {
            try Devices.xcrun(defaults(device) + ["write", domain, key, "-bool", "true"])
        }

        static func preferences(_ device: Device, standalone: Bool = false) throws -> [String: Any] {
            let output = try Devices.xcrun(defaults(device, standalone: standalone) + ["export", domain, "-"])
            guard let preferences = try PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any] else {
                throw DeviceError("Could not read simulator wallpaper preferences.")
            }
            return preferences
        }

        static func verify(_ preferences: [String: Any]) throws {
            guard let value = preferences[key] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue else {
                throw DeviceError("Could not verify the simulator wallpaper preference.")
            }
        }

        static func reset(on device: Device) throws {
            let current = try preferences(device, standalone: true)
            guard (try? verify(current)) != nil else { return }
            try Devices.xcrun(defaults(device, standalone: true) + ["delete", domain, key])
            guard try preferences(device, standalone: true)[key] == nil else {
                throw DeviceError("Could not clear the simulator wallpaper preference.")
            }
        }

        private static func defaults(_ device: Device, standalone: Bool = false) -> [String] {
            ["simctl", "spawn"] + (standalone ? ["--standalone"] : []) + [device.identifier, "defaults"]
        }
    }
}
