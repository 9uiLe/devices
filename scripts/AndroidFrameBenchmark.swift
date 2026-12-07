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
        let dimensions = try AndroidFrames.displaySize(serial: serial, executable: adb)
        for run in 1...5 {
            for limit in [nil, 640] as [Int?] {
                let frames = try AndroidFrames.open(
                    serial: serial, executable: adb, displaySize: dimensions, maximumLongEdge: limit
                )
                let sample = try await count(frames)
                print("run=\(run) limit=\(limit.map(String.init) ?? "native") \(sample)")
            }
        }
    }

    private static func count(_ frames: AsyncThrowingStream<CGImage, any Error>) async throws -> String {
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
