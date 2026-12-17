import Foundation
import Testing
@testable import DevicesCore
@testable import DevicesApp

struct SimulatorUnlockGuardTests {
    private let locked = "[1] 1797493935.569 com.apple.springboard.lockstate 1 port"
    private let unlocked = "[1] 1797493938.177 com.apple.springboard.lockstate 0 port"

    @Test func onlyOneCheckPerObservedLockAndUnlock() throws {
        var cycle = UnlockCycle.idle
        #expect(cycle.receive(unlocked) == nil)
        #expect(cycle.receive(locked) == nil)
        #expect(cycle.receive(locked) == nil)
        #expect(cycle.receive("[1] 1.3 com.apple.springboard.hasBlankedScreen 0 port") == nil)
        #expect(cycle.receive("[1] 1.4 com.apple.springboard.lockstate ? port") == nil)
        #expect(cycle.receive("com.apple.springboard.lockstate 0") == nil)
        let firstCheck = cycle.receive(unlocked)
        let first = try #require(firstCheck)
        #expect(cycle.receive(unlocked) == nil)
        #expect(cycle == .checking(first))
        #expect(cycle.receive(locked) == nil)
        #expect(cycle == .locked)
        let secondCheck = cycle.receive(unlocked)
        let second = try #require(secondCheck)
        #expect(second != first)
    }

    @Test func recoveryCannotTriggerItself() {
        let id = UUID()
        var cycle = UnlockCycle.recovering(id)
        #expect(cycle.receive(locked) == nil)
        #expect(cycle.receive(unlocked) == nil)
        #expect(cycle == .recovering(id))
    }

    @Test func onlyAnUpwardSwipeFromTheHomeIndicatorRequestsUnlock() {
        let size = CGSize(width: 400, height: 800)
        func requests(_ start: CGPoint, _ end: CGPoint) -> Bool {
            let stroke = PreviewInput.Stroke(
                target: size, start: .init(start, in: size, target: size), moves: AsyncStream { $0.finish() }
            )
            return stroke.requestsUnlock(endingAt: .init(end, in: size, target: size))
        }
        let home = CGPoint(x: 200, y: 799)
        let up = CGPoint(x: 190, y: 450)
        #expect(requests(home, up))
        #expect(!requests(home, home))
        #expect(!requests(home, CGPoint(x: 200, y: 760)))
        #expect(!requests(home, CGPoint(x: 390, y: 680)))
        #expect(!requests(CGPoint(x: 8, y: 799), up))
        #expect(!requests(CGPoint(x: 200, y: 640), up))
    }
}
