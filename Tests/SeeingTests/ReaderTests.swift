import SwoopShared
import XCTest
@testable import SwoopSeeing

private final class FakeSystem: ScreenSystem, @unchecked Sendable {
    var isAccessibilityAllowed = true
    var isScreenRecordingAllowed = true
    var isSecureInputActive = false
    let ownProcessID: Int32 = 1
    var app: FrontApp? = FrontApp(processID: 2, bundleID: "org.example.player", name: "Player")
    var contents = WindowContents(title: "Library")
    var window: ScreenRect?
    private(set) var reads = 0

    func frontApp() async -> FrontApp? { app }

    func readWindow(processID: Int32) -> WindowContents {
        reads += 1
        return contents
    }

    func windowFrame(processID: Int32) -> ScreenRect? { window }
}

private final class FakeSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var stops = 0
    var failure: ScreenReadingError?

    var frameCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }

    func frame(for window: ScreenRect?) async throws -> CapturedFrame {
        lock.withLock { starts += 1 }
        if let failure { throw failure }
        guard let image = makeImage(width: 1600, height: 1000) else { throw ScreenReadingError.noFrame }
        return CapturedFrame(image: image, displayFrame: ScreenRect(x: 0, y: 0, width: 800, height: 500))
    }

    func stop() async {
        lock.withLock { stops += 1 }
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 0.0

    var now: Double { lock.withLock { time } }

    func advance(_ seconds: Double) {
        lock.withLock { time += seconds }
    }
}

final class ReaderTests: XCTestCase {
    func testSnapshotCarriesAppWindowAndSecureInput() async {
        let system = FakeSystem()
        system.isSecureInputActive = true
        let button = UIElement(id: 1, role: "AXButton", label: "Play", frame: ScreenRect(x: 0, y: 0, width: 9, height: 9))
        system.contents.elements = [button]
        system.contents.focused = button
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertEqual(snapshot.app, AppInfo(bundleID: "org.example.player", name: "Player"))
        XCTAssertEqual(snapshot.windowTitle, "Library")
        XCTAssertEqual(snapshot.elements, [button])
        XCTAssertEqual(snapshot.focused, button)
        XCTAssertTrue(snapshot.isSecureInputActive)
        XCTAssertTrue(snapshot.isAccessibilityAvailable)
    }

    func testSnapshotWithoutAccessibilityReadsNothing() async {
        let system = FakeSystem()
        system.isAccessibilityAllowed = false
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertFalse(snapshot.isAccessibilityAvailable)
        XCTAssertEqual(snapshot.app?.name, "Player")
        XCTAssertNil(snapshot.windowTitle)
        XCTAssertEqual(system.reads, 0)
        XCTAssertTrue(ImageNeed.isNeeded(for: snapshot))
    }

    func testSnapshotNeverReadsSwoopItself() async {
        let system = FakeSystem()
        system.app = FrontApp(processID: 1, bundleID: "org.example.swoop", name: "Swoop")
        _ = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertEqual(system.reads, 0)
    }

    func testImageIsCroppedToTheFrontWindow() async throws {
        let system = FakeSystem()
        system.window = ScreenRect(x: 100, y: 100, width: 300, height: 200)
        let source = FakeSource()
        let reader = ScreenReader(system: system, source: source)
        let image = try await reader.image()
        XCTAssertEqual(image.pixelWidth, 600)
        XCTAssertEqual(image.pixelHeight, 400)
        XCTAssertEqual(image.screenFrame, system.window)
        await reader.stop()
        XCTAssertEqual(source.stopCount, 1)
    }

    func testImageWithoutScreenRecordingStartsNoCapture() async {
        let system = FakeSystem()
        system.isScreenRecordingAllowed = false
        let source = FakeSource()
        do {
            _ = try await ScreenReader(system: system, source: source).image()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScreenReadingError, .screenRecordingNotAllowed)
        }
        XCTAssertEqual(source.frameCount, 0)
    }

    func testCaptureStopsAfterTwoIdleMinutes() async throws {
        let clock = FakeClock()
        let source = FakeSource()
        // Each sleep of the watchdog moves the clock forward instead of waiting.
        let keeper = FrameKeeper(source: source, now: { clock.now }, sleep: { clock.advance($0) })
        _ = try await keeper.frame(for: nil)
        let watchdog = await keeper.watchdog
        await watchdog?.value
        XCTAssertEqual(clock.now, 120)
        XCTAssertEqual(source.stopCount, 1)
        let running = await keeper.isRunning
        XCTAssertFalse(running)
    }

    func testCaptureInUseIsKeptAndRestartsAfterStopping() async throws {
        let clock = FakeClock()
        let source = FakeSource()
        let keeper = FrameKeeper(source: source, now: { clock.now }, sleep: { _ in
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
        })
        _ = try await keeper.frame(for: nil)
        clock.advance(119)
        let early = await keeper.stopIfIdle()
        XCTAssertFalse(early)
        XCTAssertEqual(source.stopCount, 0)
        clock.advance(1)
        let late = await keeper.stopIfIdle()
        XCTAssertTrue(late)
        XCTAssertEqual(source.stopCount, 1)
        _ = try await keeper.frame(for: nil)
        XCTAssertEqual(source.frameCount, 2)
        await keeper.stop()
        XCTAssertEqual(source.stopCount, 2)
    }

    func testCaptureFailureReachesTheCaller() async {
        let source = FakeSource()
        source.failure = .noDisplay
        let reader = ScreenReader(system: FakeSystem(), source: source)
        do {
            _ = try await reader.image()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScreenReadingError, .noDisplay)
        }
        await reader.stop()
    }

    func testIdleTimeoutCountsFromTheLastUse() {
        var idle = IdleTimeout(limit: 120, now: 10)
        XCTAssertEqual(idle.remaining(at: 70), 60)
        idle.touch(at: 100)
        XCTAssertEqual(idle.remaining(at: 220), 0)
    }

    func testImageNeededOnlyWhenTheListIsSparse() {
        let frame = ScreenRect(x: 0, y: 0, width: 9, height: 9)
        let many = (1...5).map { UIElement(id: $0, role: "AXButton", label: "b\($0)", frame: frame) }
        XCTAssertFalse(ImageNeed.isNeeded(for: ScreenSnapshot(elements: many)))
        var few = many
        few[0].label = ""
        XCTAssertTrue(ImageNeed.isNeeded(for: ScreenSnapshot(elements: few)))
        few[0].value = "on"
        XCTAssertFalse(ImageNeed.isNeeded(for: ScreenSnapshot(elements: few)))
    }

    func testPermissionChecksDoNotPrompt() {
        // Only the status checks: the request functions would prompt.
        _ = ScreenPermissions.hasAccessibility
        _ = ScreenPermissions.hasScreenRecording
    }
}
