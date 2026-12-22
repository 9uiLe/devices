import Foundation
import os

/// Non-mutating readiness checks. Only a test assertion can confirm the app handled a gesture.
public struct InputDiagnostics: Encodable, Sendable {
    public let deviceID: String
    public let route: String
    public let ready: Bool
    public let checks: [String: Bool]
    public let error: String?
    public let developerDirectory: String?
    public let runtime: String?
    public let deliveryVerified = false

    public var canRecoverDisplay: Bool {
        error == nil && checks["booted"] == true && checks["screenAwake"] == false && checks["unlocked"] == true
            && checks["SpringBoard"] == true && checks["backboardd"] == true && checks["hidConnected"] == true
    }

    public var summary: String {
        let failures = checks.filter { !$0.value }.keys.sorted().joined(separator: ", ")
        if canRecoverDisplay {
            return "ロック解除後も画面が消灯しています。画面の復旧では、一度ロックして再点灯し、上にスワイプします。"
        }
        let status = ready ? "入力経路を確認しました。アプリへの到達は未確認です。"
            : error ?? "入力の準備ができていません。\(failures)"
        return [route, status, runtime, developerDirectory].compactMap { $0 }.joined(separator: "\n")
    }

    static func simulatorServices(_ output: String) -> [String: Bool] {
        let running = Set(output.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = Int(fields[0]), pid > 0 else { return nil }
            return String(fields[2])
        })
        return ["SpringBoard": running.contains("com.apple.SpringBoard"),
                "backboardd": running.contains("com.apple.backboardd")]
    }

    enum SimulatorProbe: CaseIterable, Sendable {
        case services, screen, hid

        func run(on device: Device) throws -> [String: Bool] {
            switch self {
            case .services:
                let data = try RustCore.call(.probe(executable: "/usr/bin/xcrun", arguments: [
                    "simctl", "spawn", device.identifier, "launchctl", "list",
                ]))
                return InputDiagnostics.simulatorServices(String(decoding: data, as: UTF8.self))
            case .screen:
                let screen = try SimulatorScreen.read(device)
                return ["unlocked": screen == .awake || screen == .unlockedButBlanked,
                        "screenAwake": screen == .awake || screen == .locked]
            case .hid:
                _ = try LiveTouch(device: device)
                return ["hidConnected": true]
            }
        }
    }

    static func simulatorChecks(
        includeScreen: Bool, run: @Sendable (SimulatorProbe) throws -> [String: Bool]
    ) -> (checks: [String: Bool], error: String?) {
        let probes = SimulatorProbe.allCases.filter { includeScreen || $0 != .screen }
        let outcomes = OSAllocatedUnfairLock(initialState: [SimulatorProbe: Result<[String: Bool], any Error>]())
        DispatchQueue.concurrentPerform(iterations: probes.count) { index in
            let probe = probes[index]
            let outcome = Result { try run(probe) }
            outcomes.withLock { $0[probe] = outcome }
        }
        let completed = outcomes.withLock { $0 }
        var checks = ["hidConnected": false]
        var firstError: String?
        for probe in probes {
            switch completed[probe]! {
            case .success(let values):
                checks.merge(values) { _, new in new }
            case .failure(let error):
                if firstError == nil { firstError = error.localizedDescription }
            }
        }
        return (checks, firstError)
    }

    static func androidServices(_ output: String) -> [String: Bool] {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let focused = lines.firstIndex(of: "FocusedWindows:").map { index in
            lines.dropFirst(index + 1).prefix { $0.hasPrefix("displayId=") }.contains {
                $0.hasPrefix("displayId=0, name='") && !$0.contains("name=''")
            }
        } ?? false
        return ["bootCompleted": lines.first == "1", "dispatchEnabled": lines.contains("DispatchEnabled: true"),
                "dispatchUnfrozen": lines.contains("DispatchFrozen: false"), "focusedWindow": focused]
    }
}

extension Devices {
    static func simulatorRuntime(_ device: Device) -> String? {
        struct Metadata: Decodable { let runtime: String }
        guard let id = UUID(uuidString: device.identifier),
              let data = try? Data(contentsOf: SimulatorFrames.metadata(id)) else { return nil }
        return try? PropertyListDecoder().decode(Metadata.self, from: data).runtime
    }

    public static func diagnose(_ device: Device) -> InputDiagnostics {
        var checks = ["booted": device.isReady]
        let route = device.platform == .simulator ? "SimulatorKit HID" : "ADB InputDispatcher"
        var runtime: String?
        func result(_ error: String? = nil) -> InputDiagnostics {
            InputDiagnostics(deviceID: device.id, route: route,
                             ready: error == nil && checks.values.allSatisfy { $0 }, checks: checks, error: error,
                             developerDirectory: device.platform == .simulator ? SimulatorFrames.developerDirectory : nil,
                             runtime: runtime)
        }
        if device.state == AndroidIdle.pausedState { return result(AndroidIdle.resumeHint) }
        guard device.isReady else { return result("Device is not ready (\(device.state)).") }
        do {
            try ManagedDevices.require(device)
            switch device.platform {
            case .simulator:
                runtime = simulatorRuntime(device)
                let report = InputDiagnostics.simulatorChecks(includeScreen: runtime == SimulatorSlim.runtime) {
                    try $0.run(on: device)
                }
                checks.merge(report.checks) { _, new in new }
                return result(report.error)
            case .android:
                guard let instance = try ManagedDevices.connectedEmulators()[device.identifier] else {
                    throw DeviceError("The Android emulator is no longer running.")
                }
                let idle = AndroidIdle(serial: device.identifier, instance: instance)
                guard let read = try idle.acquire(wait: false, recordsActivity: false), !idle.isPaused else {
                    return result(AndroidIdle.resumeHint)
                }
                defer { withExtendedLifetime(read) {} }
                guard let adb = androidExecutable else { throw DeviceError("adb was not found.") }
                let data = try RustCore.call(.probe(executable: adb.path, arguments: [
                    "-s", device.identifier, "shell", "getprop sys.boot_completed; dumpsys input",
                ]))
                checks.merge(InputDiagnostics.androidServices(String(decoding: data, as: UTF8.self))) { _, new in new }
            }
            return result()
        } catch {
            return result(error.localizedDescription)
        }
    }
}
