import Foundation
import Testing
@testable import DevicesApp

@MainActor
struct PreviewTests {
    private let view = CGSize(width: 360, height: 640)
    private let display = CGSize(width: 720, height: 1280)

    @Test func simulatorCanDragAsSoonAsAFrameArrivesWithoutAXe() async throws {
        let frame = CGSize(width: 1206, height: 2622)
        let target = try #require(PreviewInput.targetSize(for: .simulator, frame: frame, display: nil))
        let input = PreviewInput()
        let center = CGPoint(x: view.width / 2, y: view.height / 2)
        input.update(start: center, location: center, in: view, target: target)
        input.close()
        var strokes = input.stream.makeAsyncIterator()
        let stroke = try #require(await strokes.next())
        #expect(stroke.start.x == 603 && stroke.start.y == 1311)
        #expect(stroke.target == frame)
        let fallback = stroke.fallbackPoint(stroke.start, display: CGSize(width: 402, height: 874))
        #expect(fallback.x == 201 && fallback.y == 437)
    }

    @Test func androidMapsScaledFramesToTheOrientedDeviceDisplay() {
        let frame = CGSize(width: 960, height: 540)
        #expect(PreviewInput.targetSize(for: .android, frame: frame, display: nil) == nil)
        #expect(PreviewInput.targetSize(for: .android, frame: frame, display: display) ==
                CGSize(width: 1280, height: 720))
    }

    @Test func dragStartsBeforeLiftAndKeepsOnlyTheLatestPendingPosition() async throws {
        let input = PreviewInput()
        let start = CGPoint(x: 180, y: 480)
        input.update(start: start, location: start, in: view, target: display)
        var strokes = input.stream.makeAsyncIterator()
        let stroke = try #require(await strokes.next())
        #expect(stroke.start.x == 360)
        #expect(stroke.start.y == 960)

        var moves = stroke.moves.makeAsyncIterator()
        for y in stride(from: 479, through: 100, by: -1) {
            input.update(start: start, location: CGPoint(x: 200, y: y), in: view, target: display)
        }
        let latest = try #require(await moves.next())
        #expect(latest.x == 400)
        #expect(latest.y == 200)
        input.update(start: start, location: CGPoint(x: -2, y: 700), in: view, target: display)
        input.lift()
        let end = try #require(await moves.next())
        #expect(end.x == 0)
        #expect(end.y == 1279)
        #expect(await moves.next() == nil)
    }

    @Test func consecutiveTapsStaySeparateAndClosingReleasesTheLastContact() async throws {
        let input = PreviewInput()
        input.update(start: .zero, location: .zero, in: view, target: display)
        input.lift()
        let corner = CGPoint(x: 360, y: 640)
        input.update(start: corner, location: corner, in: view, target: display)
        input.close()
        var taps = [Int]()
        for await stroke in input.stream {
            taps.append(stroke.start.x)
            for await point in stroke.moves { #expect(point == stroke.start) }
        }
        #expect(taps == [0, 719])
    }

    @Test func androidUsesMorePixelsWithoutUpscalingOrChangingOrientation() {
        let single = AndroidFrames.frameSize(display, maximumLongEdge: AndroidFrames.singleLongEdge)
        #expect(single.width == 720 && single.height == 1280)
        let landscape = CGSize(width: 1920, height: 1080)
        let pair = AndroidFrames.frameSize(landscape, maximumLongEdge: AndroidFrames.groupLongEdge)
        #expect(pair.width == 960 && pair.height == 540)
        let small = AndroidFrames.frameSize(view, maximumLongEdge: AndroidFrames.groupLongEdge)
        #expect(small.width == 360 && small.height == 640)
    }
}
