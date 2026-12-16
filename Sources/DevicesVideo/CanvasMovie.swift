import AVFoundation
import CoreImage
import CoreText
import Foundation

struct RecordingError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Accessed serially by CanvasRecording. Both tiles are rendered into a single buffer and PTS.
final class CanvasMovie {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let buffers: AVAssetWriterInputPixelBufferAdaptor
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let background: CIImage
    private let tiles: [CGRect]
    private var lastTime = CMTime.invalid

    init(url: URL, session: String, labels: [String]) throws {
        let width = 560 * labels.count
        let height = 1160
        tiles = labels.indices.map { CGRect(x: $0 * 560 + 12, y: 12, width: 536, height: 1056) }
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw RecordingError("Cannot create the session canvas.")
        }
        canvas.setFillColor(red: 0.055, green: 0.065, blue: 0.09, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func title(_ string: String, x: CGFloat, y: CGFloat, size: CGFloat, width: CGFloat) {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)!
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.97, alpha: 1)
            ]))
            canvas.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateTruncatedLine(line, width, .end, nil) ?? line, canvas)
        }
        title(session, x: 20, y: 1124, size: 24, width: CGFloat(width - 125))
        title("E2E", x: CGFloat(width - 62), y: 1126, size: 18, width: 52)
        for (label, tile) in zip(labels, tiles) {
            canvas.setFillColor(red: 0.11, green: 0.125, blue: 0.16, alpha: 1)
            canvas.fill(tile.insetBy(dx: -4, dy: -4))
            title(label, x: tile.minX + 6, y: tile.maxY + 16, size: 18, width: tile.width - 12)
        }
        guard let image = canvas.makeImage() else { throw RecordingError("Cannot draw the session canvas.") }
        background = CIImage(cgImage: image)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
        ])
        input.expectsMediaDataInRealTime = true
        buffers = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RecordingError("Cannot start recording.") }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ images: [CIImage], at seconds: Double) throws -> Bool {
        guard writer.status == .writing else { throw writer.error ?? RecordingError("Recording stopped.") }
        let time = CMTime(seconds: seconds, preferredTimescale: 60_000)
        guard input.isReadyForMoreMediaData, !lastTime.isValid || time > lastTime else { return false }
        guard let pool = buffers.pixelBufferPool else { throw RecordingError("Cannot allocate video buffers.") }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
            throw RecordingError("Cannot allocate a video frame.")
        }
        var frame = background
        for (image, tile) in zip(images, tiles) {
            let scale = min(tile.width / image.extent.width, tile.height / image.extent.height)
            let transform = CGAffineTransform(translationX: tile.midX, y: tile.midY)
                .scaledBy(x: scale, y: scale).translatedBy(x: -image.extent.midX, y: -image.extent.midY)
            frame = image.transformed(by: transform).composited(over: frame)
        }
        context.render(frame, to: buffer)
        guard buffers.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? RecordingError("Cannot write the canvas frame.")
        }
        lastTime = time
        return true
    }

    func finish(at seconds: Double) throws {
        guard lastTime.isValid else { throw RecordingError("No canvas frames received.") }
        writer.endSession(atSourceTime: CMTime(seconds: max(lastTime.seconds + 1.0 / 60, seconds), preferredTimescale: 60_000))
        input.markAsFinished()
        let complete = DispatchSemaphore(value: 0)
        writer.finishWriting { complete.signal() }
        guard complete.wait(timeout: .now() + 15) == .success, writer.status == .completed else {
            throw writer.error ?? RecordingError("Cannot finalize the canvas recording.")
        }
    }

    deinit {
        if writer.status == .writing { writer.cancelWriting() }
    }
}
