import Darwin
import Foundation

public struct AndroidBoot: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable { case restored, coldRequested, coldFallback, unknown }

    public let outcome: Outcome
    public let baseID: UUID?
    public let reason: String?

    static func observed(in log: String, baseID: UUID?) -> Self? {
        for line in log.split(whereSeparator: \.isNewline).reversed() {
            if line.contains("Successfully loaded snapshot 'default_boot'") {
                return Self(outcome: .restored, baseID: baseID, reason: nil)
            }
            if line.contains("Failed to load snapshot 'default_boot'") {
                return Self(outcome: .coldFallback, baseID: baseID, reason: "The emulator rejected the Quick Boot snapshot.")
            }
        }
        return nil
    }

    static func waitForRestore(_ device: Device, baseID: UUID?) throws -> Self {
        let log = try DeviceSessions.bootLog(device.identifier)
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if let text = try? String(contentsOf: log, encoding: .utf8),
               let result = observed(in: text, baseID: baseID) { return result }
            Thread.sleep(forTimeInterval: 0.1)
        } while ContinuousClock.now < deadline
        return Self(outcome: .unknown, baseID: baseID, reason: "Quick Boot restore could not be confirmed. See \(log.path).")
    }
}

struct AndroidBootBase: Codable {
    struct Status: Encodable {
        enum State: String, Encodable { case ready, missing, stale, invalid }

        let state: State
        let reason: String?
        let baseID: UUID?
    }

    struct Inputs: Codable, Equatable {
        struct FileStamp: Codable, Equatable {
            let path: String
            let size: UInt64
            let modified: Date
            let inode: UInt64

            init(_ url: URL) throws {
                let resolved = url.resolvingSymlinksInPath()
                let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
                guard let size = attributes[.size] as? NSNumber,
                      let modified = attributes[.modificationDate] as? Date,
                      let inode = attributes[.systemFileNumber] as? NSNumber else {
                    throw DeviceError("Cannot identify \(url.path).")
                }
                self.path = resolved.path
                self.size = size.uint64Value
                self.modified = modified
                self.inode = inode.uint64Value
            }
        }

        let descriptor: Data
        let config: Data
        let emulator: [FileStamp]
        let images: [FileStamp]

        init(name: String, source: URL, emulator: String) throws {
            let ini = source.appending(path: name + ".ini")
            let settings = try AndroidSessionAVD.settings(ini)
            guard let path = settings["path"], path.hasPrefix("/"), path.hasSuffix(".avd") else {
                throw DeviceError("Cannot locate the data directory for AVD '\(name)'.")
            }
            let configURL = URL(filePath: path).appending(path: "config.ini")
            descriptor = try Data(contentsOf: ini)
            config = try Data(contentsOf: configURL)

            let emulatorURL = URL(filePath: emulator)
            let emulatorDirectory = emulatorURL.deletingLastPathComponent()
            let sdk = emulatorDirectory.deletingLastPathComponent()
            self.emulator = try [emulatorURL, emulatorDirectory.appending(path: "source.properties")].map(FileStamp.init)
            let imageFolders = try AndroidSessionAVD.settings(configURL)
                .filter { $0.key.hasPrefix("image.sysdir.") }.sorted { $0.key < $1.key }.map(\.value)
            guard !imageFolders.isEmpty else { throw DeviceError("The AVD does not identify its system image.") }
            images = try imageFolders.flatMap { path in
                let root = path.hasPrefix("/") ? URL(filePath: path) : sdk.appending(path: path)
                let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                return try ([root] + files.sorted { $0.path < $1.path }).map(FileStamp.init)
            }
        }
    }

    let id: UUID
    let inputs: Inputs

    static var directory: URL { ManagedDevices.directory.appending(path: "AndroidBootBases") }

    static func profile(_ name: String, fullHD: Bool) -> URL {
        directory.appending(path: name).appending(path: fullHD ? "full-hd" : "default")
    }

    static func reportRetainedGenerations(in profile: URL, current: UUID, progress: (String) -> Void) {
        do {
            let generations = try FileManager.default.contentsOfDirectory(
                at: profile, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            ).filter { url in
                guard let id = UUID(uuidString: url.lastPathComponent), id != current else { return false }
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values.isDirectory == true && values.isSymbolicLink != true
            }.sorted { $0.path < $1.path }
            guard !generations.isEmpty else { return }
            for generation in generations { progress("Retained Quick Boot generation: \(generation.path)") }

            let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
            var total: Int64 = 0
            for generation in generations {
                var enumerationError: (any Error)?
                guard let files = FileManager.default.enumerator(
                    at: generation, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                        enumerationError = error
                        return false
                    }
                ) else { throw DeviceError("Cannot enumerate \(generation.path).") }
                for case let file as URL in files {
                    let values = try file.resourceValues(forKeys: keys)
                    if values.isRegularFile == true {
                        guard let bytes = values.totalFileAllocatedSize else { throw DeviceError("Cannot size \(file.path).") }
                        total += Int64(bytes)
                    }
                }
                if let enumerationError { throw enumerationError }
            }
            progress("Retained Quick Boot generations total: \(total) bytes (allocated file sizes; APFS clones can share blocks).")
        } catch {
            progress("Could not report retained Quick Boot usage: \(error.localizedDescription)")
        }
    }

    static func inspect(_ name: String, source: URL, emulator: String, fullHD: Bool) -> Status {
        let profile = profile(name, fullHD: fullHD)
        let manifest = profile.appending(path: "current.json")
        let base: Self
        do {
            base = try JSONDecoder().decode(Self.self, from: Data(contentsOf: manifest))
        } catch CocoaError.fileReadNoSuchFile {
            return Status(state: .missing, reason: "No prepared Quick Boot base. Run 'devices avds prepare \(name)'.", baseID: nil)
        } catch {
            return Status(state: .invalid, reason: "Cannot read the prepared Quick Boot base. Run 'devices avds prepare \(name)'.", baseID: nil)
        }
        let inputs = try? Inputs(name: name, source: source, emulator: emulator)
        guard inputs == base.inputs else {
            let changed: String
            if let inputs {
                if inputs.emulator != base.inputs.emulator { changed = "the Emulator changed" }
                else if inputs.images != base.inputs.images { changed = "the system image changed" }
                else { changed = "the source AVD configuration changed" }
            } else {
                changed = "the AVD or SDK files could not be identified"
            }
            return Status(state: .stale, reason: "The Quick Boot base expired because \(changed). Run 'devices avds prepare \(name)'.",
                          baseID: base.id)
        }
        let avd = profile.appending(path: base.id.uuidString).appending(path: name + ".avd")
        guard AndroidSessionAVD.hasSnapshot(in: avd, fullHD: fullHD) else {
            return Status(state: .invalid, reason: "The prepared Quick Boot snapshot is incomplete. Run 'devices avds prepare \(name)'.",
                          baseID: base.id)
        }
        return Status(state: .ready, reason: nil, baseID: base.id)
    }
}

extension Devices {
    public struct AndroidBootBaseStatus: Encodable {
        let template: String
        let standard: AndroidBootBase.Status
        let fullHD: AndroidBootBase.Status
    }

    public static func androidBootBaseStatus(_ name: String) throws -> AndroidBootBaseStatus {
        _ = try androidBootTarget(id: "android:emulator-5554", avd: name)
        let source = try AndroidSessionAVD.source(for: name)
        let emulator = try androidEmulator()
        return AndroidBootBaseStatus(template: name,
                                     standard: AndroidBootBase.inspect(name, source: source, emulator: emulator, fullHD: false),
                                     fullHD: AndroidBootBase.inspect(name, source: source, emulator: emulator, fullHD: true))
    }

    static func startAndroidSession(_ device: Device, session: UUID, fullHD: Bool, cold: Bool,
                                    requireRestore: Bool) throws -> AndroidBoot {
        let name = device.name
        let source = try AndroidSessionAVD.source(for: name)
        let emulator = try androidEmulator()
        let status = cold ? nil : AndroidBootBase.inspect(name, source: source, emulator: emulator, fullHD: fullHD)
        let baseID = status?.state == .ready ? status?.baseID : nil
        let workspace = try AndroidSessionAVD(
            name: name, source: baseID.map { AndroidBootBase.profile(name, fullHD: fullHD).appending(path: $0.uuidString) } ?? source,
            home: AndroidSessionAVD.directory(for: session), fullHD: fullHD
        )
        if baseID != nil {
            let latest = AndroidBootBase.inspect(name, source: source, emulator: emulator, fullHD: fullHD)
            guard latest.state == .ready, latest.baseID == baseID else {
                throw DeviceError("The Quick Boot base changed while it was being copied. Retry session start.")
            }
        }

        let boot: AndroidBoot?
        if cold {
            boot = AndroidBoot(outcome: .coldRequested, baseID: nil, reason: "Cold boot requested.")
        } else if status?.state == .stale || status?.state == .invalid || !workspace.canRestore {
            boot = AndroidBoot(outcome: .coldFallback, baseID: status?.baseID,
                               reason: status?.reason ?? "The Quick Boot snapshot is incompatible with this AVD configuration.")
        } else {
            boot = nil
        }
        if let boot, requireRestore { return boot }
        try bootAndroid(id: device.id, avd: name, cold: boot != nil, fullHD: fullHD, session: session, workspace: workspace)
        if let boot { return boot }
        return try AndroidBoot.waitForRestore(device, baseID: baseID)
    }

    public static func prepareAndroidBootBase(_ name: String, fullHD: Bool, progress: (String) -> Void) throws -> AndroidBootBaseStatus {
        _ = try androidBootTarget(id: "android:emulator-5554", avd: name)
        let directory = AndroidBootBase.directory
        return try withDeviceFileLock(at: directory.appending(path: "prepare.lock"), wait: false) {
            for instance in try ManagedDevices.runningEmulators().values where instance.preparingSnapshot == true {
                try stopAndroid(instance)
            }
            try DeviceCapacity.requireSlot(.android)
            let source = try AndroidSessionAVD.source(for: name)
            let emulator = try androidEmulator()
            let inputs = try AndroidBootBase.Inputs(name: name, source: source, emulator: emulator)
            let base = AndroidBootBase(id: UUID(), inputs: inputs)
            let profile = AndroidBootBase.profile(name, fullHD: fullHD)
            let home = profile.appending(path: base.id.uuidString)

            progress("Copying AVD '\(name)' into a private Quick Boot workspace.")
            let seed = try AndroidSessionAVD(name: name, source: source, home: home, fullHD: fullHD)
            var published = false
            defer {
                if !published { discardSnapshotWorkspace(seed, owner: base.id) }
            }
            let avd = home.appending(path: name + ".avd")
            let snapshot = avd.appending(path: "snapshots/default_boot")
            if FileManager.default.fileExists(atPath: snapshot.path) {
                try FileManager.default.removeItem(at: snapshot)
            }
            let config = try AndroidSessionAVD.settings(avd.appending(path: "config.ini"))
            guard config["fastboot.forceColdBoot"] != "yes" else {
                throw DeviceError("The source AVD forces cold boot. Enable Quick Boot before preparing a base.")
            }
            guard let adb = androidExecutable?.path else { throw DeviceError("adb was not found.") }
            progress("Waiting for the private Android guest to finish booting and its CPU use to settle.")
            try withSnapshotEmulator(name, workspace: seed, owner: base.id, fullHD: fullHD, cold: true) { device, instance in
                try waitForSnapshotGuest(device, instance: instance, adb: adb)
                try waitForSnapshotCPU(instance)
                progress("Saving the Quick Boot snapshot.")
                guard instance.ownsConsole(device.identifier) else { throw DeviceError("The preparation emulator exited.") }
                let output = try RustCore.call(.saveAndroidSnapshot(executable: adb, arguments: [
                    "-s", device.identifier, "emu", "avd", "snapshot", "save", "default_boot",
                ]))
                guard String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).last == "OK" else {
                    throw DeviceError("The emulator did not confirm the snapshot save.")
                }
            }
            guard AndroidSessionAVD.hasSnapshot(in: avd, fullHD: fullHD) else {
                throw DeviceError("The saved Quick Boot snapshot is incomplete or has a different display profile.")
            }

            progress("Verifying Quick Boot in a disposable copy.")
            let verificationID = UUID()
            let verification = try AndroidSessionAVD(name: name, source: home,
                                                     home: AndroidSessionAVD.directory(for: verificationID), fullHD: fullHD)
            defer { discardSnapshotWorkspace(verification, owner: verificationID) }
            try withSnapshotEmulator(name, workspace: verification, owner: verificationID, fullHD: fullHD, cold: false) { device, instance in
                let boot = try AndroidBoot.waitForRestore(device, baseID: base.id)
                guard boot.outcome == .restored else { throw DeviceError(boot.reason ?? "Quick Boot verification failed.") }
                try waitForSnapshotGuest(device, instance: instance, adb: adb)
                progress("Waiting for CPU use to settle after Quick Boot verification.")
                try waitForSnapshotCPU(instance)
            }

            guard try AndroidBootBase.Inputs(name: name, source: source, emulator: emulator) == inputs else {
                throw DeviceError("The source AVD or SDK changed during preparation. Retry preparation.")
            }
            try JSONEncoder().encode(base).write(to: profile.appending(path: "current.json"), options: .atomic)
            published = true
            AndroidBootBase.reportRetainedGenerations(in: profile, current: base.id, progress: progress)
            return try androidBootBaseStatus(name)
        }
    }

    private static func discardSnapshotWorkspace(_ workspace: AndroidSessionAVD, owner: UUID) {
        guard let instances = try? ManagedDevices.runningEmulators(),
              !instances.values.contains(where: { $0.sessionID == owner }) else { return }
        try? FileManager.default.removeItem(at: workspace.home)
    }

    private static func withSnapshotEmulator(_ name: String, workspace: AndroidSessionAVD, owner: UUID,
                                             fullHD: Bool, cold: Bool,
                                             _ operation: (Device, ManagedDevices.AndroidInstance) throws -> Void) throws {
        let instances = try ManagedDevices.runningEmulators()
        guard let port = stride(from: 5682, through: 5554, by: -2).first(where: {
            instances["emulator-\($0)"] == nil && !portInUse(String($0)) && !portInUse(String($0 + 1))
        }) else { throw DeviceError("No free Android emulator port pair remains.") }
        let device = try androidBootTarget(id: "android:emulator-\(port)", avd: name)
        try bootAndroid(id: device.id, avd: name, cold: cold, fullHD: fullHD, session: owner, workspace: workspace, preparing: true)
        guard let instance = try ManagedDevices.runningEmulators()[device.identifier], instance.sessionID == owner else {
            throw DeviceError("The preparation emulator exited.")
        }
        do {
            try operation(device, instance)
        } catch {
            do { try stopAndroid(instance) }
            catch let cleanup { throw DeviceError("\(error.localizedDescription)\n\(cleanup.localizedDescription)") }
            throw error
        }
        try stopAndroid(instance)
    }

    private static func waitForSnapshotGuest(_ device: Device, instance: ManagedDevices.AndroidInstance, adb: String) throws {
        let deadline = ContinuousClock.now + .seconds(180)
        while ContinuousClock.now < deadline {
            guard instance.ownsConsole(device.identifier) else { throw DeviceError("The preparation emulator exited.") }
            if let data = try? RustCore.call(.probe(executable: adb, arguments: [
                "-s", device.identifier, "shell", "getprop", "sys.boot_completed",
            ])), String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "1" { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw DeviceError("The preparation emulator did not finish booting.")
    }

    static func snapshotCPUNanoseconds(pid: Int32) throws -> Double {
        var data = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0,
              proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &data, size) == size else {
            throw DeviceError("Cannot measure CPU time for the preparation emulator.")
        }
        let ticks = Double(data.pti_total_user) + Double(data.pti_total_system)
        return ticks * Double(timebase.numer) / Double(timebase.denom)
    }

    private static func waitForSnapshotCPU(_ instance: ManagedDevices.AndroidInstance) throws {
        func sample() throws -> (time: ContinuousClock.Instant, cpu: Double) {
            guard instance.isRunning else { throw DeviceError("The preparation emulator exited.") }
            let cpu = try snapshotCPUNanoseconds(pid: instance.pid)
            guard instance.isRunning else { throw DeviceError("The preparation emulator exited.") }
            return (.now, cpu)
        }
        let deadline = ContinuousClock.now + .seconds(120)
        var quiet = 0
        var previous = try sample()
        while ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 2)
            guard ContinuousClock.now < deadline else { break }
            let current = try sample()
            let elapsed = (current.time - previous.time).components
            let elapsedNanoseconds = Double(elapsed.seconds) * 1e9 + Double(elapsed.attoseconds) / 1e9
            let fraction = (current.cpu - previous.cpu) / elapsedNanoseconds
            quiet = (0...0.25).contains(fraction) ? quiet + 1 : 0
            if quiet == 3 { return }
            previous = current
        }
        throw DeviceError("The preparation emulator stayed busy for 120 seconds. No Quick Boot base was published.")
    }
}
