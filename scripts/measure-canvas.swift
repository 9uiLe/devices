// Decode the red → green → blue fixture. Timestamps belong to the composed preview, in presentation order.
import AVFoundation
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3, let rounds = Int(CommandLine.arguments[2]), rounds > 0 else {
    fail("Usage: swift scripts/measure-canvas.swift <canvas.mp4> <expected-rounds>")
}
let asset = AVURLAsset(url: URL(filePath: CommandLine.arguments[1]))
guard let track = try await asset.loadTracks(withMediaType: .video).first else { fail("No video track.") }
let reader = try AVAssetReader(asset: asset)
let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
])
output.alwaysCopiesSampleData = false
reader.add(output)
guard reader.startReading() else { fail("Cannot decode the recording.") }

func color(_ frame: CVPixelBuffer, tile: Int) -> Int? {
    guard let bytes = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let width = CVPixelBufferGetWidth(frame)
    let height = CVPixelBufferGetHeight(frame)
    var votes = [0, 0, 0]
    for y in [32, 40, 68, 76] {
        for x in [20, 25, 30] {
            let offset = height * y / 100 * CVPixelBufferGetBytesPerRow(frame) + width * (x + tile * 50) / 100 * 4
            let rgb = [bytes[offset + 2], bytes[offset + 1], bytes[offset]]
            for index in 0..<3 where rgb[index] > 170 && rgb[(index + 1) % 3] < 110 && rgb[(index + 2) % 3] < 110 {
                votes[index] += 1
            }
        }
    }
    return votes.firstIndex { $0 >= 10 }
}

var times = [[Double](), [Double]()]
var frames = 0
while let sample = output.copyNextSampleBuffer(), let frame = sample.imageBuffer {
    guard CVPixelBufferGetWidth(frame) == 1120 else { fail("Expected a two-device canvas.") }
    guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { fail("Unreadable frame.") }
    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
    frames += 1
    for tile in 0..<2 where color(frame, tile: tile) == times[tile].count % 3 {
        times[tile].append(sample.presentationTimeStamp.seconds * 1000)
    }
}
guard reader.status == .completed else { fail(reader.error?.localizedDescription ?? "Incomplete video.") }
guard times.allSatisfy({ $0.count == rounds * 3 }) else {
    fail("Expected \(rounds) complete RGB cycles on each tile, observed these transitions in ms: \(times)")
}
print("round,step,ios_ms,android_ms,abs_delta_ms")
for index in times[0].indices where index % 3 != 0 {
    let ios = times[0][index], android = times[1][index]
    let step = index % 3 == 1 ? "Done" : "Finish"
    print("\(index / 3 + 1),\(step)," + String(format: "%.2f,%.2f,%.2f", ios, android, abs(ios - android)))
}
