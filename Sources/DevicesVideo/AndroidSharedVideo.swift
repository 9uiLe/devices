import Accelerate
import AndroidVideo
import CoreGraphics
import Darwin
import Foundation

/// The emulator's -share-vid buffer contains one BGRA image in physical orientation.
package enum AndroidSharedVideo {
    struct Layout: Sendable {
        let width: Int
        let height: Int
        let rotation: Int

        static let headerSize = 24

        init?(buffer: UnsafeRawBufferPointer, display: AndroidFrames.Display, startedAt: UInt64) {
            guard buffer.count >= Self.headerSize, let rotation = display.rotation,
                  (0...3).contains(rotation) else { return nil }
            // Four little-endian UInt32 fields (width, height, fps, sequence), then Unix microseconds.
            let width = Int(buffer.loadUnaligned(as: UInt32.self))
            let height = Int(buffer.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let timestamp = buffer.loadUnaligned(fromByteOffset: 16, as: UInt64.self)
            guard timestamp >= startedAt, (1...8192).contains(width), (1...8192).contains(height),
                  width * height * 4 <= buffer.count - Self.headerSize else { return nil }
            let size = rotation.isMultiple(of: 2) ? CGSize(width: width, height: height)
                                                  : CGSize(width: height, height: width)
            guard size == display.size else { return nil }
            self.width = width
            self.height = height
            self.rotation = rotation
        }

        func image(_ buffer: UnsafeRawBufferPointer) -> CGImage? {
            let length = width * height * 4
            guard buffer.count >= Self.headerSize + length,
                  let source = buffer.baseAddress?.advanced(by: Self.headerSize) else { return nil }
            let rotated = !rotation.isMultiple(of: 2)
            let outputWidth = rotated ? height : width
            let outputHeight = rotated ? width : height
            guard let pixels = NSMutableData(length: length) else { return nil }
            if rotation == 0 {
                memcpy(pixels.mutableBytes, source, length)
            } else {
                var input = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source),
                                          height: vImagePixelCount(height), width: vImagePixelCount(width),
                                          rowBytes: width * 4)
                var output = vImage_Buffer(data: pixels.mutableBytes, height: vImagePixelCount(outputHeight),
                                           width: vImagePixelCount(outputWidth), rowBytes: outputWidth * 4)
                let result = vImageRotate90_ARGB8888(&input, &output, UInt8(rotation), [0, 0, 0, 255],
                                                     vImage_Flags(kvImageNoFlags))
                guard result == kvImageNoError else { return nil }
            }
            guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
            return CGImage(width: outputWidth, height: outputHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: outputWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    package static func frames(serial: String, display: AndroidFrames.Display, startedAt: UInt64) -> AsyncStream<CGImage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                guard serial.hasPrefix("emulator-"), let port = UInt16(serial.dropFirst("emulator-".count)) else { return }
                let fd = AndroidVideoOpen(port)
                guard fd >= 0 else { return }
                defer { close(fd) }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_uid == getuid(),
                      (Layout.headerSize...64 * 1024 * 1024).contains(Int(info.st_size)) else { return }
                let count = Int(info.st_size)
                guard let base = mmap(nil, count, PROT_READ, MAP_SHARED, fd, 0), base != MAP_FAILED else { return }
                defer { munmap(base, count) }
                let buffer = UnsafeRawBufferPointer(start: base, count: count)
                guard let layout = Layout(buffer: buffer, display: display, startedAt: startedAt) else { return }
                var previous: UInt32?
                while !Task.isCancelled {
                    let sequence = AndroidVideoSequence(base)
                    if sequence != previous {
                        guard let image = layout.image(buffer) else { return }
                        // Discard the copy if the emulator published another frame during the read.
                        if sequence == AndroidVideoSequence(base) {
                            if case .terminated = continuation.yield(image) { return }
                            previous = sequence
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(8))
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }
}
