import Foundation
import Testing
@testable import DevicesCore

struct SimulatorAppRemovalTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func writeOperation(_ name: String) throws -> URL {
        let folder = directory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "1.plist")
        let objects: [Any] = ["$null", ["$classname": name]]
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["$archiver": "NSKeyedArchiver", "$objects": objects], format: .binary, options: 0
        )
        try data.write(to: file)
        return file
    }

    @Test func onlyUnregisterOperationsDelayShutdown() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!SimulatorAppRemoval.isPending(in: directory))
        let install = try writeOperation("MILaunchServicesRegisterOperation")
        try Data("invalid".utf8).write(to: directory.appending(path: "invalid.plist"))
        #expect(!SimulatorAppRemoval.isPending(in: directory))

        let removal = try writeOperation("MILaunchServicesUnregisterOperation")
        #expect(SimulatorAppRemoval.isPending(in: directory))
        let start = ContinuousClock.now
        var now = start
        SimulatorAppRemoval.wait(in: directory, now: { now }) { interval in
            now += .seconds(interval)
            if now - start >= .milliseconds(100) {
                do { try FileManager.default.removeItem(at: removal) }
                catch { Issue.record(error) }
            }
        }
        #expect(now - start == .milliseconds(100))
        #expect(!SimulatorAppRemoval.isPending(in: directory))
        #expect(FileManager.default.fileExists(atPath: install.path))
    }

    @Test func stuckRemovalTimesOutWithoutModifyingTheQueue() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let removal = try writeOperation("MILaunchServicesUnregisterOperation")
        let original = try Data(contentsOf: removal)
        let start = ContinuousClock.now
        var now = start
        SimulatorAppRemoval.wait(in: directory, now: { now }) { interval in
            now += .seconds(interval)
        }
        #expect(now - start == .seconds(10))
        #expect(try Data(contentsOf: removal) == original)
    }
}
