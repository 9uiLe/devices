import CoreGraphics
import Foundation

@main
struct AndroidFrameBenchmark {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, FileManager.default.isExecutableFile(atPath: arguments[1]) else {
            throw MeasurementError("Usage: android-frame-benchmark </absolute/path/to/adb> <emulator-id>")
        }
        let adb = URL(filePath: arguments[1])
        let serial = arguments[2]
        let display = try AndroidFrames.display(serial: serial, executable: adb)
        for run in 1...5 {
            for limit in [640, AndroidFrames.singleLongEdge, nil] {
                try await Task.sleep(for: .milliseconds(500))
                let frames = try AndroidFrames.open(
                    serial: serial, executable: adb, displaySize: display.size, maximumLongEdge: limit
                )
                let sample = try await count(frames)
                print("run=\(run) adb=\(limit.map(String.init) ?? "native") \(sample)")
            }
            try await Task.sleep(for: .milliseconds(500))
            let shared = AndroidSharedVideo.frames(serial: serial, display: display, startedAt: 0)
            print("run=\(run) shared \(try await count(shared))")
        }
    }

    private static func count<Frames: AsyncSequence & Sendable>(_ frames: Frames) async throws -> String
        where Frames.Element == CGImage {
        try await withThrowingTaskGroup(of: String.self) { tasks in
            tasks.addTask { try await measure(frames) }
            tasks.addTask {
                try await Task.sleep(for: .seconds(15))
                throw MeasurementError("Timed out waiting for moving frames.")
            }
            defer { tasks.cancelAll() }
            guard let first = try await tasks.next() else { throw CancellationError() }
            return first
        }
    }

    private static func measure<Frames: AsyncSequence>(_ frames: Frames) async throws -> String
        where Frames.Element == CGImage {
        let clock = ContinuousClock()
        var start: ContinuousClock.Instant?
        var received = 0
        var changed = 0
        var previousRow: Data?

        for try await frame in frames {
            let now = clock.now
            let origin = start ?? now
            start = origin
            guard let pixels = frame.dataProvider?.data else {
                throw MeasurementError("A frame had no pixels.")
            }
            let bytes = pixels as Data
            let rowStart = frame.height / 2 * frame.bytesPerRow
            let row = bytes[rowStart..<(rowStart + frame.bytesPerRow)]
            if let previousRow, row != previousRow { changed += 1 }
            previousRow = Data(row)
            received += 1
            let elapsed = now - origin
            if elapsed >= .seconds(5) {
                guard changed > 0 else { throw MeasurementError("No animation crossed the middle row.") }
                return "pixels=\(frame.width)x\(frame.height) frames=\(received) changes=\(changed) duration=\(elapsed)"
            }
        }
        throw MeasurementError("The stream ended before the measurement finished.")
    }

    private struct MeasurementError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
