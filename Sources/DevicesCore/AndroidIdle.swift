import Darwin
import Foundation
import notify

public final class AndroidUse: Sendable {
    private let descriptor: Int32
    private let activity: AndroidIdle?

    fileprivate init(_ descriptor: Int32, activity: AndroidIdle?) {
        self.descriptor = descriptor
        self.activity = activity
    }

    deinit {
        try? activity?.recordActivity()
        close(descriptor)
        if activity != nil { AndroidIdle.signal() }
    }
}

struct AndroidIdle: Sendable {
    struct Generation: Codable, Equatable, Sendable {
        let pid: Int32
        let seconds: UInt64
        let microseconds: UInt64

        init(_ instance: ManagedDevices.AndroidInstance) {
            pid = instance.pid
            seconds = instance.startSeconds
            microseconds = instance.startMicroseconds
        }
    }

    struct LeaseTime: Codable, Equatable, Sendable {
        let date: Date
        let uptime: TimeInterval
    }

    // Leave time for a person or script to issue the next command while the guest keeps running.
    static let defaultGrace: TimeInterval = 60
    static let grace: TimeInterval = {
        if let value = ProcessInfo.processInfo.environment["DEVICES_TEST_ANDROID_IDLE_GRACE"],
           let seconds = Int(value), (1...10).contains(seconds) { return TimeInterval(seconds) }
        return defaultGrace
    }()

    static var uptime: TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
    static let notification = "local.devices.android-idle.changed"
    static let pausedState = "Paused"
    static let resumeHint = "Android emulator is paused. Run 'devices resume <device>' before using external adb."

    let serial: String
    let instance: ManagedDevices.AndroidInstance

    static var directory: URL { ManagedDevices.directory.appending(path: "AndroidIdle") }

    private func file(_ suffix: String) -> URL {
        Self.directory.appending(path: "\(serial)-\(instance.pid)-\(instance.startSeconds)-\(instance.startMicroseconds)" + suffix)
    }

    var useLock: URL { file(".use.lock") }
    private var marker: URL { file(".paused") }
    private var activity: URL { file(".activity") }
    var isPaused: Bool { FileManager.default.fileExists(atPath: marker.path) }

    static func signal() { notify_post(notification) }

    func lastActivity() throws -> TimeInterval {
        do {
            let contents = try String(contentsOf: activity, encoding: .utf8)
            guard let timestamp = TimeInterval(contents), timestamp.isFinite, timestamp >= 0 else {
                throw DeviceError("Cannot read the Android idle activity timestamp.")
            }
            return timestamp
        } catch CocoaError.fileReadNoSuchFile {
            return -.infinity
        }
    }

    fileprivate func recordActivity() throws {
        try withDeviceFileLock(at: file(".activity.lock")) {
            try String(Self.uptime).write(to: activity, atomically: true, encoding: .utf8)
        }
    }

    func acquire(wait: Bool, recordsActivity: Bool = true) throws -> AndroidUse? {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(useLock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var acquired = false
        defer { if !acquired { close(fd) } }
        while flock(fd, wait ? LOCK_SH : LOCK_SH | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            if !wait && errno == EWOULDBLOCK { return nil }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        if recordsActivity { try recordActivity() }
        acquired = true
        return AndroidUse(fd, activity: recordsActivity ? self : nil)
    }

    func pause() throws {
        let status = try console("status")
        guard status == "virtual device is running" || status == "virtual device is stopped" else {
            throw DeviceError("Cannot determine the Android emulator state.")
        }
        // Record the intent before sending pause so an interrupted watcher still fences guest probes.
        try Data().write(to: marker, options: .atomic)
        if status == "virtual device is running" {
            _ = try console("pause")
            guard try console("status") == "virtual device is stopped" else {
                throw DeviceError("The emulator did not confirm pause.")
            }
        }
    }

    func resume(force: Bool = false) throws {
        guard force || isPaused else { return }
        try withDeviceFileLock(at: file(".transition.lock")) {
            guard force || isPaused else { return }
            let status = try console("status")
            if status == "virtual device is stopped" {
                _ = try console("resume")
                guard try console("status") == "virtual device is running" else {
                    throw DeviceError("The emulator did not confirm resume.")
                }
            } else if status != "virtual device is running" {
                throw DeviceError("Cannot determine the Android emulator state.")
            }
            guard let adb = Devices.androidExecutable else { throw DeviceError("adb was not found.") }
            let deadline = ContinuousClock.now + .seconds(10)
            repeat {
                guard instance.ownsConsole(serial) else { throw DeviceError("The Android emulator changed while resuming.") }
                if let output = try? RustCore.call(.probe(executable: adb.path, arguments: [
                    "-s", serial, "shell", "getprop", "sys.boot_completed",
                ])), String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                    if isPaused { try FileManager.default.removeItem(at: marker) }
                    return
                }
                Thread.sleep(forTimeInterval: 0.25)
            } while ContinuousClock.now < deadline
            throw DeviceError("The Android guest did not respond after resume.")
        }
    }

    private func console(_ command: String) throws -> String {
        guard let adb = Devices.androidExecutable, instance.ownsConsole(serial) else {
            throw DeviceError("Cannot verify the Android emulator console.")
        }
        let data = try RustCore.call(.probe(executable: adb.path, arguments: ["-s", serial, "emu", "avd", command]))
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.last == "OK", instance.ownsConsole(serial) else {
            throw DeviceError("The Android console did not confirm \(command).")
        }
        return lines.dropLast().joined(separator: "\n")
    }
}

extension Devices {
    public static func beginAndroidUse(_ device: Device, sessionID: UUID? = nil, forceResume: Bool = false) throws -> AndroidUse? {
        guard device.platform == .android else { return nil }
        guard let instance = try ManagedDevices.connectedEmulators()[device.identifier], instance.avd == device.name else {
            throw DeviceError("The Android emulator is no longer running.")
        }
        let idle = AndroidIdle(serial: device.identifier, instance: instance)
        let use = try idle.acquire(wait: true)
        guard instance.ownsConsole(device.identifier) else { throw DeviceError("The Android emulator changed.") }
        if let sessionID {
            let session = try DeviceSessions.load(sessionID)
            guard session.closedAt == nil, session.members.contains(where: { $0.matches(device) }),
                  session.matchesAndroidGeneration(instance) else {
                throw DeviceError("The Android session is no longer assigned to this emulator.")
            }
        }
        try idle.resume(force: forceResume)
        return use
    }
}
