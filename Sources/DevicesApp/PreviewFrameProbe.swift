import Foundation

/// Counts new frames submitted to the native view when explicitly enabled for a measurement.
final class PreviewFrameProbe {
    private let deviceID: String
    private let canvas: String
    private var firstFrame: TimeInterval?
    private var previousFrame: TimeInterval?
    private var gaps: [Double] = []

    static func make(deviceID: String, isGroupTile: Bool) -> PreviewFrameProbe? {
        guard ProcessInfo.processInfo.environment["DEVICES_FRAME_PROBE"] == "1" else { return nil }
        return PreviewFrameProbe(deviceID: deviceID, canvas: isGroupTile ? "group" : "single")
    }

    private init(deviceID: String, canvas: String) {
        self.deviceID = deviceID
        self.canvas = canvas
    }

    func submit() {
        let now = ProcessInfo.processInfo.systemUptime
        defer { previousFrame = now }
        guard let start = firstFrame, let previousFrame else {
            firstFrame = now
            return
        }
        gaps.append((now - previousFrame) * 1_000)
        guard now - start >= 5 else { return }

        let sorted = gaps.sorted()
        let sample = Sample(
            device: deviceID, canvas: canvas, start: start, end: now,
            frames: gaps.count, fps: Double(gaps.count) / (now - start),
            p95GapMs: sorted[(sorted.count - 1) * 95 / 100]
        )
        if let data = try? JSONEncoder().encode(sample) {
            FileHandle.standardError.write(data + Data([0x0A]))
        }
        firstFrame = now
        gaps.removeAll(keepingCapacity: true)
    }

    private struct Sample: Encodable {
        let device: String
        let canvas: String
        let start: Double
        let end: Double
        let frames: Int
        let fps: Double
        let p95GapMs: Double
    }
}
