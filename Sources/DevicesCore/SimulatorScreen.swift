import Foundation
import os

enum SimulatorScreen: Equatable {
    case awake, locked, lockedAndBlanked, unlockedButBlanked, transitioning

    private static let keys = ["lockstate", "lockcomplete", "hasBlankedScreen"].map { "com.apple.springboard." + $0 }

    static func parse(_ output: String) throws -> Self {
        var values = [String: Bool]()
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, keys.contains(String(fields[0])),
                  fields[1] == "0" || fields[1] == "1",
                  values.updateValue(fields[1] == "1", forKey: String(fields[0])) == nil else {
                throw DeviceError("Invalid simulator screen state.")
            }
        }
        guard let locked = values[keys[0]], let complete = values[keys[1]], let blanked = values[keys[2]] else {
            throw DeviceError("Incomplete simulator screen state.")
        }
        guard locked == complete else { return .transitioning }
        if locked { return blanked ? .lockedAndBlanked : .locked }
        return blanked ? .unlockedButBlanked : .awake
    }

    static func read(_ device: Device) throws -> Self {
        let arguments = ["simctl", "spawn", device.identifier, "notifyutil"] + keys.flatMap { ["-g", $0] }
        let data = try RustCore.call(.probe(executable: "/usr/bin/xcrun", arguments: arguments))
        return try parse(String(decoding: data, as: UTF8.self))
    }

    static func recover(_ device: Device) throws {
        let input = try LiveTouch(device: device)
        guard let size = input.simulatorPointSize else { throw DeviceError("Missing simulator screen size.") }
        // Normal unlock can briefly report a blank screen. Never toggle a healthy or deliberately locked device.
        guard try read(device) == .unlockedButBlanked else { throw DeviceError("The screen is not stalled after unlock.") }
        Thread.sleep(forTimeInterval: 1)
        guard try read(device) == .unlockedButBlanked else { throw DeviceError("The simulator screen state changed.") }
        func awaitState(_ target: Self, failure: String) throws {
            let deadline = ContinuousClock.now + .seconds(6)
            repeat {
                if try read(device) == target, input.canReuse { return }
                Thread.sleep(forTimeInterval: 0.2)
            } while ContinuousClock.now < deadline
            throw DeviceError(failure)
        }

        try input.pressLockButton()
        // On 24A434 a second press during the always-on transition can leave the backlight off.
        Thread.sleep(forTimeInterval: 2)
        try awaitState(.lockedAndBlanked, failure: "Could not confirm simulator screen lock.")
        try input.pressLockButton()
        Thread.sleep(forTimeInterval: 1)
        try awaitState(.locked, failure: "Could not confirm the wake transition.")

        let frames = OSAllocatedUnfairLock(initialState: 0)
        let capture = try SimulatorFrames.open(device) { _ in frames.withLock { $0 += 1 } }
        defer { capture.close() }
        let x = Int(size.width / 2)
        frames.withLock { $0 = 0 }
        try input.gesture(from: (x, Int(size.height) - 1), to: (x, Int(size.height * 0.24)), in: size)
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if try read(device) == .awake, frames.withLock({ $0 > 1 }) { return }
            Thread.sleep(forTimeInterval: 0.2)
        } while ContinuousClock.now < deadline
        throw DeviceError("Could not confirm unlock and display updates. Check the simulator lock screen.")
    }
}
