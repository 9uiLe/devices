import Foundation
import Testing
@testable import DevicesCore

struct SimulatorAutomationTests {
    @Test func timeoutRetiresMailboxAndRemovesRequest() throws {
        try withMailbox { mailbox in
            try mailbox.launch("/bin/sh", arguments: [
                "-c", #"touch "$1/ready"; exec /bin/sleep 90"#, "stalled-runner", mailbox.directory.path
            ])
            try mailbox.waitUntilReady(timeout: 2)
            #expect(mailbox.isReady)

            #expect(throws: DeviceError.self) {
                _ = try mailbox.send(Data("private input".utf8), timeout: 0.02)
            }

            #expect(!mailbox.isReady)
            #expect(FileManager.default.fileExists(atPath: mailbox.directory.appending(path: "stop").path))
            let requests = mailbox.directory.appending(path: "requests")
            if FileManager.default.fileExists(atPath: requests.path) {
                #expect(try FileManager.default.contentsOfDirectory(atPath: requests.path).isEmpty)
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !mailbox.hasEnded, ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.025)
            }
            #expect(mailbox.hasEnded)
            #expect(!FileManager.default.fileExists(atPath: requests.path))
        }
    }

    @Test func replacementOnlyAcceptsItsOwnResponse() throws {
        try withMailbox { expired in
            try withMailbox { replacement in
                #expect(throws: DeviceError.self) {
                    _ = try expired.send(Data("old".utf8), timeout: 0.02)
                }
                let oldID = try String(contentsOf: expired.directory.appending(path: "next"), encoding: .utf8)
                let stale = replacement.directory.appending(path: "requests/\(oldID)")
                try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
                try Data(#"{"value":"stale"}"#.utf8).write(to: stale.appending(path: "response.json"))
                let directory = replacement.directory
                DispatchQueue.global().async {
                    let next = directory.appending(path: "next")
                    let deadline = ProcessInfo.processInfo.systemUptime + 2
                    while ProcessInfo.processInfo.systemUptime < deadline {
                        if let id = try? String(contentsOf: next, encoding: .utf8) {
                            let response = directory.appending(path: "requests/\(id)/response.json")
                            try? Data(#"{"value":"current"}"#.utf8).write(to: response, options: .atomic)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                }
                let response = try replacement.send(Data("new".utf8), timeout: 2)
                #expect(response["value"] as? String == "current")
            }
        }
    }

    private func withMailbox(_ body: (SimulatorAutomation.Mailbox) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(.init(directory: directory))
    }
}
