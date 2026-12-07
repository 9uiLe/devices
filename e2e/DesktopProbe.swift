import AppKit
import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private struct CheckFailure: LocalizedError {
    let errorDescription: String?

    init(_ description: String) { errorDescription = description }
}

@main
struct DesktopProbe {
    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func run(_ arguments: [String]) async throws {
        switch arguments.first {
        case "tap" where arguments.count == 4:
            let point = Array(arguments.dropFirst(2))
            try gesture(bundleID: arguments[1], coordinates: point + point)
        case "drag" where arguments.count == 6:
            try gesture(bundleID: arguments[1], coordinates: Array(arguments.dropFirst(2)))
        case "png" where arguments.count == 2:
            let url = URL(fileURLWithPath: arguments[1])
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw CheckFailure("Cannot decode PNG at \(url.path).")
            }
            print("\(image.width)x\(image.height)")
        case "video" where arguments.count == 3:
            try await inspectVideo(url: URL(fileURLWithPath: arguments[1]), format: arguments[2])
        default:
            throw CheckFailure("Use tap BUNDLE X Y, drag BUNDLE X Y END_X END_Y, png FILE, or video FILE mov|mp4.")
        }
    }

    @MainActor
    private static func gesture(bundleID: String, coordinates: [String]) throws {
        guard CGPreflightPostEventAccess() else {
            throw CheckFailure("The desktop test executable cannot post input events.")
        }
        let points = coordinates.compactMap(Double.init)
        let front = NSWorkspace.shared.frontmostApplication
        guard points.count == 4, points.allSatisfy(\.isFinite),
              let app = front, app.bundleIdentifier == bundleID,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            throw CheckFailure("Expected \(bundleID) in the foreground, got \(front?.bundleIdentifier ?? "none").")
        }
        let visibleWindows = windows.compactMap { window -> (pid: Int32, number: Int, frame: CGRect)? in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32,
                  let number = window[kCGWindowNumber as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return (pid, number, frame)
        }
        guard let window = visibleWindows.filter({ $0.pid == app.processIdentifier })
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            throw CheckFailure("The test's Devices window is not visible.")
        }
        let bounds = window.frame
        let start = CGPoint(x: bounds.minX + points[0], y: bounds.minY + points[1])
        let end = CGPoint(x: bounds.minX + points[2], y: bounds.minY + points[3])
        guard [start, end].allSatisfy({ point in
            bounds.contains(point) && visibleWindows.first { $0.frame.contains(point) }?.pid == app.processIdentifier
        }) else { throw CheckFailure("The gesture must stay inside the visible Devices window.") }

        func send(_ kind: NSEvent.EventType, at point: CGPoint) throws {
            // Preserve the viewport origin. Quartz flips the y-axis when the
            // event is delivered to the explicitly addressed window.
            let viewport = CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY)
            guard let screenPoint = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                            mouseCursorPosition: viewport, mouseButton: .left)?.unflippedLocation,
                  let event = NSEvent.mouseEvent(with: kind, location: screenPoint, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.number, context: nil, eventNumber: 1,
                                                 clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)?.cgEvent else {
                throw CheckFailure("Cannot create the test's mouse event.")
            }
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.number))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.number))
            event.postToPid(app.processIdentifier)
        }
        try send(.leftMouseDown, at: start)
        Thread.sleep(forTimeInterval: 0.03)
        if start != end {
            for step in 1...12 {
                Thread.sleep(forTimeInterval: 0.02)
                let fraction = CGFloat(step) / 12
                try send(.leftMouseDragged, at: CGPoint(
                    x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction
                ))
            }
        }
        try send(.leftMouseUp, at: end)
        Thread.sleep(forTimeInterval: 0.3)
    }

    private static func inspectVideo(url: URL, format: String) async throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let header = try file.read(upToCount: 12) ?? Data()
        let atom = String(decoding: header.dropFirst(4).prefix(4), as: UTF8.self)
        let brand = String(decoding: header.dropFirst(8), as: UTF8.self)
        let brands = format == "mov" ? ["qt  "] : ["isom", "mp41", "mp42", "avc1"]
        guard atom == "ftyp", brands.contains(brand) else {
            throw CheckFailure("Expected \(format) video, got \(atom) \(brand).")
        }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard duration.seconds.isFinite, duration.seconds > 0, !tracks.isEmpty else {
            throw CheckFailure("The recording has no playable video with positive duration.")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let start = try await generator.image(at: .zero)
        let later = try await generator.image(at: CMTimeMultiplyByFloat64(duration, multiplier: 0.75))
        guard CMTimeCompare(later.actualTime, start.actualTime) > 0 else {
            throw CheckFailure("The recording does not contain a later decodable frame.")
        }
        print("\(format) \(start.image.width)x\(start.image.height) \(duration.seconds)s, decoded two frames "
              + "(timestamps \(start.actualTime.seconds)s and \(later.actualTime.seconds)s)")
    }
}
