import DevicesCore
import Foundation

enum ScreenFrames {
    static func open(
        executable: URL, arguments: [String]
    ) throws -> AsyncThrowingStream<Data, any Error> {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let worker = Task.detached {
                let reader = output.fileHandleForReading
                defer { try? reader.close() }

                do {
                    while !Task.isCancelled {
                        guard let header = try read(4, from: reader) else { break }
                        let length = header.reduce(0) { ($0 << 8) | Int($1) }
                        guard (1...16_777_216).contains(length),
                              let frame = try read(length, from: reader) else {
                            throw StreamError.ended
                        }
                        continuation.yield(frame)
                    }
                    continuation.finish(throwing: StreamError.ended)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                worker.cancel()
                if process.isRunning { process.terminate() }
            }
        }
    }

    private static func read(_ size: Int, from handle: FileHandle) throws -> Data? {
        var data = Data()
        while data.count < size {
            guard let chunk = try handle.read(upToCount: size - data.count), !chunk.isEmpty else {
                if data.isEmpty { return nil }
                throw StreamError.ended
            }
            data.append(chunk)
        }
        return data
    }

    private enum StreamError: LocalizedError {
        case ended

        var errorDescription: String? { "ライブ映像が停止しました。" }
    }
}
