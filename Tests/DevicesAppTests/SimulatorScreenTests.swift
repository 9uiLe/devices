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

    @Test func homeOnlyWakesAConfirmedBlankLockScreen() throws {
        for initial in [SimulatorScreen.locked, .lockedAndBlanked] {
            var homePresses = 0
            try SimulatorScreen.wakeForUnlock(
                read: { homePresses == 0 ? initial : .locked },
                canReuse: { true },
                pressHome: { homePresses += 1 }
            )
            #expect(homePresses == (initial == .lockedAndBlanked ? 1 : 0))
        }
    }

    @Test func aNewBlankRestartsWakeConfirmation() {
        var wake = SimulatorScreen.WakeConfirmation()
        let start = ContinuousClock.now
        let observations = [(true, 0), (false, 150), (true, 250), (true, 449), (true, 450)]
        let confirmed = observations.map { lit, elapsed in
            wake.confirmed(lit: lit, at: start + .milliseconds(elapsed))
        }
        #expect(confirmed == [false, false, false, false, true])
    }

    @Test func automaticRecoveryCountsProbeTimeButManualRecoveryWaitsInFull() {
        let now = ContinuousClock.now
        #expect(SimulatorScreen.remainingBlankWait(since: nil, now: now) == .seconds(1))
        #expect(SimulatorScreen.remainingBlankWait(since: now - .milliseconds(650), now: now) == .milliseconds(350))
        #expect(SimulatorScreen.remainingBlankWait(since: now - .seconds(2), now: now) == .zero)
    }

    @Test func wakeRejectsUnconfirmedLockState() {
        for screen in [SimulatorScreen.awake, .unlockedButBlanked, .transitioning] {
            #expect(throws: DeviceError.self) {
                try SimulatorScreen.wakeForUnlock(
                    read: { screen },
                    canReuse: { true },
                    pressHome: { Issue.record("Home must only be sent to a blank lock screen.") }
                )
            }
        }
    }

    @Test func wakeRequiresConfirmedDisplayOnBeforeReturning() {
        var homePresses = 0
        #expect(throws: DeviceError.self) {
            try SimulatorScreen.wakeForUnlock(
                read: { homePresses == 0 ? .lockedAndBlanked : .locked },
                canReuse: { true },
                pressHome: { homePresses += 1 },
                timeout: .zero
            )
        }
        #expect(homePresses == 1)
    }

    @Test func wakeRejectsAConnectionThatChangedDuringTheStateProbe() {
        var current = true
        #expect(throws: DeviceError.self) {
            try SimulatorScreen.wakeForUnlock(
                read: {
                    current = false
                    return .lockedAndBlanked
                },
                canReuse: { current },
                pressHome: { Issue.record("Home must not be sent after the input connection changes.") }
            )
        }
    }

    @Test func wakeRejectsCancellationDuringTheStateProbe() async {
        _ = await Task {
            #expect(throws: CancellationError.self) {
                try SimulatorScreen.wakeForUnlock(
                    read: {
                        withUnsafeCurrentTask { $0?.cancel() }
                        return .lockedAndBlanked
                    },
                    canReuse: { true },
                    pressHome: { Issue.record("Home must not be sent after cancellation.") }
                )
            }
        }.value
    }
}
