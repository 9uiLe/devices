import Foundation
import os

enum UnlockCycle: Equatable {
    case idle, locked, checking(UUID), recovering(UUID)

    static let key = "com.apple.springboard.lockstate"

    mutating func receive(_ line: String) -> UUID? {
        let fields = line.split(whereSeparator: \.isWhitespace)
        if case .recovering = self { return nil }
        guard fields.count == 5, fields[2] == Self.key else { return nil }
        if fields[3] == "1" { self = .locked }
        guard fields[3] == "0", self == .locked else { return nil }
        let id = UUID()
        self = .checking(id)
        return id
    }
}

/// One observer per active iOS preview. Ordinary touches never run a simulator probe.
public final class SimulatorUnlockGuard: Sendable {
    private let device: Device
    private let sessionID: UUID
    private let cycle = OSAllocatedUnfairLock(initialState: UnlockCycle.idle)

    public init?(device: Device, sessionID: UUID?) {
        guard let sessionID, device.platform == .simulator, device.isReady,
              Devices.simulatorRuntime(device) == SimulatorSlim.runtime else { return nil }
        self.device = device
        self.sessionID = sessionID
    }

    public var isLocked: Bool { cycle.withLock { $0 == .locked } }

    public func unlock(from start: CGPoint, to end: CGPoint, in size: CGSize) throws {
        try DeviceSessions.withSimulatorControl(sessionID) { current in
            guard current.id == device.id, isLocked else { return }
            let input = try LiveTouch(device: current)
            try SimulatorScreen.wakeForUnlock(current, input: input)
            try Task.checkCancellation()
            guard isLocked, input.canReuse else { return }
            try input.gesture(from: (Int(start.x), Int(start.y)), to: (Int(end.x), Int(end.y)), in: size, swipe: .unlock)
        }
    }

    public func watch(report: @escaping @MainActor @Sendable (String) -> Void) async {
        while !Task.isCancelled {
            do {
                try await listen(report: report)
            } catch is CancellationError { return }
            catch { /* The notification service may still be starting. */ }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func listen(report: @escaping @MainActor @Sendable (String) -> Void) async throws {
        try ManagedDevices.require(device)
        let process = Process()
        let output = Pipe()
        // Use Xcode 27's declared interpreter, as in the Rust simctl launcher.
        let script = URL(filePath: SimulatorFrames.developerDirectory).appending(path: "usr/bin/simctl")
        let bash = (try? Data(contentsOf: script, options: .alwaysMapped))?.starts(with: "#!/bin/bash\n".utf8) == true
        process.executableURL = URL(filePath: bash ? "/bin/bash" : "/usr/bin/xcrun")
        process.arguments = [bash ? script.path : "simctl", "spawn", device.identifier,
                             "notifyutil", "-v", "-w", UnlockCycle.key]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let reader = output.fileHandleForReading
        let (bytes, writer) = AsyncStream<UInt8>.makeStream()
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                writer.finish()
            }
            for byte in data { writer.yield(byte) }
        }
        defer {
            cycle.withLock { $0 = .idle }
            reader.readabilityHandler = nil
            writer.finish()
            if !Task.isCancelled, process.isRunning { process.terminate() }
        }
        try await withTaskCancellationHandler {
            let screen = try? SimulatorScreen.read(device)
            try Task.checkCancellation()
            if screen == .locked || screen == .lockedAndBlanked { cycle.withLock { $0 = .locked } }
            for try await line in bytes.lines {
                try Task.checkCancellation()
                if let id = cycle.withLock({ $0.receive(line) }) {
                    Task { await self.checkAfterUnlock(id, report: report) }
                }
            }
        } onCancel: {
            self.cycle.withLock { $0 = .idle }
            if process.isRunning { process.terminate() }
        }
    }

    private func checkAfterUnlock(_ id: UUID, report: @MainActor @Sendable (String) -> Void) async {
        // A normal unlock can briefly blank again while SpringBoard is animating.
        try? await Task.sleep(for: .seconds(2))
        guard cycle.withLock({ $0 == .checking(id) }) else { return }
        defer {
            cycle.withLock { if $0 == .checking(id) || $0 == .recovering(id) { $0 = .idle } }
        }
        guard (try? SimulatorScreen.read(device)) == .unlockedButBlanked else { return }
        let blankSince = ContinuousClock.now
        do {
            try DeviceSessions.withSimulatorControl(sessionID) { current in
                guard current.id == device.id else { return }
                _ = try DeviceSessions.recoverDisplay(on: current, blankSince: blankSince) {
                    // Recheck after the probes, just before sending HID. Ignore our own lock/unlock.
                    try cycle.withLock {
                        guard $0 == .checking(id) else { throw CancellationError() }
                        $0 = .recovering(id)
                    }
                }
            }
        } catch {
            if cycle.withLock({ $0 == .recovering(id) }) {
                await report("画面を自動復旧できませんでした。入力の診断で状態を確認してください。\n\(error.localizedDescription)")
            }
        }
    }
}
