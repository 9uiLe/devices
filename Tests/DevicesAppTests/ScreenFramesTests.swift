import Darwin
import Foundation
import Testing
@testable import DevicesApp

struct ScreenFramesTests {
    @Test func timesOutOnAnIncompleteFirstFrame() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let frames = try ScreenFrames.open(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", #"printf '\000\000\000\003a'; trap '' TERM; exec /bin/sleep 3"#],
            initialTimeout: .milliseconds(150)
        )
        var iterator = frames.makeAsyncIterator()
        do {
            _ = try await iterator.next()
            Issue.record("An incomplete frame must end the stream with an error")
        } catch {
            #expect(error.localizedDescription == "ライブ映像の受信がタイムアウトしました。")
            #expect(clock.now - started < .milliseconds(1_500))
        }
    }

    @Test func deliversAFrameThenTimesOutAndCanOpenAnotherStream() async throws {
        let frames = try ScreenFrames.open(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", #"printf '\000\000\000\003abc\000\000'; exec /bin/sleep 3"#],
            frameTimeout: .milliseconds(150)
        )
        var iterator = frames.makeAsyncIterator()
        #expect(try await iterator.next() == Data("abc".utf8))
        do {
            _ = try await iterator.next()
            Issue.record("A partial header must end the stream with an error")
        } catch {
            #expect(error.localizedDescription == "ライブ映像の受信がタイムアウトしました。")
        }

        let recovered = try ScreenFrames.open(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", #"printf '\000\000\000\003def'"#]
        )
        var recoveredIterator = recovered.makeAsyncIterator()
        #expect(try await recoveredIterator.next() == Data("def".utf8))
    }

    @Test func cancellationReapsTheChildWhileAFrameIsIncomplete() async throws {
        let ready = AsyncStream<pid_t>.makeStream()
        let consumer = Task {
            defer { ready.continuation.finish() }
            let frames = try ScreenFrames.open(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: [
                    "-c", #"trap '' TERM; printf '\000\000\000\010%08d\000' "$$"; exec /bin/sleep 3"#,
                ]
            )
            var iterator = frames.makeAsyncIterator()
            let first = try await iterator.next()
            let payload = try #require(first)
            let child = try #require(pid_t(String(decoding: payload, as: UTF8.self)))
            ready.continuation.yield(child)
            _ = try await iterator.next()
        }
        defer { consumer.cancel() }

        var readyIterator = ready.stream.makeAsyncIterator()
        let reportedChild = await readyIterator.next()
        let child = try #require(reportedChild)
        #expect(kill(child, 0) == 0)
        consumer.cancel()
        try await consumer.value

        let limit = ContinuousClock.now + .milliseconds(1_500)
        while kill(child, 0) == 0 && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kill(child, 0) == -1 && errno == ESRCH)
    }
}
