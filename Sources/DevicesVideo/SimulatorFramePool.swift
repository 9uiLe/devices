import CoreMedia
import CoreVideo
import IOSurface
import QuartzCore

package struct SimulatorFramePool {
    package let width: Int
    package let height: Int
    private let pool: CVPixelBufferPool
    private var format: CMVideoFormatDescription?

    package init?(width: Int, height: Int) {
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess,
              let pool else { return nil }
        self.pool = pool
        self.width = width
        self.height = height
    }

    package mutating func snapshot(_ surface: IOSurfaceRef) -> CMSampleBuffer? {
        guard IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA,
              IOSurfaceGetWidth(surface) == width, IOSurfaceGetHeight(surface) == height else { return nil }
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 5] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer) == kCVReturnSuccess,
              let buffer, copyPixels(surface, into: buffer) else { return nil }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        if format == nil {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        }
        guard let format else { return nil }
        let now = CMTime(seconds: CACurrentMediaTime(), preferredTimescale: 1_000_000)
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: now, decodeTimeStamp: .invalid)
        guard let sample = try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing) else { return nil }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
              let first = attachments.first else { return nil }
        first[kCMSampleAttachmentKey_DisplayImmediately] = true
        return sample
    }

    private func copyPixels(_ surface: IOSurfaceRef, into buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let destination = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let sourceStride = IOSurfaceGetBytesPerRow(surface)
        let destinationStride = CVPixelBufferGetBytesPerRow(buffer)
        guard sourceStride >= width * 4, destinationStride >= width * 4 else { return false }

        // CoreSimulator reuses the same surface. A read lock does not prevent a new frame.
        for _ in 0..<2 {
            var before: UInt32 = 0, after: UInt32 = 0
            guard IOSurfaceLock(surface, .readOnly, &before) == 0 else { return false }
            let source = IOSurfaceGetBaseAddress(surface)
            if sourceStride == destinationStride {
                memcpy(destination, source, sourceStride * height)
            } else {
                for row in 0..<height {
                    memcpy(destination + row * destinationStride, source + row * sourceStride, width * 4)
                }
            }
            guard IOSurfaceUnlock(surface, .readOnly, &after) == 0 else { return false }
            if before == after { return true }
        }
        return false
    }
}
