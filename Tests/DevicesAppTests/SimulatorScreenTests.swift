import Testing
@testable import DevicesCore

struct SimulatorScreenTests {
    private func reading(_ locked: Int, _ complete: Int, _ blanked: Int) -> String {
        """
        com.apple.springboard.hasBlankedScreen \(blanked)
        com.apple.springboard.lockcomplete \(complete)
        com.apple.springboard.lockstate \(locked)
        """
    }

    @Test func onlyAnUnlockedBlankScreenIsRecoverable() throws {
        #expect(try SimulatorScreen.parse(reading(0, 0, 0)) == .awake)
        #expect(try SimulatorScreen.parse(reading(0, 0, 1)) == .unlockedButBlanked)
        #expect(try SimulatorScreen.parse(reading(1, 1, 0)) == .locked)
        #expect(try SimulatorScreen.parse(reading(1, 1, 1)) == .lockedAndBlanked)
        #expect(try SimulatorScreen.parse(reading(0, 1, 1)) == .transitioning)
        #expect(try SimulatorScreen.parse(reading(1, 0, 0)) == .transitioning)
    }

    @Test func missingDuplicateAndUnknownSignalsAreNotAnUnlock() {
        for output in ["", "com.apple.springboard.lockstate 0", reading(2, 0, 1),
                       reading(0, 0, 1) + "\ncom.apple.springboard.lockstate 0"] {
            #expect(throws: DeviceError.self) { try SimulatorScreen.parse(output) }
        }
    }
}
