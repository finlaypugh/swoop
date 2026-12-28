import XCTest
import SwoopSeeing
import SwoopShared
@testable import Swoop

/// A screen that counts how often it is read, and can bring another window to the front.
private final class StampedScreen: WindowStamping, @unchecked Sendable {
    private let lock = NSLock()
    private var readCount = 0
    private var stampCount = 0
    private var stopCount = 0
    private var title = "One"
    private var imageCount = 0
    private var isHolding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    var reads: Int { lock.withLock { readCount } }
    var stamps: Int { lock.withLock { stampCount } }
    var stops: Int { lock.withLock { stopCount } }
    var images: Int { lock.withLock { imageCount } }
    func changeWindow() { lock.withLock { title = "Two" } }
    /// From now on a reading does not finish until `release`.
    func hold() { lock.withLock { isHolding = true } }

    func release() {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            isHolding = false
            defer { held = [] }
            return held
        }
        for continuation in waiting { continuation.resume() }
    }

    private var current: ScreenSnapshot {
        ScreenSnapshot(
            app: AppInfo(bundleID: "com.apple.mail", name: "Mail"), isAccessibilityAvailable: true,
            isSecureInputActive: false, isComplete: true)
    }

    func snapshot() async -> ScreenSnapshot {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isFree: Bool = lock.withLock {
                readCount += 1
                if isHolding { held.append(continuation) }
                return !isHolding
            }
            if isFree { continuation.resume() }
        }
        return current
    }

    func glance() async -> ScreenSnapshot { current }
    func image() async throws -> ScreenImage {
        lock.withLock { imageCount += 1 }
        throw CancellationError()
    }
    func stop() async { lock.withLock { stopCount += 1 } }

    func windowStamp() async -> WindowStamp? {
        lock.withLock {
            stampCount += 1
            return WindowStamp(
                bundleID: "com.apple.mail", title: title, frame: ScreenRect(x: 0, y: 0, width: 100, height: 100))
        }
    }
}

@MainActor
final class PreparedLookTests: XCTestCase {
    /// A recording whose reading of the screen has finished.
    private func record(_ harness: Harness, _ screen: StampedScreen) async {
        harness.coordinator.voiceBegan()
        await harness.until { screen.stamps == 2 }
    }

    func testAnUnchangedWindowIsNotReadTwice() async {
        let screen = StampedScreen()
        let harness = Harness(screen: screen)
        await record(harness, screen)
        await harness.run("start the music")
        XCTAssertEqual(harness.model.requests.count, 1)
        XCTAssertEqual(screen.reads, 1)
    }

    func testAnotherWindowIsReadAgain() async {
        let screen = StampedScreen()
        let harness = Harness(screen: screen)
        await record(harness, screen)
        screen.changeWindow()
        await harness.run("start the music")
        XCTAssertEqual(screen.reads, 2)
    }

    func testAnOldReadingIsNotUsed() async {
        let screen = StampedScreen()
        let clock = FakeClock()
        let harness = Harness(now: { clock.now }, screen: screen)
        await record(harness, screen)
        clock.advance(.seconds(3))
        await harness.run("start the music")
        XCTAssertEqual(screen.reads, 2)
    }

    func testAReadingFromBeforeAnOpenIsNotUsed() async {
        let screen = StampedScreen()
        let harness = Harness(screen: screen)
        await record(harness, screen)
        harness.coordinator.voiceHeard("open Chrome and")
        await harness.until { harness.hands.performed == [.openApp(name: "Chrome")] }
        await harness.run("open Chrome and tell me a joke")
        XCTAssertEqual(screen.reads, 2)
    }

    func testStoppingDuringTheFirstReadingStartsNoCapture() async {
        let screen = StampedScreen()
        screen.hold()
        let harness = Harness(screen: screen)
        harness.coordinator.voiceBegan()
        await harness.until { screen.reads == 1 }
        harness.coordinator.submit("start the music")
        try? await Task.sleep(for: .milliseconds(50))
        harness.coordinator.stop()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(screen.stops, 0, "the capture is stopped only once nothing can start it again")
        screen.release()
        await harness.until { screen.stops == 1 }
        XCTAssertEqual(screen.images, 0)
    }

    func testADroppedRecordingSendsNothingAndStopsTheCapture() async {
        let screen = StampedScreen()
        let harness = Harness(screen: screen)
        await record(harness, screen)
        harness.coordinator.voiceEnded(unsent: nil)
        await harness.until { screen.stops == 1 }
        XCTAssertEqual(harness.model.requests.count, 0)
    }
}
