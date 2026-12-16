import Foundation
import Testing
@testable import DevicesCore

struct DeviceBatchTests {
    @Test func keepsReceiptOrderWhenDevicesRunConcurrently() throws {
        let simulator = GroupMember(id: "simulator:one", name: "iPhone")
        let android = GroupMember(id: "android:one", name: "Pixel")
        let offline = GroupMember(id: "simulator:offline", name: "Offline")
        let simulatorStarted = DispatchSemaphore(value: 0)
        let androidStarted = DispatchSemaphore(value: 0)

        let receipts = try DeviceBatch.execute([simulator, offline, android]) { member in
            switch member {
            case simulator:
                return {
                    simulatorStarted.signal()
                    guard androidStarted.wait(timeout: .now() + 2) == .success else {
                        throw DeviceError("Android operation did not start concurrently.")
                    }
                }
            case android:
                return {
                    androidStarted.signal()
                    guard simulatorStarted.wait(timeout: .now() + 2) == .success else {
                        throw DeviceError("Simulator operation did not start concurrently.")
                    }
                }
            default:
                throw DeviceError("Device is not in the inventory.")
            }
        }

        #expect(receipts.map(\.member) == [simulator, offline, android])
        try expectCompleted(receipts[0])
        if case .unavailable(let reason) = receipts[1].outcome {
            #expect(reason == "Device is not in the inventory.")
        } else {
            Issue.record("Expected an unavailable receipt for the offline device.")
        }
        #expect(receipts[1].startedAfterMs == nil)
        #expect(receipts[1].finishedAfterMs == nil)
        try expectCompleted(receipts[2])
    }

    @Test func returnsTimedFailureAndAllowsSameDeviceToRetry() throws {
        let member = GroupMember(id: "simulator:retry", name: "iPhone")
        let failure = try #require(DeviceBatch.execute([member]) { _ in
            { throw DeviceError("Simulator input timed out.") }
        }.first)
        if case .failed(let reason) = failure.outcome {
            #expect(reason == "Simulator input timed out.")
        } else {
            Issue.record("Expected a failed receipt for the simulator.")
        }
        try expectTimestamps(failure)
        let retry = try #require(DeviceBatch.execute([member]) { _ in {} }.first)
        try expectCompleted(retry)
    }

    @Test func rejectsMissingAndDuplicateGroupMembers() {
        let inventory = Inventory(devices: [], issues: [])
        let member = GroupMember(id: "simulator:duplicate", name: "iPhone")
        #expect(throws: DeviceError.self) { try Devices.execute(.home, members: [], inventory: inventory) }
        #expect(throws: DeviceError.self) { try Devices.execute(.home, members: [member, member], inventory: inventory) }
    }

    private func expectCompleted(_ receipt: OperationReceipt) throws {
        guard case .completed = receipt.outcome else {
            Issue.record("Expected completed operation, got \(receipt.outcome).")
            return
        }
        try expectTimestamps(receipt)
    }

    private func expectTimestamps(_ receipt: OperationReceipt) throws {
        let started = try #require(receipt.startedAfterMs)
        let finished = try #require(receipt.finishedAfterMs)
        #expect(started >= 0 && finished >= started)
    }
}
