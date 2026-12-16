import AVFoundation
import CoreImage
import DevicesCore
import Foundation
import IOSurface
import SimulatorDisplay
import os

private final class CanvasFrames: Sendable {
    private struct State {
        var latest: [CIImage?]
        var changed = false
        var failure: String?
    }
    private let state: OSAllocatedUnfairLock<State>
    private let pool = OSAllocatedUnfairLock(uncheckedState: SimulatorFramePool?.none)

    init(count: Int) {
        state = OSAllocatedUnfairLock(uncheckedState: State(latest: Array(repeating: nil, count: count)))
    }

    func offer(_ image: CIImage, at index: Int) {
        state.withLockUnchecked {
            $0.latest[index] = image
            $0.changed = true
        }
    }

    func offer(_ surface: IOSurfaceRef, at index: Int) {
        let image = pool.withLockUnchecked { pool -> CIImage? in
            let width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
            if pool?.width != width || pool?.height != height {
                pool = SimulatorFramePool(width: width, height: height)
            }
            guard let buffer = pool?.snapshot(surface)?.imageBuffer else { return nil }
            return CIImage(cvPixelBuffer: buffer)
        }
        if let image { offer(image, at: index) }
    }

    func next() throws -> [CIImage]? {
        try state.withLockUnchecked { state in
            if let failure = state.failure { throw RecordingError(failure) }
            guard state.changed, !state.latest.contains(where: { $0 == nil }) else { return nil }
            state.changed = false
            return state.latest.compactMap { $0 }
        }
    }

    func retry() { state.withLockUnchecked { $0.changed = true } }

    func android(_ device: Device, at index: Int) async {
        do {
            guard let adb = Devices.androidExecutable else { throw RecordingError("ADB is unavailable.") }
            let serial = device.identifier
            let start = try Devices.androidStartMicros(device)
            let display = try AndroidFrames.display(serial: serial, executable: adb)
            for await image in AndroidScreenStream.frames(serial: serial, display: display, startedAt: start) {
                offer(CIImage(cgImage: image), at: index)
            }
            try Task.checkCancellation()
            for await image in AndroidSharedVideo.frames(serial: serial, display: display, startedAt: start) {
                offer(CIImage(cgImage: image), at: index)
            }
            while !Task.isCancelled {
                guard try Devices.androidStartMicros(device) == start else {
                    throw RecordingError("Android emulator changed during recording.")
                }
                let stream = try AndroidFrames.open(serial: serial, executable: adb, displaySize: display.size)
                for try await image in stream { offer(CIImage(cgImage: image), at: index) }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            if !Task.isCancelled { state.withLockUnchecked { $0.failure = error.localizedDescription } }
        }
    }
}

package enum CanvasRecording {
    package static func record(session: DeviceSession, to file: URL, cancelled: () -> Bool,
                               run: () throws -> Int32) throws -> Int32 {
        guard file.pathExtension.lowercased() == "mp4", !FileManager.default.fileExists(atPath: file.path) else {
            throw RecordingError("Choose a new .mp4 file for the canvas recording.")
        }
        let members: [GroupMember]
        switch session.assignment {
        case .pair(let ios, let android): members = [ios, android]
        case .iOS(let member), .android(let member): members = [member]
        case nil: throw RecordingError("Invalid session assignment.")
        }
        let inventory = Devices.inventory()
        let frames = CanvasFrames(count: members.count)
        var capture: SimulatorDisplayCapture?
        var worker: Task<Void, Never>?
        defer {
            capture?.close()
            worker?.cancel()
        }
        for (index, member) in members.enumerated() {
            guard let device = inventory.devices.first(where: member.matches), device.isReady else {
                throw RecordingError("Device unavailable for recording: \(member.name).")
            }
            switch device.platform {
            case .simulator:
                capture = try SimulatorFrames.open(device) { frames.offer($0, at: index) }
            case .android:
                worker = Task.detached { await frames.android(device, at: index) }
            }
        }
        let temporary = file.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let labels = members.map { ($0.platform == .simulator ? "iOS" : "Android") + "   " + $0.name }
        let movie = try CanvasMovie(url: temporary, session: session.name, labels: labels)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while true {
            if cancelled() { throw CancellationError() }
            if let images = try frames.next() {
                if try movie.append(images, at: 0) { break }
                frames.retry()
            }
            guard clock.now < deadline else { throw RecordingError("Timed out waiting for every device's first frame.") }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let recorder = Sampler(movie: movie, frames: frames)
        let result = Result { try run() }
        do {
            try recorder.finish()
            try FileManager.default.moveItem(at: temporary, to: file)
        } catch {
            if case .success(0) = result { throw error }
            FileHandle.standardError.write(Data("Canvas recording failed: \(error.localizedDescription)\n".utf8))
        }
        return try result.get()
    }
}

// The timer and final flush share this queue. Unchanged frames keep their duration in the movie.
private final class Sampler: @unchecked Sendable {
    let queue = DispatchQueue(label: "devices.canvas.video")
    let timer: DispatchSourceTimer
    let movie: CanvasMovie
    let frames: CanvasFrames
    let origin = ProcessInfo.processInfo.systemUptime
    var failure: Error?

    init(movie: CanvasMovie, frames: CanvasFrames) {
        self.movie = movie
        self.frames = frames
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }

    private var elapsed: Double { ProcessInfo.processInfo.systemUptime - origin }

    private func sample() {
        guard failure == nil else { return }
        do {
            if let images = try frames.next(), try !movie.append(images, at: elapsed) { frames.retry() }
        } catch { failure = error }
    }

    func finish() throws {
        timer.cancel()
        try queue.sync {
            sample()
            try movie.finish(at: elapsed)
            if let failure { throw failure }
        }
    }
}
