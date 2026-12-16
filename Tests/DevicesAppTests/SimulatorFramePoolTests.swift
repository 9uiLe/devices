@testable import DevicesVideo
import CoreMedia
import CoreVideo
import IOSurface
import Testing
@testable import DevicesApp

struct SimulatorFramePoolTests {
    private func surface(_ width: Int, _ height: Int, format: OSType = kCVPixelFormatType_32BGRA) throws -> IOSurfaceRef {
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfaceBytesPerElement: 4,
            kIOSurfaceBytesPerRow: width * 4 + 16, kIOSurfacePixelFormat: format
        ]
        return try #require(IOSurfaceCreate(properties as CFDictionary))
    }

    private func fill(_ surface: IOSurfaceRef, _ value: UInt8) throws {
        try #require(IOSurfaceLock(surface, [], nil) == 0)
        defer { IOSurfaceUnlock(surface, [], nil) }
        let stride = IOSurfaceGetBytesPerRow(surface)
        for row in 0..<IOSurfaceGetHeight(surface) {
            memset(IOSurfaceGetBaseAddress(surface) + row * stride, Int32(value) + Int32(row), IOSurfaceGetWidth(surface) * 4)
        }
    }

    @Test func reuseOfTheSimulatorSurfaceDoesNotChangeAQueuedFrame() throws {
        let mailbox = SurfaceMailbox()
        let source = try surface(40, 80)
        try fill(source, 10)
        #expect(mailbox.offer(source) == CGSize(width: 40, height: 80))
        let first = try #require(mailbox.take()?.sample)
        try fill(source, 120)
        #expect(mailbox.offer(source) == nil)
        let second = try #require(mailbox.take()?.sample)
        for (sample, value) in [(first, 10), (second, 120)] {
            let image = try #require(sample.imageBuffer)
            try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(image))
            let stride = CVPixelBufferGetBytesPerRow(image)
            #expect(base.load(as: UInt8.self) == UInt8(value))
            #expect(base.load(fromByteOffset: 79 * stride + 159, as: UInt8.self) == UInt8(value + 79))
        }
    }

    @Test func rotationReplacesPendingFramesAndOtherFormatsKeepTheMetalPath() throws {
        let mailbox = SurfaceMailbox()
        let portrait = try surface(40, 80)
        let landscape = try surface(80, 40)
        _ = mailbox.offer(portrait)
        #expect(mailbox.offer(landscape) == CGSize(width: 80, height: 40))
        let image = try #require(mailbox.take()?.sample?.imageBuffer)
        #expect(CVPixelBufferGetWidth(image) == 80)
        #expect(CVPixelBufferGetHeight(image) == 40)
        #expect(mailbox.take() == nil)

        let rgba = try surface(80, 40, format: kCVPixelFormatType_32RGBA)
        _ = mailbox.offer(rgba)
        let frame = try #require(mailbox.take())
        #expect(frame.sample == nil)
        #expect(frame.surface === rgba)
    }
}
