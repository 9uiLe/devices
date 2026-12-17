import AndroidVideo
import CoreGraphics
import Darwin
import DevicesCore
import Foundation
import os

// The emulator_controller.proto streamScreenshot RPC sends Image metadata over
// HTTP/2 and writes RGBA pixels to a client-owned mapping.
package enum AndroidScreenStream {
    package static func frames(serial: String, display: AndroidFrames.Display, startedAt: UInt64) -> AsyncStream<CGImage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let stopped = OSAllocatedUnfairLock(initialState: false)
            continuation.onTermination = { _ in stopped.withLock { $0 = true } }
            DispatchQueue.global(qos: .userInitiated).async {
                defer { continuation.finish() }
                guard display.rotation == 0,
                      let endpoint = AndroidVideoEndpoint(serial: serial, startedAt: startedAt),
                      let stream = Receiver(endpoint, display.size, continuation, stopped) else { return }
                stream.run()
            }
        }
    }

    private final class Receiver {
        let endpoint: AndroidVideoEndpoint
        let size: CGSize
        let continuation: AsyncStream<CGImage>.Continuation
        let stopped: OSAllocatedUnfairLock<Bool>
        let file: URL
        let pixels: UnsafeMutableRawPointer
        let count: Int
        var decoder = Notifications()
        var firstFrameDeadline: ContinuousClock.Instant? = .now + .seconds(2)

        init?(_ endpoint: AndroidVideoEndpoint, _ size: CGSize, _ continuation: AsyncStream<CGImage>.Continuation,
              _ stopped: OSAllocatedUnfairLock<Bool>) {
            guard (1...8192).contains(size.width), (1...8192).contains(size.height) else { return nil }
            let length = Int(size.width) * Int(size.height) * 4
            guard length <= 64 * 1024 * 1024 else { return nil }
            let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appending(path: "devices-\(UUID().uuidString).rgba")
            let fd = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            guard ftruncate(fd, off_t(length)) == 0,
                  let pixels = mmap(nil, length, PROT_READ, MAP_SHARED, fd, 0), pixels != MAP_FAILED else {
                unlink(file.path)
                return nil
            }
            self.endpoint = endpoint
            self.size = size
            self.continuation = continuation
            self.stopped = stopped
            self.file = file
            self.pixels = pixels
            self.count = length
        }

        deinit {
            munmap(pixels, count)
            if firstFrameDeadline != nil { unlink(file.path) }
        }

        func run() {
            let request = AndroidScreenStream.request(handle: file.absoluteString)
            AndroidVideoStream(endpoint.port, endpoint.token, request, request.count, Unmanaged.passUnretained(self).toOpaque(),
                { context, port in Receiver.from(context).endpoint.ownsConnection(clientPort: port) },
                { context, bytes, count in Receiver.from(context).receive(UnsafeBufferPointer(start: bytes, count: count)) },
                { context in Receiver.from(context).cancelled })
        }

        static func from(_ context: UnsafeMutableRawPointer) -> Receiver {
            Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
        }

        var cancelled: Bool {
            stopped.withLock { $0 } || firstFrameDeadline.map { .now >= $0 } == true
        }

        func receive(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            guard let ready = decoder.append(bytes, size: size) else { return false }
            guard ready else { return true }
            if firstFrameDeadline != nil {
                guard unlink(file.path) == 0 else { return false }
                firstFrameDeadline = nil
            }
            guard let provider = CGDataProvider(data: Data(bytes: pixels, count: count) as CFData),
                  let image = CGImage(width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bitsPerPixel: 32, bytesPerRow: Int(size.width) * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { return false }
            if case .terminated = continuation.yield(image) { return false }
            return true
        }
    }

    static func request(handle: String) -> [UInt8] {
        func field(_ tag: UInt8, _ bytes: [UInt8]) -> [UInt8] {
            var length = bytes.count
            var result = [tag]
            while length >= 128 {
                result.append(UInt8(length & 127) | 128)
                length >>= 7
            }
            return result + [UInt8(length)] + bytes
        }
        let transport = [UInt8(8), 1] + field(18, Array(handle.utf8))
        let message = [UInt8(8), 1] + field(50, transport)
        return [0] + withUnsafeBytes(of: UInt32(message.count).bigEndian, Array.init) + message
    }

    struct Notifications {
        private var pending = [UInt8]()

        // A transport read can split a gRPC envelope or contain several. The mapping
        // holds only the newest image, so copy once for each batch of notifications.
        mutating func append(_ bytes: UnsafeBufferPointer<UInt8>, size: CGSize) -> Bool? {
            pending.append(contentsOf: bytes)
            var ready = false
            while pending.count >= 5 {
                let length = pending.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 1, as: UInt32.self).bigEndian) }
                guard pending[0] == 0, (1...16384).contains(length) else { return nil }
                guard pending.count >= 5 + length else { break }
                guard Self.matches(pending[5..<(5 + length)], size) else { return nil }
                pending.removeFirst(5 + length)
                ready = true
            }
            return ready
        }

        private static func matches(_ message: ArraySlice<UInt8>, _ size: CGSize) -> Bool {
            var image = message
            guard image.popFirst() == 10, let length = number(&image), length <= image.count else { return false }
            var format = image.prefix(length)
            var width: Int?, height: Int?, rgba = false, mapped = false
            while !format.isEmpty {
                guard let tag = number(&format), let value = number(&format) else { return false }
                switch tag {
                case 8: rgba = value == 1
                case 24: width = value
                case 32: height = value
                case 18, 50, 58:
                    guard value <= format.count else { return false }
                    // Rotation zero is normally omitted in proto3. A half-turn has the same dimensions.
                    if tag == 18, format.prefix(value).first == 8, !format.prefix(value).starts(with: [8, 0]) {
                        return false
                    }
                    if tag == 50 { mapped = format.prefix(value).starts(with: [8, 1]) }
                    format = format.dropFirst(value)
                case 40, 64: break
                default: return false
                }
            }
            return rgba && mapped && width == Int(size.width) && height == Int(size.height)
        }

        private static func number(_ bytes: inout ArraySlice<UInt8>) -> Int? {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                guard let byte = bytes.popFirst() else { return nil }
                value |= Int(byte & 127) << shift
                if byte < 128 { return value }
            }
            return nil
        }
    }
}
