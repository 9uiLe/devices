import Foundation
import os

enum DeviceBatch {
    typealias Operation = @Sendable () throws -> Void

    private final class WeakLock {
        weak var lock: NSLock?

        init(_ lock: NSLock) {
            self.lock = lock
        }
    }

    private static let locks = OSAllocatedUnfairLock(uncheckedState: [Device.ID: WeakLock]())

    private static func lock(for id: Device.ID) -> NSLock {
        locks.withLockUnchecked { locks in
            if let lock = locks[id]?.lock { return lock }
            locks = locks.filter { $0.value.lock != nil }
            let lock = NSLock()
            locks[id] = WeakLock(lock)
            return lock
        }
    }

    static func execute(
        _ members: [GroupMember], prepare: (GroupMember) throws -> Operation
    ) throws -> [OperationReceipt] {
        guard !members.isEmpty else { throw DeviceError("Select at least one device.") }
        let ids = Set(members.map(\.id))
        guard ids.count == members.count, !ids.contains("") else {
            throw DeviceError("Device identities in a group must be non-empty and unique.")
        }

        let jobs = members.map { member in Result { try prepare(member) } }
        let origin = DispatchTime.now().uptimeNanoseconds
        let receipts = OSAllocatedUnfairLock(initialState: [Int: OperationReceipt]())
        @Sendable func executeJob(_ index: Int) {
            let member = members[index]
            let receipt: OperationReceipt
            switch jobs[index] {
            case .success(let operation):
                receipt = lock(for: member.id).withLock {
                    let started = elapsedMilliseconds(since: origin)
                    let outcome: OperationReceipt.Outcome
                    do {
                        try operation()
                        outcome = .completed
                    } catch {
                        outcome = .failed(reason: error.localizedDescription)
                    }
                    return OperationReceipt(member: member, outcome: outcome, startedAfterMs: started,
                                            finishedAfterMs: elapsedMilliseconds(since: origin))
                }
            case .failure(let error):
                receipt = OperationReceipt(member: member, outcome: .unavailable(reason: error.localizedDescription),
                                           startedAfterMs: nil, finishedAfterMs: nil)
            }
            receipts.withLock { $0[index] = receipt }
        }
        // A blocking device must not occupy the only worker available to concurrentPerform.
        let pending = DispatchGroup()
        for index in members.indices.dropFirst() {
            pending.enter()
            Thread.detachNewThread {
                defer { pending.leave() }
                executeJob(index)
            }
        }
        executeJob(0)
        pending.wait()
        return receipts.withLock { receipts in members.indices.map { receipts[$0]! } }
    }

    private static func elapsedMilliseconds(since origin: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - origin) / 1_000_000
    }
}
