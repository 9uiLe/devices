@testable import DevicesVideo
import CoreGraphics
import Foundation
import Testing
@testable import DevicesApp

struct AndroidScreenStreamTests {
    private let size = CGSize(width: 1080, height: 1920)

    private let format: [UInt8] = [8, 1, 18, 2, 8, 0, 24, 184, 8, 32, 128, 15, 50, 2, 8, 1]

    private func envelope(_ format: [UInt8]) -> [UInt8] {
        let image = [10, UInt8(format.count)] + format + [40, 3]
        return [0, 0, 0, 0, UInt8(image.count)] + image
    }

    @Test func acceptsFragmentedAndBatchedUpdates() {
        let frame = envelope(format)
        for split in 0..<frame.count {
            var notifications = AndroidScreenStream.Notifications()
            let first = Array(frame.prefix(split)).withUnsafeBufferPointer { notifications.append($0, size: size) }
            #expect(first == false)
            let next = (Array(frame.dropFirst(split)) + frame).withUnsafeBufferPointer {
                notifications.append($0, size: size)
            }
            #expect(next == true)
        }
    }

    @Test func rejectsInvalidLayoutsBeforeReadingTheMapping() {
        var png = format
        png[1] = 0
        var upsideDown = format
        upsideDown[5] = 2
        let invalid: [[UInt8]] = [
            [0, 0, 0, 0, 0], [1, 0, 0, 0, 1, 0], [0, 255, 255, 255, 255],
            envelope([8, 1, 18, 128]), envelope([8, 1, 18, 127]), envelope(png), envelope(upsideDown),
            envelope(Array(format.dropLast(4))), envelope(format + [0xff, 0xff, 0xff, 0xff, 0xff, 0xff]),
        ]
        for bytes in invalid {
            var notifications = AndroidScreenStream.Notifications()
            let result = bytes.withUnsafeBufferPointer { notifications.append($0, size: size) }
            #expect(result == nil)
        }
        var notifications = AndroidScreenStream.Notifications()
        let rotated = CGSize(width: size.height, height: size.width)
        let result = envelope(format).withUnsafeBufferPointer { notifications.append($0, size: rotated) }
        #expect(result == nil)
    }

    @Test func encodesMappedRgbaRequestWithLongPaths() {
        let handle = "file:///" + String(repeating: "a", count: 130)
        let frame = AndroidScreenStream.request(handle: handle)
        #expect(frame.prefix(5) == [0, 0, 0, 0, 148])
        #expect(Array(frame[5..<15]) == [8, 1, 50, 143, 1, 8, 1, 18, 138, 1])
        #expect(Array(frame.dropFirst(15)) == Array(handle.utf8))
    }

    @Test func missingSessionEndsDirectStreamForFallback() async {
        let screen = AndroidFrames.Display(size: size, rotation: 0)
        let stream = AndroidScreenStream.frames(serial: "invalid", display: screen, startedAt: 0)
        var iterator = stream.makeAsyncIterator()
        let frame = await iterator.next()
        #expect(frame == nil)
    }
}
