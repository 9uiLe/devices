import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import DevicesVideo

struct CanvasMovieTests {
    @Test(arguments: [1, 2])
    func savesEveryTileAndHoldsTheLastFrame(_ count: Int) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let labels = Array(["iOS", "Android"].prefix(count))
        let movie = try CanvasMovie(url: url, session: "Test", labels: labels)
        let images = [CIColor.red, CIColor.green].prefix(count).map {
            CIImage(color: $0).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 200))
        }
        try #require(try movie.append(images, at: 0))
        #expect(try !movie.append(images, at: 0))
        try movie.finish(at: 2)
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        #expect(abs(duration.seconds - 2) < 0.02)
        let image = try await AVAssetImageGenerator(asset: asset).image(at: CMTime(seconds: 1, preferredTimescale: 60)).image
        #expect(image.width == count * 560)
        let frame = CIImage(cgImage: image)
        let context = CIContext()
        for index in 0..<count {
            var pixel = [UInt8](repeating: 0, count: 4)
            let center = CGRect(x: 280 + index * 560, y: 580, width: 1, height: 1)
            context.render(frame, toBitmap: &pixel, rowBytes: 4, bounds: center, format: .RGBA8,
                           colorSpace: CGColorSpaceCreateDeviceRGB())
            #expect(pixel[index] > 200)
            #expect(pixel[1 - index] < 55)
        }
    }
}
