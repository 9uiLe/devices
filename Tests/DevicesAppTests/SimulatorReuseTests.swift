import Foundation
import Testing
@testable import DevicesCore

struct SimulatorReuseTests {
    private func simulator(_ state: String) -> Device {
        Device(identifier: UUID().uuidString, name: "Test", platform: .simulator,
               state: state, isReady: state == "Booted")
    }

    @Test func prefersAnUnassignedRunningSimulator() throws {
        let stopped = simulator("Shutdown")
        let starting = simulator("Booting")
        let running = simulator("Booted")
        let inventory = Inventory(devices: [stopped, starting, running], issues: [])
        #expect(try DeviceSessions.reusableSimulator(in: inventory, excluding: []) == running)
        #expect(try DeviceSessions.reusableSimulator(in: inventory, excluding: [running.id]) == starting)
        #expect(try DeviceSessions.reusableSimulator(in: inventory, excluding: [starting.id, running.id]) == stopped)
    }

    @Test func refusesClaimedOrUnavailableDevices() {
        let assigned = simulator("Booted")
        let android = Device(identifier: "emulator-5554", name: "Android", platform: .android,
                             state: "device", isReady: true)
        let inventory = Inventory(devices: [android, simulator("Shutting Down"), assigned], issues: [])
        #expect(throws: DeviceError.self) {
            try DeviceSessions.reusableSimulator(in: inventory, excluding: [assigned.id])
        }
    }

    @Test func prebootReservesOnlyTheRequestedUnownedStoppedSimulator() throws {
        let running = simulator("Booted")
        let starting = simulator("Booting")
        let claimed = simulator("Shutdown")
        let free = simulator("Shutdown")
        let other = simulator("Shutdown")
        let android = Device(identifier: "emulator-5554", name: "AVD", platform: .android,
                             state: "Shutdown", isReady: false)
        let inventory = Inventory(devices: [android, running, starting, claimed, free, other], issues: [])
        func reserve(_ id: String) throws -> Device {
            try DeviceSessions.prebootTarget(in: inventory, target: id, excluding: [claimed.id])
        }
        #expect(try reserve("simulator:auto") == free)
        #expect(try reserve(other.id) == other)
        for device in [android, running, starting, claimed, simulator("Shutdown")] {
            #expect(throws: DeviceError.self) { try reserve(device.id) }
        }
        #expect(throws: DeviceError.self) {
            try DeviceSessions.prebootTarget(in: inventory, target: "simulator:auto",
                                             excluding: [claimed.id, free.id, other.id])
        }
    }

    @Test func aReusedPIDDoesNotAuthorizeShutdown() {
        let simulator = simulator("Booted")
        let stale = SimulatorBoot(identifier: simulator.identifier, pid: getpid(), started: 0)
        #expect(!stale.matches(simulator))
    }
}
