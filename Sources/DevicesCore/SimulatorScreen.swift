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

    static func wakeForUnlock(_ device: Device, input: LiveTouch) throws {
        try wakeForUnlock(read: { try read(device) }, canReuse: { input.canReuse }, pressHome: input.pressHomeButton)
    }

    static func wakeForUnlock(
        read: () throws -> Self, canReuse: () -> Bool, pressHome: () throws -> Void, timeout: Duration = .seconds(6)
    ) throws {
        func checkInput() throws {
            try Task.checkCancellation()
            guard canReuse() else { throw DeviceError("Simulator input connection changed.") }
        }
        func readLockedState() throws -> Self {
            try checkInput()
            let screen = try read()
            try checkInput()
            guard screen == .locked || screen == .lockedAndBlanked else {
                throw DeviceError("The simulator is no longer on the lock screen.")
            }
            return screen
        }

        guard try readLockedState() == .lockedAndBlanked else { return }
        try pressHome()
        let deadline = ContinuousClock.now + timeout
        var previouslyLit = false
        repeat {
            let lit = try readLockedState() == .locked
            if lit && previouslyLit { return }
            previouslyLit = lit
            guard ContinuousClock.now < deadline else { break }
            Thread.sleep(forTimeInterval: 0.2)
        } while ContinuousClock.now < deadline
        throw DeviceError("Could not confirm the wake transition.")
    }

    static func recover(_ device: Device, beforeLock: () throws -> Void = {}) throws {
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

        try beforeLock()
        try input.pressLockButton()
        // Let the always-on transition settle before waking the lock screen.
        Thread.sleep(forTimeInterval: 2)
        try awaitState(.lockedAndBlanked, failure: "Could not confirm simulator screen lock.")
        try wakeForUnlock(device, input: input)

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
