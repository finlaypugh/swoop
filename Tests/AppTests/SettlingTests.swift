import XCTest
import SwoopShared
@testable import Swoop

/// A window with a given number of elements at each look. The last number stays.
private final class ChangingScreen: ScreenReading, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int]
    private var readCount = 0
    private let isComplete: Bool

    init(_ counts: [Int], isComplete: Bool = true) {
        self.counts = counts
        self.isComplete = isComplete
    }

    var reads: Int { lock.withLock { readCount } }

    func snapshot() async -> ScreenSnapshot {
        let count: Int = lock.withLock {
            readCount += 1
            return counts.count > 1 ? counts.removeFirst() : counts.first ?? 0
        }
        let elements = (0..<count).map { index in
            UIElement(
                id: index + 1, role: "AXButton", label: "Item",
                frame: ScreenRect(x: 0, y: Double(index), width: 1, height: 1), isSecure: false)
        }
        return ScreenSnapshot(
            elements: elements, isAccessibilityAvailable: true, isSecureInputActive: false, isComplete: isComplete)
    }

    func image() async throws -> ScreenImage { throw CancellationError() }
    func stop() async {}
}

final class SettlingTests: XCTestCase {
    /// How long the wait took on a clock that only the pauses move.
    private func time(_ screen: ChangingScreen) async -> Duration {
        let clock = FakeClock()
        let begun = clock.now
        await Settling(screen: screen, now: { clock.now }, sleep: { clock.advance($0) }).wait()
        return begun.duration(to: clock.now)
    }

    func testAWindowThatNeverChangesGetsNoLessThanTheFixedWait() async {
        let screen = ChangingScreen([3])
        let taken = await time(screen)
        XCTAssertEqual(taken, Settling.fixed)
        XCTAssertEqual(screen.reads, 5)
    }

    func testAWindowThatHasChangedAndStoppedIsNotWaitedFor() async {
        let taken = await time(ChangingScreen([1, 2]))
        XCTAssertEqual(taken, .milliseconds(250))
    }

    func testAnAppThatReactsLateIsStillWaitedFor() async {
        let taken = await time(ChangingScreen([1, 1, 1, 2]))
        XCTAssertEqual(taken, .milliseconds(350))
    }

    func testAWindowThatSettlesLateIsWaitedFor() async {
        let screen = ChangingScreen([1, 2, 3, 4])
        let taken = await time(screen)
        XCTAssertEqual(taken, .milliseconds(350))
    }

    func testAWindowThatNeverSettlesIsWaitedForOnlySoLong() async {
        let screen = ChangingScreen(Array(1...100))
        let taken = await time(screen)
        XCTAssertEqual(taken, Settling.cap)
    }

    func testAWindowThatCannotBeReadWellGetsTheFixedWait() async {
        let screen = ChangingScreen([3], isComplete: false)
        let taken = await time(screen)
        XCTAssertEqual(taken, Settling.fixed)
        XCTAssertEqual(screen.reads, 1)
    }

    func testAStopEndsTheWait() async {
        let screen = ChangingScreen(Array(1...100))
        let task = Task {
            await Settling(screen: screen, sleep: { _ in try await Task.sleep(for: .seconds(600)) }).wait()
        }
        task.cancel()
        await task.value
        XCTAssertEqual(screen.reads, 0)
    }
}
