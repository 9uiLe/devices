import Darwin
import Foundation
import notify
import os

public struct DeviceSession: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let members: [GroupMember]
    public let createdAt: Date
    public fileprivate(set) var leaseUntil: Date?
    public fileprivate(set) var closedAt: Date?
    public fileprivate(set) var startup: Startup
    public fileprivate(set) var androidBoot: AndroidBoot?
    public fileprivate(set) var androidAutoPause: Bool?
    fileprivate var androidReleasedAt: Date?
    fileprivate var androidLeaseTime: AndroidIdle.LeaseTime?
    fileprivate var androidOwner: AndroidIdle.Generation?
    public fileprivate(set) var hasAgentCommand: Bool?
    public fileprivate(set) var hasE2ECommand: Bool?
    public fileprivate(set) var slim: Slim?
    public fileprivate(set) var preboot: Preboot?
    fileprivate let ownsAndroidAVD: Bool?
    fileprivate let usesManagedDevices: Bool?

    public struct Slim: Codable, Equatable, Sendable {
        public let simulatorID: Device.ID
        public let keeping: [SimulatorSlim.Group]
        public fileprivate(set) var reducesWallpaperWork: Bool?
        public fileprivate(set) var wallpaperSetupPending: Bool?
        public fileprivate(set) var unloaded: [String]?

        static func policy(for id: Device.ID, keeping: Set<SimulatorSlim.Group>?, reduce: Bool) -> Self? {
            // A conflict copy may skip gallery rendering, but only explicit --slim can unload services.
            guard keeping != nil || reduce else { return nil }
            let retained = SimulatorSlim.Group.allCases.filter { keeping?.contains($0) ?? ($0 != .wallpaper) }
            return Self(simulatorID: id, keeping: retained,
                        reducesWallpaperWork: keeping == nil ? nil : reduce && !retained.contains(.wallpaper),
                        wallpaperSetupPending: keeping == nil ? true : nil)
        }

        var ownsWallpaperPreference: Bool {
            reducesWallpaperWork == true && !keeping.contains(.wallpaper)
        }
    }

    public enum Startup: Codable, Equatable, Sendable {
        case requesting
        case submitted
        case failed([String])
    }

    public enum Assignment: Equatable, Sendable {
        case iOS(GroupMember)
        case android(GroupMember)
        case pair(ios: GroupMember, android: GroupMember)

        fileprivate init?(_ members: [GroupMember]) {
            guard let first = members.first, let last = members.last else { return nil }
            switch (members.count, first.platform, last.platform) {
            case (1, .simulator, _): self = .iOS(first)
            case (1, .android, _): self = .android(first)
            case (2, .simulator, .android): self = .pair(ios: first, android: last)
            case (2, .android, .simulator): self = .pair(ios: last, android: first)
            default: return nil
            }
        }
    }

    public var assignment: Assignment? { Assignment(members) }

    public var watchesAndroidIdle: Bool {
        startup == .submitted && closedAt == nil && androidAutoPause != false && members.contains { $0.platform == .android }
    }

    func matchesAndroidGeneration(_ instance: ManagedDevices.AndroidInstance) -> Bool {
        if let androidOwner { return AndroidIdle.Generation(instance) == androidOwner }
        if ownsAndroidAVD == true { return instance.sessionID == id }
        let start = Double(instance.startSeconds) + Double(instance.startMicroseconds) / 1_000_000
        return start <= createdAt.timeIntervalSince1970
    }

    public var isInUse: Bool { hasAgentCommand == true || (leaseUntil.map { $0 > .now } ?? false) }

    fileprivate mutating func setLease(for duration: TimeInterval?) {
        let now = Date.now
        leaseUntil = duration.map { now.addingTimeInterval($0) }
        if members.contains(where: { $0.platform == .android }) {
            androidReleasedAt = duration == nil ? now : nil
            androidLeaseTime = .init(date: leaseUntil ?? now, uptime: AndroidIdle.uptime + (duration ?? 0))
        }
    }

    public func group() -> DeviceGroup {
        DeviceGroup(name: name, members: members)
    }
}

public enum DeviceSessions {
    private static var directory: URL {
        if let path = ProcessInfo.processInfo.environment["DEVICES_SESSION_HOME"], path.hasPrefix("/") {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        if let path = Bundle.main.object(forInfoDictionaryKey: "DevicesSessionHome") as? String, path.hasPrefix("/") {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return URL.applicationSupportDirectory.appending(path: "Devices/Sessions", directoryHint: .isDirectory)
    }

    private static var leaseDuration: TimeInterval { 300 }
    private static let changeNotification = "local.devices.workspace.sessions.changed"

    public static func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let queue = DispatchQueue.global(qos: .utility)
            var token: Int32 = 0
            let status = notify_register_dispatch(changeNotification, &token, queue) { _ in
                continuation.yield()
            }
            let registration = status == NOTIFY_STATUS_OK ? token : nil
            // Lease deadlines and abandoned agent locks can change without a write.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(100))
            timer.setEventHandler { continuation.yield() }
            continuation.onTermination = { _ in
                if let registration { notify_cancel(registration) }
                timer.cancel()
            }
            timer.activate()
            continuation.yield()
        }
    }

    public static func list() throws -> [DeviceSession] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let records = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
            .compactMap { file -> DeviceSession? in
                let session = try JSONDecoder().decode(DeviceSession.self, from: Data(contentsOf: file))
                guard session.usesManagedDevices == true else { return nil }
                return session
            }
            .sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }

        // Older versions allowed overlapping sessions. Closing the latest owner must
        // never revive an earlier canvas pointing at the same device.
        var claimed = Set<Device.ID>()
        return records.compactMap { record in
            let ids = record.members.map(\.id)
            defer { claimed.formUnion(ids) }
            guard record.closedAt == nil, claimed.isDisjoint(with: ids) else { return nil }
            var session = record
            session.hasAgentCommand = agentIsRunning(session.id)
            session.hasE2ECommand = isE2ERunning(session.id) ? true : nil
            return session
        }
    }

    static func reusableSimulator(in inventory: Inventory, excluding claimed: Set<Device.ID>) throws -> Device {
        for state in ["Booted", "Booting", "Shutdown"] {
            if let device = inventory.devices.first(where: {
                $0.platform == .simulator && $0.state == state && !claimed.contains($0.id)
            }) { return device }
        }
        throw DeviceError("No unassigned iOS simulator is available. Close a finished session to reuse its device.")
    }

    public static func start(name: String, targets: [String], slimKeeping: Set<SimulatorSlim.Group>? = nil,
                             androidFullHD: Bool = false, androidCold: Bool = false,
                             androidRequireRestore: Bool = false) throws -> DeviceSession {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DeviceError("Enter a session name.") }
        let invalidAssignment = DeviceError("A session requires one iOS simulator, one Android emulator, or one of each.")
        guard (1...2).contains(targets.count) else { throw invalidAssignment }
        if slimKeeping != nil, !targets.contains(where: { $0.hasPrefix("simulator:") }) {
            throw DeviceError("A slim session requires an iOS simulator.")
        }
        if slimKeeping != nil, targets.contains("simulator:auto") {
            throw DeviceError("simulator:auto reuses an existing simulator and cannot be combined with --slim.")
        }
        if androidRequireRestore && (androidCold || !targets.contains(where: { $0.hasPrefix("avd:") })) {
            throw DeviceError("--require-restore requires an avd: template and cannot be combined with --cold.")
        }
        if (androidFullHD || androidCold) && !targets.contains(where: { $0.hasPrefix("avd:") }) {
            throw DeviceError("--full-hd and --cold require an avd: template.")
        }
        if targets.contains(where: { $0.hasPrefix("simulator:") }) { try reapExpiredPreboots() }
        let inventory = targets.allSatisfy { $0.hasPrefix("avd:") }
            ? Inventory(devices: [], issues: []) : Devices.inventory()
        let id = UUID()
        defer { notify_post(changeNotification) }
        return try locked("agent-\(id.uuidString)") {
            try start(id: id, name: name, slimKeeping: slimKeeping, androidCold: androidCold,
                      androidRequireRestore: androidRequireRestore) { claimed in
                let requested = try targets.map { target -> Destination in
                    if target == "simulator:auto" {
                        return .existing(try reusableSimulator(in: inventory, excluding: claimed))
                    }
                    return try Destination(target, inventory: inventory, fullHD: androidFullHD)
                }
                guard DeviceSession.Assignment(requested.map(\.member)) != nil else { throw invalidAssignment }
                return requested
            }
        }
    }

    private static func start(id: UUID, name: String, slimKeeping: Set<SimulatorSlim.Group>?, androidCold: Bool,
                              androidRequireRestore: Bool, resolve: (Set<Device.ID>) throws -> [Destination]) throws -> DeviceSession {
        let (session, destinations) = try locked("claims") {
            let claimed = Set(try list().flatMap { $0.members.map(\.id) })
            let requested = try resolve(claimed)
            var destinations = requested
            var slim: DeviceSession.Slim?
            // Check Android availability before creating a persistent simulator for a pair.
            for platform in [Device.Platform.android, .simulator] {
                guard let index = requested.firstIndex(where: { $0.member.platform == platform }) else { continue }
                let destination = requested[index]
                if platform == .simulator, case .existing(let source) = destination,
                   slimKeeping != nil || claimed.contains(source.id) {
                    let (dedicated, policy) = try Devices.newSimulator(like: source, session: id, keeping: slimKeeping)
                    destinations[index] = .existing(dedicated)
                    slim = policy
                } else if claimed.contains(destination.member.id) {
                    destinations[index] = try destination.independentAndroidCopy(excluding: claimed)
                } else if case .template(let device, _) = destination {
                    if try ManagedDevices.runningEmulators()[device.identifier] != nil {
                        destinations[index] = try destination.independentAndroidCopy(excluding: claimed)
                    } else {
                        try DeviceCapacity.requireSlot(.android)
                    }
                }
            }
            let now = Date.now
            var session = DeviceSession(id: id, name: name, members: destinations.map(\.member), createdAt: now,
                                        startup: .requesting, slim: slim,
                                        ownsAndroidAVD: destinations.contains(where: \.isTemplate) ? true : nil,
                                        usesManagedDevices: true)
            session.setLease(for: leaseDuration)
            try save(session)
            return (session, destinations)
        }
        notify_post(changeNotification)

        let results = OSAllocatedUnfairLock(initialState: (failures: [Int: String](), unloaded: [String]?.none, boot: AndroidBoot?.none))
        DispatchQueue.concurrentPerform(iterations: destinations.count) { index in
            do {
                let destination = destinations[index]
                if slimKeeping != nil, let slim = session.slim,
                   case .existing(let dedicated) = destination, dedicated.id == slim.simulatorID {
                    let unloaded = try SimulatorSlim.start(dedicated, in: session)
                    results.withLock { $0.unloaded = unloaded }
                } else {
                    if let boot = try destination.start(session: session.id, cold: androidCold,
                                                        requireRestore: androidRequireRestore) {
                        results.withLock { $0.boot = boot }
                        if androidRequireRestore && boot.outcome != .restored {
                            throw DeviceError(boot.reason ?? "The Android snapshot was not restored.")
                        }
                    }
                }
            } catch {
                results.withLock { $0.failures[index] = "\(session.members[index].name): \(error.localizedDescription)" }
            }
        }
        let result = results.withLock { $0 }
        var errors = destinations.indices.compactMap { result.failures[$0] }
        if !errors.isEmpty {
            do { try shutdownDedicatedDevices(session) }
            catch { errors.append(error.localizedDescription) }
        }
        do {
            return try locked("claims") {
                var current = try load(session.id)
                current.startup = errors.isEmpty ? .submitted : .failed(errors)
                current.androidBoot = result.boot
                if errors.isEmpty, let member = current.members.first(where: { $0.platform == .android }),
                   let device = try androidDevice(in: current),
                   let instance = try ManagedDevices.runningEmulators()[device.identifier], instance.avd == member.name {
                    current.androidOwner = AndroidIdle.Generation(instance)
                }
                if current.slim != nil {
                    current.slim?.unloaded = errors.isEmpty ? result.unloaded : nil
                    current.setLease(for: leaseDuration)
                }
                try save(current)
                return current
            }
        } catch {
            if errors.isEmpty {
                do { try shutdownDedicatedDevices(session) }
                catch let cleanup { throw DeviceError("\(error.localizedDescription)\n\(cleanup.localizedDescription)") }
            }
            throw error
        }
    }

    public static func preboot(name: String, target: String, timeout: Int, launch: String? = nil,
                               supervise: (UUID) throws -> Void) throws -> DeviceSession {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, (1...60).contains(timeout) else {
            throw DeviceError("Preboot requires a name and a timeout of 1 to 60 seconds.")
        }
        if let launch { try Devices.validateBundleID(launch) }
        try reapExpiredPreboots()
        let id = UUID()
        defer { notify_post(changeNotification) }
        return try locked("agent-\(id.uuidString)") {
            let (device, reservation) = try locked("claims") {
                let claimed = Set(try list().flatMap { $0.members.map(\.id) })
                let device = try prebootTarget(in: Devices.inventory(), target: target, excluding: claimed)
                let now = Date.now
                let preboot = DeviceSession.Preboot(expiresAt: now.addingTimeInterval(TimeInterval(timeout)),
                                                    launchBundleID: launch)
                let session = DeviceSession(id: id, name: name, members: [GroupMember(device: device)],
                                            createdAt: now, leaseUntil: preboot.expiresAt, startup: .requesting,
                                            preboot: preboot, ownsAndroidAVD: nil, usesManagedDevices: true)
                try save(session)
                return (device, session)
            }
            var session = reservation
            var booted = false
            do {
                // A concurrent external boot must fail this reservation, never be adopted.
                try ManagedDevices.require(device)
                try Devices.xcrun(["simctl", "boot", device.identifier])
                booted = true
                session.preboot?.boot = try SimulatorBoot.identify(device)
                session.startup = .submitted
                try locked("claims") { try save(session) }
                guard session.leaseUntil.map({ $0 > .now }) == true else {
                    throw DeviceError("The preboot reservation expired during startup.")
                }
                try supervise(id)
                return session
            } catch {
                if booted {
                    guard let boot = session.preboot?.boot else {
                        _ = try markClosed(id)
                        throw DeviceError("Could not verify ownership after boot. Check \(device.id) before stopping it. \(error.localizedDescription)")
                    }
                    try boot.shutdown(device)
                }
                _ = try markClosed(id)
                throw error
            }
        }
    }

    // The CLI supervisor owns the deadline even if a readiness probe stalls.
    public static func supervisePreboot(_ id: UUID) throws {
        guard let pending = try load(id).preboot, let boot = pending.boot else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try Devices.xcrun(["simctl", "bootstatus", boot.identifier])
                // bootstatus already waited for this boot. Do not scan unrelated devices on every probe.
                while let current = try load(id).preboot, current.boot == boot, current.expiresAt > .now {
                    let device = try Devices.operationTarget("simulator:" + boot.identifier)
                    guard boot.matches(device) else { return }
                    if Devices.diagnose(device).ready {
                        try finishPreboot(id, device: device, boot: boot)
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
            } catch {
                _ = try? cancelPreboot(id)
            }
        }
        while pending.expiresAt > .now {
            Thread.sleep(forTimeInterval: min(1, max(0, pending.expiresAt.timeIntervalSinceNow)))
            guard try list().contains(where: { $0.id == id && $0.preboot != nil }) else { return }
        }
        try stopExpiredPreboot(id)
    }

    private static func finishPreboot(_ id: UUID, device: Device, boot: SimulatorBoot) throws {
        // Serialize launch with cancellation and handoff, without blocking unrelated session claims.
        try locked("agent-\(id.uuidString)") {
            let reservation = try load(id)
            guard let pending = reservation.preboot, !pending.ready, pending.boot == boot,
                  reservation.startup == .submitted, case .iOS(let member) = reservation.assignment,
                  member.id == device.id, boot.matches(device), pending.expiresAt > .now else { return }
            var failure: String?
            if let bundleID = pending.launchBundleID {
                do {
                    try ManagedDevices.require(device)
                    try Devices.validateBundleID(bundleID)
                    let remaining = min(10, pending.expiresAt.timeIntervalSinceNow)
                    guard remaining > 0, boot.matches(device) else { return }
                    _ = try RustCore.call(.prelaunch(identifier: boot.identifier, bundleID: bundleID,
                                                     timeoutMS: UInt64(remaining * 1000)))
                } catch {
                    failure = "Could not launch \(bundleID) during preboot. \(error.localizedDescription)"
                }
            }
            try locked("claims") {
                var session = try load(id)
                guard session.preboot == pending, pending.expiresAt > .now, boot.matches(device) else { return }
                if let failure {
                    session.startup = .failed([failure])
                } else {
                    session.preboot?.ready = true
                }
                try save(session)
            }
        }
    }

    // Recover overdue reservations if a supervisor was interrupted.
    public static func reapExpiredPreboots() throws {
        for session in try list() {
            if let pending = session.preboot, pending.expiresAt <= .now, session.hasAgentCommand != true {
                try stopExpiredPreboot(session.id)
            }
        }
    }

    private static func stopExpiredPreboot(_ id: UUID) throws {
        for attempt in 0...2 {
            guard try list().contains(where: { $0.id == id && $0.preboot != nil }) else { return }
            do {
                _ = try cancelPreboot(id)
                return
            } catch {
                if attempt == 2 { throw error }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    private static func activatePreboot(_ id: UUID) throws -> DeviceSession {
        defer { notify_post(changeNotification) }
        return try locked("agent-\(id.uuidString)") {
            try locked("claims") {
                var session = try load(id)
                guard let pending = session.preboot else { return session }
                guard pending.ready, pending.expiresAt > .now, case .iOS(let member) = session.assignment,
                      let boot = pending.boot, boot.matches(try Devices.operationTarget(member.id)) else {
                    throw DeviceError("The preboot reservation expired or the simulator restarted.")
                }
                session.preboot = nil
                session.leaseUntil = .now.addingTimeInterval(leaseDuration)
                try save(session)
                return session
            }
        }
    }

    public static func cancelPreboot(_ id: UUID) throws -> DeviceSession {
        guard try load(id).preboot != nil else { throw DeviceError("This session has no pending preboot.") }
        return try closeSession(id, pendingOnly: true)
    }

    // First boot can replace the preferences database. Wait outside the lock so close can cancel the boot.
    public static func finishWallpaperSetup(_ id: UUID) throws {
        let session = try load(id)
        guard let slim = session.slim, slim.wallpaperSetupPending == true else { return }
        guard session.startup == .submitted, !slim.keeping.contains(.wallpaper),
              SimulatorSlim.Plan(keeping: Set(slim.keeping)).unload.isEmpty else {
            throw DeviceError("This session has no pending wallpaper setup.")
        }
        let device = try ownedSimulator(session, slim)
        try ManagedDevices.require(device)
        try Devices.xcrun(["simctl", "bootstatus", device.identifier])
        try locked("wallpaper-\(id.uuidString)") {
            let current = try load(id)
            guard current.startup == .submitted, current.slim == slim else { return }
            _ = try ownedSimulator(current, slim)
            func record(owns: Bool, pending: Bool) throws {
                try locked("claims") {
                    var updated = try load(id)
                    updated.slim?.reducesWallpaperWork = owns
                    updated.slim?.wallpaperSetupPending = pending ? true : nil
                    if !pending { updated.slim?.unloaded = [] }
                    try save(updated)
                }
            }
            let applied = try SimulatorSlim.configureWallpaper(device, name: Devices.slimSimulatorName(id),
                                                              owned: slim.ownsWallpaperPreference) {
                // Persist ownership first so close can undo an interrupted write.
                try record(owns: true, pending: true)
            }
            try record(owns: applied, pending: false)
        }
    }

    static func withSimulatorControl<T>(_ id: UUID, _ body: (Device) throws -> T) throws -> T {
        try locked("agent-\(id.uuidString)", wait: false) {
            try locked("manual-\(id.uuidString)", wait: false) {
                let session = try load(id)
                guard session.startup == .submitted, session.preboot == nil,
                      let member = session.members.first(where: { $0.platform == .simulator }),
                      let device = Devices.inventory().devices.first(where: member.matches), device.isReady else {
                    throw DeviceError("No stalled, unlocked iOS display in this session.")
                }
                return try body(device)
            }
        }
    }

    public static func recoverDisplay(_ id: UUID) throws -> InputDiagnostics {
        try withSimulatorControl(id) { try recoverDisplay(on: $0) }
    }

    static func recoverDisplay(
        on device: Device, blankSince: ContinuousClock.Instant? = nil, beforeLock: () throws -> Void = {}
    ) throws -> InputDiagnostics {
        guard Devices.diagnose(device).canRecoverDisplay else {
            throw DeviceError("No stalled, unlocked iOS display in this session.")
        }
        try SimulatorScreen.recover(device, blankSince: blankSince, beforeLock: beforeLock)
        let result = Devices.diagnose(device)
        guard result.ready else { throw DeviceError(result.summary) }
        return result
    }

    public static func waitUntilReady(_ id: UUID, isCancelled: () -> Bool = { false }) throws -> DeviceSession {
        let deadline = ContinuousClock.now + .seconds(180)
        var bootChecked: Set<Device.ID> = []
        var androidUse: AndroidUse?
        defer { withExtendedLifetime(androidUse) {} }
        var issue = ""
        while ContinuousClock.now < deadline {
            let session = try load(id)
            if case .failed(let errors) = session.startup {
                if session.preboot != nil { _ = try cancelPreboot(id) }
                throw DeviceError(errors.joined(separator: "\n"))
            }
            if isCancelled() {
                if session.preboot != nil { _ = try cancelPreboot(id) }
                throw CancellationError()
            }
            if let pending = session.preboot {
                guard pending.expiresAt > .now else { throw DeviceError("The preboot reservation expired.") }
                if pending.ready { return try activatePreboot(id) }
                Thread.sleep(forTimeInterval: 0.1)
                continue
            }
            if session.startup == .submitted {
                if session.slim?.wallpaperSetupPending == true {
                    try finishWallpaperSetup(id)
                    continue
                }
                if androidUse == nil { androidUse = try beginAndroidUse(session) }
                let inventory = Devices.inventory()
                let ready = session.members.compactMap { member in
                    inventory.devices.first { member.matches($0) && $0.isReady }
                }
                if ready.count == session.members.count {
                    for device in ready where device.platform == .simulator && !bootChecked.contains(device.id) {
                        if session.slim?.simulatorID != device.id { try Devices.boot(device) }
                        bootChecked.insert(device.id)
                    }
                    let failures = ready.map(Devices.diagnose).filter { !$0.ready }
                    if failures.isEmpty { return session }
                    issue = failures.map(\.summary).joined(separator: " ")
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw DeviceError("The devices in session \(id) did not finish starting. \(issue)")
    }

    public static func renew(_ id: UUID) throws -> DeviceSession {
        let use = try beginAndroidUse(load(id))
        return try withExtendedLifetime(use) { try extendLease(id) }
    }

    private static func extendLease(_ id: UUID) throws -> DeviceSession {
        let renewed = try locked("claims") {
            var session = try load(id)
            guard session.preboot == nil else { throw DeviceError("Run 'devices session wait' to use a preboot reservation.") }
            guard session.closedAt == nil else { throw DeviceError("This session is closed.") }
            session.setLease(for: leaseDuration)
            try save(session)
            return session
        }
        notify_post(changeNotification)
        AndroidIdle.signal()
        return renewed
    }

    public static func release(_ id: UUID) throws -> DeviceSession {
        if try load(id).preboot != nil { return try cancelPreboot(id) }
        let released = try locked("agent-\(id.uuidString)", wait: false) { try endLease(id) }
        notify_post(changeNotification)
        AndroidIdle.signal()
        return released
    }

    public static func closeSession(_ id: UUID) throws -> DeviceSession {
        if try load(id).preboot != nil { return try cancelPreboot(id) }
        return try closeSession(id, pendingOnly: false)
    }

    private static func closeSession(_ id: UUID, pendingOnly: Bool) throws -> DeviceSession {
        let closed = try locked("agent-\(id.uuidString)", wait: pendingOnly) {
            let session = try load(id)
            if pendingOnly && session.preboot == nil { throw DeviceError("This session has no pending preboot.") }
            if let boot = session.preboot?.boot, case .iOS(let member) = session.assignment {
                try boot.shutdown(Devices.parseDeviceID(member.id))
            }
            guard session.preboot != nil || session.ownsAndroidAVD == true || session.slim != nil || session.startup != .requesting ||
                    Date.now.timeIntervalSince(session.createdAt) >= leaseDuration else {
                throw DeviceError("Wait for the startup request to finish before closing this session.")
            }
            let use = try beginAndroidUse(session)
            defer { withExtendedLifetime(use) {} }
            if session.slim?.wallpaperSetupPending == true {
                return try locked("wallpaper-\(id.uuidString)") {
                    try shutdownDedicatedDevices(load(id))
                    return try markClosed(id)
                }
            }
            try shutdownDedicatedDevices(session)
            return try markClosed(id)
        }
        notify_post(changeNotification)
        AndroidIdle.signal()
        return closed
    }

    private static func markClosed(_ id: UUID) throws -> DeviceSession {
        try locked("claims") {
            var session = try load(id)
            session.leaseUntil = nil
            session.closedAt = .now
            session.preboot = nil
            try save(session)
            return session
        }
    }

    private static func shutdownDedicatedDevices(_ session: DeviceSession) throws {
        var failures = [String]()
        if session.ownsAndroidAVD == true {
            do { try closeAndroid(session) }
            catch { failures.append("Could not clean up the Android session: \(error.localizedDescription)") }
        }
        if let slim = session.slim {
            do {
                try SimulatorSlim.shutdown(ownedSimulator(session, slim), name: Devices.slimSimulatorName(session.id),
                                           reducesWallpaperWork: slim.ownsWallpaperPreference)
            } catch { failures.append("Could not clean up the slim simulator: \(error.localizedDescription)") }
        }
        if !failures.isEmpty { throw DeviceError(failures.joined(separator: "\n")) }
    }

    private static func closeAndroid(_ session: DeviceSession) throws {
        let instances = try ManagedDevices.runningEmulators().filter { $0.value.sessionID == session.id }
        guard let member = session.members.first(where: { $0.platform == .android }), instances.count <= 1 else {
            throw DeviceError("Cannot verify the session emulator.")
        }
        if let (serial, instance) = instances.first {
            guard member.id == "android:" + serial, instance.avd == member.name else {
                throw DeviceError("The Android session owner changed.")
            }
            try Devices.stopAndroid(instance)
        }
        let home = AndroidSessionAVD.directory(for: session.id)
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private static func ownedSimulator(_ session: DeviceSession, _ slim: DeviceSession.Slim) throws -> Device {
        let name = Devices.slimSimulatorName(session.id)
        let device = try Devices.parseDeviceID(slim.simulatorID)
        guard session.usesManagedDevices == true, device.platform == .simulator,
              session.members.contains(GroupMember(id: device.id, name: name)) else {
            throw DeviceError("Session \(session.id) does not own simulator '\(slim.simulatorID)'.")
        }
        return device
    }

    private static func endLease(_ id: UUID) throws -> DeviceSession {
        try locked("claims") {
            var session = try load(id)
            session.setLease(for: nil)
            try save(session)
            return session
        }
    }

    public static func withE2E<T>(
        _ id: UUID, isCancelled: () -> Bool = { false }, _ operation: (DeviceSession) throws -> T
    ) throws -> T {
        try withAgent(id) { session in
            try locked("e2e-\(id.uuidString)") {
                notify_post(changeNotification)
                // Let admitted manual gestures finish their touch-up before the test starts.
                let manual = directory.appending(path: "manual-\(id.uuidString).lock")
                while !isCancelled() {
                    do {
                        try withDeviceFileLock(at: manual, wait: false) {}
                    } catch DeviceFileLockError.busy {
                        Thread.sleep(forTimeInterval: 0.05)
                        continue
                    }
                    return try operation(session)
                }
                throw CancellationError()
            }
        }
    }

    public final class ManualInputLease: Sendable {
        private let descriptor: Int32

        fileprivate init(descriptor: Int32) { self.descriptor = descriptor }

        deinit { close(descriptor) }
    }

    public static func acquireManualInput(_ id: UUID) throws -> ManualInputLease? {
        guard !isE2ERunning(id) else { return nil }
        let path = directory.appending(path: "manual-\(id.uuidString).lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let lease = ManualInputLease(descriptor: descriptor)
        while flock(descriptor, LOCK_SH | LOCK_NB) != 0 {
            if errno == EWOULDBLOCK { return nil }
            if errno != EINTR { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
        return isE2ERunning(id) ? nil : lease
    }

    public static func isE2ERunning(_ id: UUID) -> Bool {
        lockIsHeld("e2e-\(id.uuidString)")
    }

    public static func withAgent<T>(_ id: UUID, _ operation: (DeviceSession) throws -> T) throws -> T {
        defer {
            notify_post(changeNotification)
            AndroidIdle.signal()
        }
        return try locked("agent-\(id.uuidString)", wait: false) {
            let use = try beginAndroidUse(load(id))
            defer { withExtendedLifetime(use) {} }
            let session = try extendLease(id)
            let queue = DispatchQueue(label: "devices.session.lease")
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { _ = try? extendLease(id) }
            timer.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30))
            timer.resume()
            defer {
                queue.sync {
                    timer.cancel()
                    _ = try? endLease(id)
                }
            }
            return try operation(session)
        }
    }

    private static func androidDevice(in session: DeviceSession) throws -> Device? {
        guard let member = session.members.first(where: { $0.platform == .android }) else { return nil }
        let device = try Devices.parseDeviceID(member.id)
        guard let instance = try ManagedDevices.connectedEmulators()[device.identifier], instance.avd == member.name,
              session.matchesAndroidGeneration(instance) else { return nil }
        return Device(identifier: device.identifier, name: member.name, platform: .android, state: "device", isReady: true)
    }

    private static func beginAndroidUse(_ session: DeviceSession) throws -> AndroidUse? {
        guard let device = try androidDevice(in: session) else { return nil }
        return try Devices.beginAndroidUse(device, sessionID: session.id)
    }

    public static func resumeAndroid(_ device: Device) throws -> DeviceSession {
        guard device.platform == .android,
              let session = try list().first(where: { $0.members.contains(where: { $0.matches(device) }) }) else {
            throw DeviceError("Resume requires an Android emulator assigned to an open session.")
        }
        let use = try Devices.beginAndroidUse(device, sessionID: session.id, forceResume: true)
        return try withExtendedLifetime(use) { try extendLease(session.id) }
    }

    public static func setAndroidAutoPause(_ id: UUID, enabled: Bool) throws -> DeviceSession {
        let session = try load(id)
        guard session.closedAt == nil, session.members.contains(where: { $0.platform == .android }) else {
            throw DeviceError("Auto-pause requires an open Android session.")
        }
        let use = try beginAndroidUse(session)
        defer { withExtendedLifetime(use) {} }
        let updated = try locked("claims") {
            var current = try load(id)
            guard current.closedAt == nil else { throw DeviceError("This session is closed.") }
            current.androidAutoPause = enabled
            try save(current)
            return current
        }
        AndroidIdle.signal()
        return updated
    }

    public static func superviseAndroidIdle(_ id: UUID) throws {
        try withDeviceFileLock(at: directory.appending(path: "android-watch-\(id.uuidString).lock"), wait: false) {
            guard let session = try list().first(where: { $0.id == id }), let device = try androidDevice(in: session),
                  let instance = try ManagedDevices.connectedEmulators()[device.identifier] else { return }
            let idle = AndroidIdle(serial: device.identifier, instance: instance)
            let wake = DispatchSemaphore(value: 0)
            let queue = DispatchQueue.global(qos: .utility)
            var token: Int32 = 0
            let registration = notify_register_dispatch(AndroidIdle.notification, &token, queue) { _ in wake.signal() }
            defer { if registration == NOTIFY_STATUS_OK { notify_cancel(token) } }

            func watchDirectory(_ url: URL) throws -> any DispatchSourceFileSystemObject {
                let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
                guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
                source.setEventHandler { wake.signal() }
                source.setCancelHandler { close(fd) }
                source.activate()
                return source
            }
            let sessionWrites = try watchDirectory(directory)
            defer { sessionWrites.cancel() }
            try FileManager.default.createDirectory(at: AndroidIdle.directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let pauseChanges = try watchDirectory(AndroidIdle.directory)
            defer { pauseChanges.cancel() }
            let exit = DispatchSource.makeProcessSource(identifier: instance.pid, eventMask: .exit, queue: queue)
            exit.setEventHandler { wake.signal() }
            exit.activate()
            defer { exit.cancel() }

            var legacyLeaseTime: AndroidIdle.LeaseTime?
            func remainingGrace(_ session: DeviceSession) throws -> TimeInterval {
                let source = [session.leaseUntil, session.androidReleasedAt].compactMap { $0 }.max() ?? session.createdAt
                let uptime = AndroidIdle.uptime
                let leaseUptime: TimeInterval
                if let anchor = session.androidLeaseTime, anchor.date == source {
                    leaseUptime = anchor.uptime
                } else {
                    // Older records have only a wall clock date. Convert each value once so clock changes cannot keep extending it.
                    if legacyLeaseTime?.date != source {
                        let remaining = min(source.timeIntervalSinceNow, leaseDuration)
                        legacyLeaseTime = .init(date: source, uptime: uptime + remaining)
                    }
                    leaseUptime = legacyLeaseTime?.uptime ?? uptime
                }
                return max(leaseUptime, try idle.lastActivity()) + AndroidIdle.grace - uptime
            }

            var confirmedPause = false
            while instance.isRunning {
                guard let current = try list().first(where: { $0.id == id }),
                      current.members.contains(where: { $0.matches(device) }) else { return }
                var delay: TimeInterval = 60
                if current.watchesAndroidIdle {
                    let remaining = try remainingGrace(current)
                    if remaining > 0 {
                        delay = remaining
                    } else if !confirmedPause || !idle.isPaused {
                        delay = 10
                        do {
                            try withDeviceFileLock(at: idle.useLock, wait: false) {
                                guard let latest = try list().first(where: { $0.id == id }), latest.watchesAndroidIdle,
                                      latest.members.contains(where: { $0.matches(device) }),
                                      latest.matchesAndroidGeneration(instance), latest.hasAgentCommand != true,
                                      try remainingGrace(latest) <= 0,
                                      instance.ownsConsole(device.identifier) else { return }
                                try idle.pause()
                                confirmedPause = true
                                delay = 60
                            }
                        } catch DeviceFileLockError.busy {
                            // The owner may have died without a notification. Recheck only after the lease has expired.
                        } catch {
                            confirmedPause = false
                        }
                    }
                }
                _ = wake.wait(timeout: .now() + delay)
            }
        }
    }

    private static func file(_ id: UUID) -> URL {
        directory.appending(path: id.uuidString).appendingPathExtension("json")
    }

    public static func load(_ id: UUID) throws -> DeviceSession {
        guard var session = try list().first(where: { $0.id == id }) else {
            throw DeviceError("Unknown, closed or superseded session \(id).")
        }
        session.hasAgentCommand = nil
        session.hasE2ECommand = nil
        return session
    }

    private static func save(_ session: DeviceSession) throws {
        try JSONEncoder().encode(session).write(to: file(session.id), options: .atomic)
    }

    private static func agentIsRunning(_ id: UUID) -> Bool {
        lockIsHeld("agent-\(id.uuidString)")
    }

    private static func lockIsHeld(_ name: String) -> Bool {
        let lock = open(directory.appending(path: name + ".lock").path, O_RDONLY | O_CLOEXEC)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        return flock(lock, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    private static func locked<T>(_ name: String, wait: Bool = true, _ body: () throws -> T) throws -> T {
        do {
            return try withDeviceFileLock(at: directory.appending(path: name + ".lock"), wait: wait, body)
        } catch DeviceFileLockError.busy {
            throw DeviceError("This session already has an active command.")
        }
    }

    static func bootLog(_ id: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory.appending(path: id).appendingPathExtension("log")
    }

    private enum Destination: Sendable {
        case existing(Device)
        case template(Device, fullHD: Bool)

        init(_ value: String, inventory: Inventory, fullHD: Bool) throws {
            if value.hasPrefix("avd:"), let split = value.lastIndex(of: "@") {
                let name = String(value[value.index(value.startIndex, offsetBy: 4)..<split])
                let id = "android:emulator-" + value[value.index(after: split)...]
                self = .template(try Devices.androidBootTarget(id: id, avd: name), fullHD: fullHD)
            } else {
                guard let device = inventory.devices.first(where: { $0.id == value }) else {
                    throw DeviceError("Device '\(value)' was not found. Run 'devices list'.")
                }
                self = .existing(device)
            }
        }

        var isTemplate: Bool {
            if case .template = self { return true }
            return false
        }

        var member: GroupMember {
            switch self {
            case .existing(let device), .template(let device, _): GroupMember(device: device)
            }
        }

        func independentAndroidCopy(excluding claimed: Set<Device.ID>) throws -> Destination {
            switch self {
            case .existing(let device), .template(let device, _):
                try DeviceCapacity.requireSlot(.android)
                let running = try ManagedDevices.runningEmulators()
                let original = running[device.identifier]
                let requestedHD = if case .template(_, let hd) = self { hd } else { false }
                let fullHD = requestedHD || (original?.avd == device.name && original?.fullHD == true)
                for port in stride(from: 5554, through: 5682, by: 2) {
                    let serial = "emulator-\(port)"
                    let id = "android:" + serial
                    guard !claimed.contains(id), running[serial] == nil,
                          !Devices.portInUse(String(port)), !Devices.portInUse(String(port + 1)) else { continue }
                    return .template(try Devices.androidBootTarget(id: id, avd: device.name),
                                     fullHD: fullHD)
                }
                throw DeviceError("No free Android emulator port pair remains.")
            }
        }

        func start(session: UUID, cold: Bool, requireRestore: Bool) throws -> AndroidBoot? {
            switch self {
            case .existing(let device):
                try ManagedDevices.require(device)
                if device.canBoot { try Devices.boot(device, wait: false) }
                return nil
            case .template(let device, let fullHD):
                return try Devices.startAndroidSession(device, session: session, fullHD: fullHD,
                                                       cold: cold, requireRestore: requireRestore)
            }
        }
    }
}

public extension Devices {
    static func createSimulator(name: String, type: String, runtime: String) throws -> Device.ID {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !name.hasPrefix("-"),
              !type.isEmpty, !type.hasPrefix("-"), runtime.hasPrefix("com.apple.CoreSimulator.SimRuntime.iOS-") else {
            throw DeviceError("Enter a name, a device type, and an iOS runtime ID from 'xcrun simctl list runtimes'.")
        }
        return try provisionSimulator(["create", name, type, runtime])
    }

    private struct SessionSimulators: Decodable {
        struct Entry: Decodable {
            let udid: UUID
            let deviceTypeIdentifier: String?
            let name: String
            let isAvailable: Bool?
        }
        struct Runtime: Decodable {
            let identifier: String
            let buildversion: String?
        }
        let devices: [String: [Entry]]
        let runtimes: [Runtime]?
    }

    static func slimSimulatorName(_ sessionID: UUID) -> String {
        "Devices-Slim-\(sessionID.uuidString)"
    }

    fileprivate static func newSimulator(like device: Device, session: UUID, keeping: Set<SimulatorSlim.Group>?) throws
        -> (Device, DeviceSession.Slim?) {
        let data = try xcrun(["simctl", "list", "--json"])
        let inventory = try JSONDecoder().decode(SessionSimulators.self, from: data)
        for (runtime, devices) in inventory.devices {
            guard let source = devices.first(where: { $0.udid.uuidString == device.identifier }),
                  source.isAvailable == true, let type = source.deviceTypeIdentifier else { continue }
            if keeping != nil, runtime != SimulatorSlim.runtime {
                throw DeviceError("Slim sessions require iOS 27.0. The source simulator uses \(runtime).")
            }
            let build = inventory.runtimes?.first { $0.identifier == runtime }?.buildversion
            let canReduce = runtime == SimulatorSlim.runtime && SimulatorSlim.Wallpaper.supports(build)
            let name = keeping != nil || canReduce ? slimSimulatorName(session) : "Devices-\(UUID().uuidString.prefix(8))"
            let id = try createSimulator(name: name, type: type, runtime: runtime)
            let dedicated = Device(identifier: try parseDeviceID(id).identifier, name: name, platform: .simulator,
                                   state: "Shutdown", isReady: false)
            let reduce = canReduce && keeping?.contains(.wallpaper) != true
                && SimulatorSlim.Wallpaper.canConfigure(dedicated, build: build)
            return (dedicated, DeviceSession.Slim.policy(for: dedicated.id, keeping: keeping, reduce: reduce))
        }
        throw DeviceError("Cannot determine the device type and runtime of \(device.id).")
    }

    static func cloneSimulator(_ device: Device, name: String) throws -> Device.ID {
        guard device.platform == .simulator, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.hasPrefix("-") else {
            throw DeviceError("Select an iOS simulator and enter a clone name.")
        }
        try ManagedDevices.require(device)
        return try provisionSimulator(["clone", device.identifier, name])
    }

    private static func provisionSimulator(_ arguments: [String]) throws -> Device.ID {
        return try DeviceCapacity.withLock(.simulator) {
            try DeviceCapacity.requireSlot(.simulator)
            let response = try xcrun(["simctl"] + arguments)
            guard let uuid = UUID(uuidString: String(decoding: response, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw DeviceError("CoreSimulator did not return the new device UUID.")
            }
            do {
                try ManagedDevices.registerSimulator(uuid)
            } catch {
                do { try xcrun(["simctl", "delete", uuid.uuidString]) }
                catch let cleanup { throw DeviceError("Could not register or remove the new simulator \(uuid): \(error.localizedDescription) \(cleanup.localizedDescription)") }
                throw error
            }
            return "simulator:\(uuid.uuidString)"
        }
    }

    static func shutdown(_ device: Device) throws {
        switch device.platform {
        case .simulator:
            try shutdownSimulator(device.identifier, state: device.state)
        case .android:
            let use = try beginAndroidUse(device)
            _ = try withExtendedLifetime(use) { try android(device, ["emu", "kill"]) }
        }
    }

    internal static func shutdownSimulator(_ identifier: String, state: String, ownedBoot: SimulatorBoot? = nil) throws {
        guard state != "Shutdown" else { return }
        if state == "Booted", let id = UUID(uuidString: identifier) {
            let root = SimulatorFrames.metadata(id).deletingLastPathComponent()
            SimulatorAppRemoval.wait(in: root.appending(path: "data/Library/MobileInstallation/LaunchServicesOperations"))
        }
        if let ownedBoot {
            let device = try operationTarget("simulator:" + identifier)
            guard ownedBoot.matches(device), try SimulatorBoot.identify(device) == ownedBoot else { return }
        }
        try xcrun(["simctl", "shutdown", identifier])
    }

    internal static func androidBootTarget(id: Device.ID, avd: String) throws -> Device {
        let device = try parseDeviceID(id)
        guard device.platform == .android, let port = Int(device.identifier.dropFirst("emulator-".count)),
              (5554...5682).contains(port), port.isMultiple(of: 2),
              avd.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil else {
            throw DeviceError("Use an AVD name and an even emulator console port from 5554 to 5682.")
        }
        return Device(identifier: device.identifier, name: avd, platform: .android, state: "Booting", isReady: false)
    }

    internal static func stopAndroid(_ instance: ManagedDevices.AndroidInstance) throws {
        if instance.isRunning && kill(instance.pid, SIGTERM) != 0 && errno != ESRCH {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        let deadline = ContinuousClock.now + .seconds(25)
        while instance.isRunning && ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.1) }
        guard !instance.isRunning else { throw DeviceError("The session emulator is still shutting down. Retry after it stops.") }
    }

    static func androidEmulator() throws -> String {
        let environment = ProcessInfo.processInfo.environment
        guard let sdk = environment["ANDROID_HOME"] ?? environment["ANDROID_SDK_ROOT"], sdk.hasPrefix("/") else {
            throw DeviceError("Enter the Devices Nix Android shell to use the Android Emulator.")
        }
        return URL(filePath: sdk).appending(path: "emulator/emulator").path
    }

    static func androidAVDs() throws -> [String] {
        try androidAVDs(using: androidEmulator())
    }

    static func waitForAndroidBoot(_ id: Device.ID) throws {
        let device = try operationTarget(id)
        guard device.platform == .android else { throw DeviceError("Select an Android emulator from 'devices list'.") }
        let deadline = ContinuousClock.now + .seconds(180)
        while ContinuousClock.now < deadline {
            try ManagedDevices.require(device)
            if let output = try? androidCommand(device, ["shell", "getprop", "sys.boot_completed"]),
               String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw DeviceError("Android emulator '\(id)' did not finish starting.")
    }

    private static func androidAVDs(using emulator: String) throws -> [String] {
        let names = try RustCore.call(.run(executable: emulator, arguments: ["-list-avds"]))
        return String(decoding: names, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    static func portInUse(_ port: String) -> Bool {
        let output = try? RustCore.call(.run(executable: "/usr/sbin/lsof", arguments:
            ["-nP", "-a", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]))
        return output?.isEmpty == false
    }

    static func androidStartMicros(_ device: Device) throws -> UInt64 {
        guard device.platform == .android,
              let instance = try ManagedDevices.runningEmulators()[device.identifier],
              instance.ready, instance.ownsConsole(device.identifier) else {
            throw DeviceError("The Android emulator is no longer running.")
        }
        return instance.startSeconds * 1_000_000 + instance.startMicroseconds
    }

    static func bootAndroid(id: Device.ID, avd: String, cold: Bool = false, fullHD: Bool = false) throws {
        try bootAndroid(id: id, avd: avd, cold: cold, fullHD: fullHD, session: nil, workspace: nil)
    }

    internal static func bootAndroid(id: Device.ID, avd: String, cold: Bool, fullHD: Bool, session: UUID?,
                            workspace: AndroidSessionAVD?, preparing: Bool = false) throws {
        let device = try androidBootTarget(id: id, avd: avd)
        let port = String(device.identifier.dropFirst("emulator-".count))
        let emulator = try androidEmulator()
        func waitForConsole(_ instance: ManagedDevices.AndroidInstance, log: URL) throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < deadline {
                guard instance.isRunning else {
                    _ = waitpid(instance.pid, nil, WNOHANG)
                    throw DeviceError("The emulator exited while starting. See \(log.path).")
                }
                if instance.ownsConsole(device.identifier),
                   let response = try? androidCommand(device, ["emu", "avd", "name"]),
                   String(decoding: response, as: UTF8.self).split(whereSeparator: \.isNewline) == [Substring(avd), "OK"] {
                    var ready = instance
                    ready.ready = true
                    try ManagedDevices.saveEmulator(ready, serial: device.identifier)
                    return
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            throw DeviceError("The emulator console did not start. See \(log.path).")
        }
        try DeviceCapacity.withLock(.android) {
            if let current = try ManagedDevices.runningEmulators()[device.identifier] {
                guard session == nil, current.preparingSnapshot != true else { throw DeviceError("Port \(port) is already in use. Choose a free port.") }
                guard current.avd == avd else { throw DeviceError("Port \(port) already belongs to AVD '\(current.avd)'.") }
                if fullHD && current.fullHD != true {
                    throw DeviceError("Choose a free port or shut down \(id) before requesting Full HD.")
                }
                if cold { throw DeviceError("Shut down \(id) before requesting a cold boot.") }
                if !current.ready || !current.ownsConsole(device.identifier) {
                    try waitForConsole(current, log: DeviceSessions.bootLog(device.identifier))
                }
                return
            }
            guard !portInUse(port), !preparing || !portInUse(String((Int(port) ?? 0) + 1)) else { throw DeviceError("Port \(port) is in use outside Devices. Choose a different port.") }
            try DeviceCapacity.requireSlot(.android)
            guard try androidAVDs(using: emulator).contains(avd) else {
                throw DeviceError("AVD '\(avd)' was not found. Run 'devices avds'.")
            }
            let log = try DeviceSessions.bootLog(device.identifier)
            var arguments = ["-avd", avd, "-port", port, "-no-window", "-no-audio", "-gpu", "host",
                             "-no-snapshot-save"]
            if !preparing || !cold { arguments.append("-read-only") }
            if (try? RustCore.call(.run(executable: emulator, arguments: ["-help-share-vid"]))) != nil {
                arguments.append("-share-vid")
            }
            if workspace != nil, !preparing, AndroidVideoEndpoint.supports(emulator: emulator) {
                arguments += ["-grpc-use-token", "-grpc", "0"]
            }
            let restore = workspace?.canRestore ?? !fullHD
            if cold || !restore { arguments.append("-no-snapshot-load") }
            if fullHD { arguments += ["-skin", "1080x1920", "-prop", "qemu.sf.lcd_density=480"] }
            let pid: Int32 = try RustCore.decode(.spawn(executable: emulator, arguments: arguments,
                                                      log: log.path, avdHome: workspace?.home.path))
            do {
                var instance = try ManagedDevices.AndroidInstance(pid: pid, avd: avd)
                instance.fullHD = fullHD
                instance.sessionID = session
                instance.preparingSnapshot = preparing ? true : nil
                try ManagedDevices.saveEmulator(instance, serial: device.identifier)
                try waitForConsole(instance, log: log)
            } catch {
                if waitpid(pid, nil, WNOHANG) == 0 {
                    kill(pid, SIGTERM)
                    let deadline = ContinuousClock.now + .seconds(5)
                    while ContinuousClock.now < deadline, waitpid(pid, nil, WNOHANG) == 0 {
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                    if waitpid(pid, nil, WNOHANG) == 0 {
                        kill(pid, SIGKILL)
                        _ = waitpid(pid, nil, 0)
                    }
                }
                throw error
            }
        }
    }
}
