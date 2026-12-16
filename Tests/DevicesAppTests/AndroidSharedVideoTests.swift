@testable import DevicesVideo
import CoreGraphics
import Foundation
import Testing
@testable import DevicesApp

struct AndroidSharedVideoTests {
    private let screen = AndroidFrames.Display(size: CGSize(width: 2, height: 3), rotation: 0)

    private func sample() -> Data {
        var data = [UInt32(2), 3, 60, 1, 500, 0].withUnsafeBytes { Data($0) }
        for red in UInt8(1)...6 {
            data.append(contentsOf: [0, 0, red, 255])
        }
        return data
    }

    @Test func rejectsOldFramesAndIncompatibleLayouts() {
        let data = sample()
        let wrongSize = AndroidFrames.Display(size: CGSize(width: 1080, height: 1920), rotation: 0)
        func accepts(_ bytes: Data, _ display: AndroidFrames.Display, _ start: UInt64) -> Bool {
            bytes.withUnsafeBytes {
                AndroidSharedVideo.Layout(buffer: $0, display: display, startedAt: start) != nil
            }
        }
        #expect(!accepts(data, screen, 501))
        #expect(!accepts(data, wrongSize, 499))
        #expect(!accepts(data.dropLast(), screen, 499))
        #expect(!accepts(Data(), screen, 499))
        #expect(!accepts(data, .init(size: screen.size, rotation: nil), 499))
    }

    @Test func copiesTheLatestImageInDisplayOrientation() throws {
        let rows: [[UInt8]] = [[1, 2, 3, 4, 5, 6], [2, 4, 6, 1, 3, 5],
                               [6, 5, 4, 3, 2, 1], [5, 3, 1, 6, 4, 2]]
        for (rotation, expected) in rows.enumerated() {
            let size = rotation.isMultiple(of: 2) ? screen.size : CGSize(width: 3, height: 2)
            let display = AndroidFrames.Display(size: size, rotation: rotation)
            var data = sample()
            let image = try data.withUnsafeBytes { bytes in
                let layout = try #require(AndroidSharedVideo.Layout(buffer: bytes, display: display, startedAt: 499))
                return try #require(layout.image(bytes))
            }
            data.resetBytes(in: data.indices)
            #expect(CGSize(width: image.width, height: image.height) == size)
            let pixels = try #require(image.dataProvider?.data) as Data
            #expect(stride(from: 2, to: pixels.count, by: 4).map { pixels[$0] } == expected)
        }
    }
}
