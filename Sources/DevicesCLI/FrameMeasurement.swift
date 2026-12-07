import DevicesCore
import Foundation
import IOSurface
import os

struct FrameMeasurement: Encodable {
    let seconds: Double
    let frames: Int
    let fps: Double
    let medianIntervalMS: Double
    let p95IntervalMS: Double
    let maximumIntervalMS: Double
    let width: Int
    let height: Int

    static func capture(_ device: Device, seconds: Int) throws -> Self {
        guard (1...60).contains(seconds) else {
            throw CLIError(message: "Choose a measurement length from 1 to 60 seconds.")
        }
        let observations = OSAllocatedUnfairLock(initialState: Observations())
        let session = try SimulatorFrames.open(device) { surface in
            let time = ProcessInfo.processInfo.systemUptime
            let width = IOSurfaceGetWidth(surface)
            let height = IOSurfaceGetHeight(surface)
            observations.withLock { values in
                guard time >= values.start, time < values.end else { return }
                values.times.append(time)
                if values.width == 0 {
                    values.width = width
                    values.height = height
                }
            }
        }
        defer { session.close() }
        Thread.sleep(forTimeInterval: 1)
        let start = ProcessInfo.processInfo.systemUptime
        observations.withLock { values in
            values.start = start
            values.end = start + Double(seconds)
        }
        Thread.sleep(forTimeInterval: Double(seconds))
        return try observations.withLock { values in
            guard values.times.count >= 2 else {
                throw CLIError(message: "Fewer than two frames arrived. Keep the simulator screen animating during measurement.")
            }
            let intervals = zip(values.times.dropFirst(), values.times)
                .map { ($0 - $1) * 1_000 }
                .sorted()
            return Self(
                seconds: Double(seconds),
                frames: values.times.count,
                fps: Double(values.times.count) / Double(seconds),
                medianIntervalMS: intervals[intervals.count / 2],
                p95IntervalMS: intervals[(intervals.count - 1) * 95 / 100],
                maximumIntervalMS: intervals[intervals.count - 1],
                width: values.width,
                height: values.height
            )
        }
    }

    private struct Observations {
        var start = Double.infinity
        var end = Double.infinity
        var times: [Double] = []
        var width = 0
        var height = 0
    }
}
