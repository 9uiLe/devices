import DevicesCore
import Foundation

@MainActor
final class PreviewInput {
    nonisolated static func targetSize(for platform: Device.Platform, frame: CGSize, display: CGSize?) -> CGSize? {
        switch platform {
        case .simulator: frame
        case .android: display.map { oriented($0, like: frame) }
        }
    }

    private nonisolated static func oriented(_ size: CGSize, like frame: CGSize) -> CGSize {
        (frame.width > frame.height) == (size.width > size.height)
            ? size : CGSize(width: size.height, height: size.width)
    }

    struct Point: Equatable, Sendable {
        let x: Int
        let y: Int

        init(_ location: CGPoint, in size: CGSize, target: CGSize) {
            func map(_ value: CGFloat, _ length: CGFloat, _ limit: CGFloat) -> Int {
                min(Int(max(0, min(1, value / length)) * limit), Int(limit) - 1)
            }
            x = map(location.x, size.width, target.width)
            y = map(location.y, size.height, target.height)
        }
    }

    struct Stroke: Sendable {
        let target: CGSize
        let start: Point
        let moves: AsyncStream<Point>

        func fallbackPoint(_ point: Point, display: CGSize) -> Point {
            Point(CGPoint(x: point.x, y: point.y), in: target, target: oriented(display, like: target))
        }
    }

    private let strokes: AsyncStream<Stroke>.Continuation
    private var moves: AsyncStream<Point>.Continuation?
    let stream: AsyncStream<Stroke>

    init() {
        (stream, strokes) = AsyncStream.makeStream()
    }

    func update(start: CGPoint, location: CGPoint, in size: CGSize, target: CGSize) {
        guard size.width > 0, size.height > 0, target.width >= 1, target.height >= 1 else { return }
        if moves == nil {
            let (positions, writer) = AsyncStream<Point>.makeStream(bufferingPolicy: .bufferingNewest(1))
            moves = writer
            strokes.yield(Stroke(target: target, start: Point(start, in: size, target: target), moves: positions))
        }
        moves?.yield(Point(location, in: size, target: target))
    }

    func lift() {
        moves?.finish()
        moves = nil
    }

    func close() {
        lift()
        strokes.finish()
    }

    nonisolated static func forward(
        _ strokes: AsyncStream<Stroke>, to device: Device, androidRotation: Int?,
        report: @MainActor @Sendable (String) -> Void
    ) async {
        var session = try? LiveTouch(device: device, androidRotation: androidRotation)
        for await stroke in strokes {
            guard !Task.isCancelled else { return }
            if session == nil { session = try? LiveTouch(device: device, androidRotation: androidRotation) }
            var last = stroke.start
            do {
                if let session {
                    try session.send(.down, x: last.x, y: last.y, in: stroke.target)
                    for await point in stroke.moves where point != last {
                        if Task.isCancelled { break }
                        last = point
                        try session.send(.move, x: point.x, y: point.y, in: stroke.target)
                    }
                    try session.send(.up, x: last.x, y: last.y, in: stroke.target)
                } else {
                    for await point in stroke.moves { last = point }
                    guard !Task.isCancelled else { return }
                    var start = stroke.start
                    if device.platform == .simulator {
                        let points = try Devices.simulatorInputSize(device)
                        start = stroke.fallbackPoint(start, display: points)
                        last = stroke.fallbackPoint(last, display: points)
                    }
                    if last == start {
                        try Devices.tap(device, x: last.x, y: last.y)
                    } else {
                        try Devices.swipe(device, fromX: start.x, fromY: start.y, toX: last.x, toY: last.y)
                    }
                }
            } catch {
                try? session?.send(.up, x: last.x, y: last.y, in: stroke.target)
                session = nil
                if !Task.isCancelled { await report(error.localizedDescription) }
            }
        }
    }
}
