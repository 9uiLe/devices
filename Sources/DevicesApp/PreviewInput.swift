import AppKit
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

        let began = ProcessInfo.processInfo.systemUptime

        var startsAtHomeIndicator: Bool {
            let position = normalized(start)
            return position.y >= 0.94 && (0.2...0.8).contains(position.x)
        }

        func requestsUnlock(endingAt end: Point) -> Bool {
            let rise = start.y - end.y
            return startsAtHomeIndicator && CGFloat(rise) >= target.height * 0.12 && rise > abs(end.x - start.x)
        }

        func normalized(_ point: Point) -> CGPoint {
            CGPoint(x: CGFloat(point.x) / target.width, y: CGFloat(point.y) / target.height)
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
        sessionID: UUID? = nil, report: @escaping @MainActor @Sendable (String) -> Void
    ) async {
        let unlock = SimulatorUnlockGuard(device: device, sessionID: sessionID)
        let observer = unlock.map { monitor in Task { await monitor.watch(report: report) } }
        let termination = observer.map { task in
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                   object: nil, queue: nil) { _ in task.cancel() }
        }
        defer {
            if let termination { NotificationCenter.default.removeObserver(termination) }
            observer?.cancel()
        }
        var cached = try? LiveTouch(device: device, androidRotation: androidRotation)
        for await stroke in strokes {
            guard !Task.isCancelled else { return }
            var last = stroke.start
            var contact: LiveTouch?
            do {
                var moves = stroke.moves
                if let unlock, unlock.isLocked, stroke.startsAtHomeIndicator {
                    // Wait for direction before waking a sleeping phone. Preserve non-unlock gestures.
                    var points = [Point]()
                    for await point in moves { points.append(point) }
                    try Task.checkCancellation()
                    if let end = points.last, stroke.requestsUnlock(endingAt: end) {
                        try unlock.unlock(from: CGPoint(x: last.x, y: last.y),
                                          to: CGPoint(x: end.x, y: end.y), in: stroke.target)
                        continue
                    }
                    moves = AsyncStream { writer in
                        for point in points { writer.yield(point) }
                        writer.finish()
                    }
                }
                let lease = try sessionID.flatMap { try DeviceSessions.acquireManualInput($0) }
                guard sessionID == nil || lease != nil else { continue }
                let androidUse = try Devices.beginAndroidUse(device, sessionID: sessionID)
                defer {
                    withExtendedLifetime(lease) {}
                    withExtendedLifetime(androidUse) {}
                }
                let session: LiveTouch
                do {
                    if cached?.canReuse == false { cached = nil }
                    session = try cached ?? LiveTouch(device: device, androidRotation: androidRotation)
                    cached = session
                } catch {
                    let connectionError = error
                    for await point in moves { last = point }
                    guard !Task.isCancelled, sessionID.map(DeviceSessions.isE2ERunning) != true else { continue }
                    do {
                        if device.platform == .simulator {
                            let a = stroke.normalized(stroke.start)
                            let b = stroke.normalized(last)
                            _ = try SimulatorAutomation.run(device, .preview(
                                startX: a.x, startY: a.y, endX: b.x, endY: b.y,
                                duration: ProcessInfo.processInfo.systemUptime - stroke.began
                            ))
                        } else if last == stroke.start {
                            try Devices.tap(device, x: last.x, y: last.y)
                        } else {
                            try Devices.swipe(device, fromX: stroke.start.x, fromY: stroke.start.y, toX: last.x, toY: last.y)
                        }
                    } catch {
                        await report("\(connectionError.localizedDescription)\n\(error.localizedDescription)")
                    }
                    continue
                }
                try session.send(.down, x: last.x, y: last.y, in: stroke.target)
                contact = session
                defer { if let contact { try? contact.send(.up, x: last.x, y: last.y, in: stroke.target) } }
                for await point in moves where point != last {
                    if Task.isCancelled || sessionID.map(DeviceSessions.isE2ERunning) == true { break }
                    last = point
                    try session.send(.move, x: point.x, y: point.y, in: stroke.target)
                }
                contact = nil
                try session.send(.up, x: last.x, y: last.y, in: stroke.target)
            } catch {
                cached = nil
                if !Task.isCancelled { await report(error.localizedDescription) }
            }
        }
    }
}
