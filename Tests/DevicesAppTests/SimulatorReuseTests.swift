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
}
