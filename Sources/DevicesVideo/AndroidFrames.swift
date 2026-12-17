import CoreGraphics
import Darwin
import Foundation

package enum AndroidFrames {
    package static let singleLongEdge = 1280
    package static let groupLongEdge = 960

    static func frameSize(_ displaySize: CGSize, maximumLongEdge: Int?) -> (width: Int, height: Int) {
        let scale: CGFloat
        if let maximumLongEdge {
            scale = min(1, CGFloat(max(2, maximumLongEdge)) / max(displaySize.width, displaySize.height))
        } else {
            scale = 1
        }
        let width = max(2, Int(displaySize.width * scale) / 2 * 2)
        let height = max(2, Int(displaySize.height * scale) / 2 * 2)
        return (width, height)
    }

    package static func open(
        serial: String, executable: URL, displaySize: CGSize? = nil, maximumLongEdge: Int? = singleLongEdge
    ) throws -> AsyncThrowingStream<CGImage, any Error> {
        let displaySize = try displaySize ?? Self.display(serial: serial, executable: executable).size
        let (width, height) = frameSize(displaySize, maximumLongEdge: maximumLongEdge)
        let process = Process()
        let lifetime = Pipe()
        let output = Pipe()
        process.executableURL = executable
        let remote = """
            screenrecord --output-format=frames --size \(width)x\(height) - &
            recorder=$!
            exec 3<&0
            ( read -r unused <&3; kill "$recorder" 2>/dev/null ) &
            observer=$!
            wait "$recorder"
            result=$?
            kill "$observer" 2>/dev/null
            exit "$result"
            """
        process.arguments = [
            "-s", serial, "shell", "-T", remote,
        ]
        process.standardInput = lifetime
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let reader = output.fileHandleForReading
            let worker = Task.detached {
                defer { try? reader.close() }

                var hasDeliveredFrame = false
                var frameReader = FrameReader()
                do {
                    while !Task.isCancelled {
                        let frame = try frameReader.readFrame(from: reader.fileDescriptor)
                        hasDeliveredFrame = true
                        if case .terminated = continuation.yield(frame) { break }
                    }
                    continuation.finish()
                } catch StreamError.ended where hasDeliveredFrame {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                worker.cancel()
                try? lifetime.fileHandleForWriting.close()
                Task.detached {
                    try? await Task.sleep(for: .milliseconds(300))
                    if process.isRunning { process.terminate() }
                }
            }
        }
    }

    package struct Display: Equatable, Sendable {
        package let size: CGSize
        package let rotation: Int?
        package var consoleRotation: Int?
    }

    static func parseDisplay(_ display: String) -> Display? {
        // The primary display's layout dimensions include rotation and wm size overrides.
        if let frame = display.split(whereSeparator: \.isNewline)
            .lazy.map({ $0.split(separator: " ") })
            .first(where: { $0.first == "DisplayFrames" }),
           let width = frame.first(where: { $0.hasPrefix("w=") }).flatMap({ Int($0.dropFirst(2)) }),
           let height = frame.first(where: { $0.hasPrefix("h=") }).flatMap({ Int($0.dropFirst(2)) }),
           width > 0, height > 0 {
            let rotation = frame.first(where: { $0.hasPrefix("r=") }).flatMap { Int($0.dropFirst(2)) }
            var result = Display(size: CGSize(width: width, height: height), rotation: rotation)
            if let rotation, (0...3).contains(rotation) {
                let native = rotation.isMultiple(of: 2) ? "\(width)x\(height)" : "\(height)x\(width)"
                let initial = display.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("init=") }
                if initial == "init=\(native)" { result.consoleRotation = rotation }
            }
            return result
        }
        return nil
    }

    package static func display(serial: String, executable: URL) throws -> Display {
        let display = try query(
            ["dumpsys", "window", "displays"], serial: serial, executable: executable
        )
        if let display, let parsed = parseDisplay(display) { return parsed }
        let size = try query(["wm", "size"], serial: serial, executable: executable)
        let lines = size?.split(whereSeparator: \.isNewline) ?? []
        let activeSize = lines.last { $0.hasPrefix("Override size: ") }
            ?? lines.last { $0.hasPrefix("Physical size: ") }
        let dimensions = activeSize?.split(separator: " ").last?.split(separator: "x")
        guard let dimensions, dimensions.count == 2,
              let width = Int(dimensions[0]), let height = Int(dimensions[1]),
              width > 0, height > 0 else {
            throw StreamError.displaySize
        }
        return Display(size: CGSize(width: width, height: height), rotation: nil)
    }

    private static func query(
        _ arguments: [String], serial: String, executable: URL
    ) throws -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["-s", serial, "shell", "-T"] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private struct FrameReader {
        private var header = Data(count: 20)
        private let colorSpace = CGColorSpaceCreateDeviceRGB()

        mutating func readFrame(from descriptor: Int32) throws -> CGImage {
            // AOSP screenrecord frames carry five little-endian words followed by RGB888.
            try Self.read(&header, from: descriptor)
            let (length, width, height, rowBytes, format) = header.withUnsafeBytes { bytes in
                func word(_ offset: Int) -> Int {
                    Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                }
                return (word(0), word(4), word(8), word(12), word(16))
            }
            guard (1...8192).contains(width), (1...8192).contains(height),
                  rowBytes == width * 3, format == 3,
                  length == 16 + rowBytes * height, length <= 64 * 1024 * 1024 else {
                throw StreamError.invalidFrame
            }
            var pixels = Data(count: length - 16)
            try Self.read(&pixels, from: descriptor)
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let frame = CGImage(
                      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                      bytesPerRow: rowBytes, space: colorSpace,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                      provider: provider, decode: nil, shouldInterpolate: true,
                      intent: .defaultIntent
                  ) else {
                throw StreamError.invalidFrame
            }
            return frame
        }

        private static func read(_ data: inout Data, from descriptor: Int32) throws {
            try data.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { throw StreamError.invalidFrame }
                var offset = 0
                while offset < bytes.count {
                    let received = Darwin.read(descriptor, base + offset, bytes.count - offset)
                    if received > 0 {
                        offset += received
                    } else if received == 0 {
                        throw StreamError.ended
                    } else if errno != EINTR {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
            }
        }
    }

    private enum StreamError: LocalizedError {
        case displaySize
        case invalidFrame
        case ended

        var errorDescription: String? {
            switch self {
            case .displaySize: "Android の画面サイズを取得できませんでした。"
            case .invalidFrame: "Android のライブ映像を読み取れませんでした。"
            case .ended: "Android のライブ映像が停止しました。"
            }
        }
    }
}
