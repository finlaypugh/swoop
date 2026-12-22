import ApplicationServices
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
    private(set) var readProcesses: [Int32] = []
    private(set) var deadlines: [Double] = []
    /// Runs during each read, on the thread that would block.
    var duringRead: (@Sendable (_ isCancelled: @Sendable () -> Bool) -> Void)?
    /// Runs before each answer about the front app.
    var beforeFrontApp: (@Sendable () async -> Void)?

    func frontApp() async -> FrontApp? {
        await beforeFrontApp?()
        return app
    }

    func readWindow(
        processID: Int32, deadline: Double, isCancelled: @escaping @Sendable () -> Bool
    ) -> WindowContents {
        reads += 1
        readProcesses.append(processID)
        deadlines.append(deadline)
        duringRead?(isCancelled)
        return contents
    }

    func windowFrame(processID: Int32) -> ScreenRect? { window }
}

private final class FakeSource: FrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var stops: [Bool] = []
    private var windows: [ScreenRect?] = []
    var failure: ScreenReadingError?
    /// Runs while a frame is being made.
    var duringFrame: (@Sendable () async -> Void)?

    var requestedWindows: [ScreenRect?] { lock.withLock { windows } }
    var frameCount: Int { lock.withLock { starts } }
    var stopCount: Int { stopKinds.count }
    /// For each stop, whether it was the end of the task.
    var stopKinds: [Bool] { lock.withLock { stops } }
    /// Runs before a stop is done.
    var duringStop: (@Sendable () async -> Void)?

    func frame(for window: ScreenRect?) async throws -> CapturedFrame {
        lock.withLock {
            starts += 1
            windows.append(window)
        }
        await duringFrame?()
        if let failure { throw failure }
        guard let image = makeImage(width: 1600, height: 1000) else { throw ScreenReadingError.noFrame }
        return CapturedFrame(image: image, displayFrame: ScreenRect(x: 0, y: 0, width: 800, height: 500))
    }

    func stop(endOfTask: Bool) async {
        await duringStop?()
        lock.withLock { stops.append(endOfTask) }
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
        let button = UIElement(
            id: 1, role: "AXButton", label: "Play", frame: ScreenRect(x: 0, y: 0, width: 9, height: 9), isSecure: false)
        system.contents.elements = [button]
        system.contents.focused = button
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertEqual(snapshot.app, AppInfo(bundleID: "org.example.player", name: "Player"))
        XCTAssertEqual(snapshot.windowTitle, "Library")
        XCTAssertEqual(snapshot.elements, [button])
        XCTAssertEqual(snapshot.focused, button)
        XCTAssertTrue(snapshot.isSecureInputActive)
        XCTAssertTrue(snapshot.isAccessibilityAvailable)
        XCTAssertTrue(snapshot.isComplete)
    }

    func testSnapshotWithoutAccessibilityReadsNothing() async {
        let system = FakeSystem()
        system.isAccessibilityAllowed = false
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertFalse(snapshot.isAccessibilityAvailable)
        XCTAssertFalse(snapshot.isComplete)
        XCTAssertEqual(snapshot.app?.name, "Player")
        XCTAssertNil(snapshot.windowTitle)
        XCTAssertEqual(system.reads, 0)
        XCTAssertTrue(ImageNeed.isNeeded(for: snapshot))
    }

    func testSnapshotNeverReadsSwoopItself() async {
        let system = FakeSystem()
        system.app = FrontApp(processID: 1, bundleID: "org.example.swoop", name: "Swoop")
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertEqual(system.reads, 0)
        XCTAssertFalse(snapshot.isComplete)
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
        XCTAssertEqual(source.requestedWindows, [system.window])
        await reader.stop()
        XCTAssertEqual(source.stopKinds, [true])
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
        // The watchdog may already be done, so wait for what it does.
        await eventually { source.stopCount == 1 }
        XCTAssertEqual(clock.now, 120)
        XCTAssertEqual(source.stopKinds, [false])
        let running = await keeper.isRunning
        XCTAssertFalse(running)
    }

    func testCaptureUsedInTheLastTwoMinutesIsKeptAndRestartsAfterStopping() async throws {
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
        let many = (1...5).map { UIElement(id: $0, role: "AXButton", label: "b\($0)", frame: frame, isSecure: false) }
        XCTAssertFalse(isImageNeeded(many))
        var few = many
        few[0].label = ""
        XCTAssertTrue(isImageNeeded(few))
        few[0] = UIElement(id: 1, role: "AXButton", label: "", value: "on", frame: frame, isSecure: false)
        XCTAssertFalse(isImageNeeded(few))
        few[0].isEnabled = false
        XCTAssertTrue(isImageNeeded(few))
        XCTAssertTrue(isImageNeeded(many, isAvailable: false))
        XCTAssertTrue(isImageNeeded(many, isComplete: false))
    }

    func testImageNeededWhenAWebPageIsMissing() {
        let toolbar = (1...6).map {
            UIElement(
                id: $0, role: "AXButton", label: "b\($0)", frame: ScreenRect(x: 0, y: 0, width: 9, height: 9),
                isSecure: false)
        }
        let page = UIElement(
            id: 7, role: "AXWebArea", label: "Sample", frame: ScreenRect(x: 0, y: 100, width: 500, height: 500),
            isSecure: false)
        let link = UIElement(
            id: 8, role: "AXLink", label: "News", frame: ScreenRect(x: 10, y: 110, width: 50, height: 10),
            isSecure: false)
        XCTAssertTrue(isImageNeeded(toolbar, bundleID: "com.google.Chrome.beta"))
        XCTAssertFalse(isImageNeeded(toolbar, bundleID: "org.example.player"))
        XCTAssertTrue(isImageNeeded(toolbar + [page], bundleID: "org.example.browser"))
        XCTAssertFalse(isImageNeeded(toolbar + [page, link], bundleID: "com.google.Chrome"))
    }

    private func isImageNeeded(
        _ elements: [UIElement], bundleID: String = "org.example.player", isAvailable: Bool = true,
        isComplete: Bool = true
    ) -> Bool {
        ImageNeed.isNeeded(for: ScreenSnapshot(
            app: AppInfo(bundleID: bundleID, name: "Sample"), elements: elements,
            isAccessibilityAvailable: isAvailable, isSecureInputActive: false, isComplete: isComplete))
    }

    // MARK: Snapshots

    func testIncompleteReadIsReportedAndAsksForAnImage() async {
        let system = FakeSystem()
        system.contents.isComplete = false
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertTrue(snapshot.isAccessibilityAvailable)
        XCTAssertFalse(snapshot.isComplete)
        XCTAssertNil(snapshot.focused)
        XCTAssertTrue(ImageNeed.isNeeded(for: snapshot))
    }

    func testMissingWebPageMakesTheSnapshotIncomplete() async {
        let system = FakeSystem()
        system.app?.bundleID = "com.google.Chrome"
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertFalse(snapshot.isComplete)
    }

    func testSecureInputTurnedOnDuringTheReadIsReported() async {
        let system = FakeSystem()
        system.duringRead = { [unowned system] _ in system.isSecureInputActive = true }
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertTrue(snapshot.isSecureInputActive)
    }

    func testAppChangeDuringTheReadIsReadAgain() async {
        let system = FakeSystem()
        system.duringRead = { [unowned system] _ in
            system.app = FrontApp(processID: 3, bundleID: "org.example.notes", name: "Notes")
        }
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertEqual(system.reads, 2)
        XCTAssertEqual(system.readProcesses, [2, 3])
        XCTAssertEqual(system.deadlines.count, 2)
        XCTAssertEqual(system.deadlines.first, system.deadlines.last)
        XCTAssertEqual(snapshot.app?.name, "Notes")
        XCTAssertEqual(snapshot.windowTitle, "Library")
    }

    func testAppThatKeepsChangingGivesNoElements() async {
        let system = FakeSystem()
        system.contents.elements = [UIElement(
            id: 1, role: "AXButton", label: "Play", frame: ScreenRect(x: 0, y: 0, width: 9, height: 9), isSecure: false)]
        system.duringRead = { [unowned system] _ in system.app?.processID += 1 }
        let snapshot = await ScreenReader(system: system, source: FakeSource()).snapshot()
        XCTAssertEqual(system.reads, 2)
        XCTAssertTrue(snapshot.elements.isEmpty)
        XCTAssertFalse(snapshot.isComplete)
    }

    func testCancellationReachesABlockedReadAndStopDoesNotWaitForIt() async {
        let system = FakeSystem()
        let started = Flag()
        system.duringRead = { isCancelled in
            started.set()
            let giveUp = Date().addingTimeInterval(20)
            while !isCancelled(), Date() < giveUp { Thread.sleep(forTimeInterval: 0.005) }
        }
        let reader = ScreenReader(system: system, source: FakeSource())
        let begin = Date()
        let task = Task { await reader.snapshot() }
        await eventually { started.isSet }
        await reader.stop()
        task.cancel()
        _ = await task.value
        XCTAssertLessThan(Date().timeIntervalSince(begin), 15)
    }

    // MARK: Images

    func testImageWithSwoopOrNothingInFrontShowsTheWholeDisplay() async throws {
        let system = FakeSystem()
        system.window = ScreenRect(x: 100, y: 100, width: 300, height: 200)
        let source = FakeSource()
        let reader = ScreenReader(system: system, source: source)
        for app in [FrontApp(processID: 1, bundleID: "org.example.swoop", name: "Swoop"), nil] {
            system.app = app
            let image = try await reader.image()
            XCTAssertEqual(image.screenFrame, ScreenRect(x: 0, y: 0, width: 800, height: 500))
        }
        XCTAssertEqual(source.requestedWindows, [nil, nil])
        await reader.stop()
    }

    func testStopWhileLookingForTheFrontAppStartsNoCapture() async {
        let system = FakeSystem()
        let source = FakeSource()
        let reader = ScreenReader(system: system, source: source)
        system.beforeFrontApp = { await reader.stop() }
        do {
            _ = try await reader.image()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScreenReadingError, .noFrame)
        }
        system.beforeFrontApp = nil
        XCTAssertEqual(source.frameCount, 0)
    }

    func testStopDuringARequestAlsoStopsACaptureThatCameUpLater() async {
        let source = FakeSource()
        let keeper = FrameKeeper(source: source, now: { 0 }, sleep: { _ in })
        source.duringFrame = { await keeper.stop() }
        do {
            _ = try await keeper.frame(for: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScreenReadingError, .noFrame)
        }
        source.duringFrame = nil
        XCTAssertEqual(source.stopCount, 2)
        let running = await keeper.isRunning
        XCTAssertFalse(running)
    }

    func testCaptureIsWatchedAgainAfterARestartAndAfterAFailure() async throws {
        let clock = FakeClock()
        let source = FakeSource()
        let keeper = FrameKeeper(source: source, now: { clock.now }, sleep: { clock.advance($0) })
        _ = try await keeper.frame(for: nil)
        await eventually { source.stopCount == 1 }
        _ = try await keeper.frame(for: nil)
        await eventually { source.stopCount == 2 }
        source.failure = .noFrame
        _ = try? await keeper.frame(for: nil)
        await eventually { source.stopCount == 3 }
        XCTAssertEqual(source.stopKinds, [false, false, false])
    }

    func testOldRequestThatEndsLateLeavesTheNewerCaptureAlone() async throws {
        let source = FakeSource()
        let keeper = FrameKeeper(source: source, now: { 0 }, sleep: { _ in
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
        })
        let gate = Gate()
        gate.close()
        source.duringFrame = { await gate.pass() }
        let old = Task { try await keeper.frame(for: nil) }
        await eventually { gate.arrivalCount == 1 }
        await keeper.stop()
        source.duringFrame = nil
        _ = try await keeper.frame(for: nil)
        gate.open()
        do {
            _ = try await old.value
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScreenReadingError, .noFrame)
        }
        XCTAssertEqual(source.stopCount, 1)
        let running = await keeper.isRunning
        XCTAssertTrue(running)
        await keeper.stop()
    }

    func testRequestDuringAnIdleStopWaitsForIt() async throws {
        let clock = FakeClock()
        let source = FakeSource()
        let keeper = FrameKeeper(source: source, now: { clock.now }, sleep: { _ in
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
        })
        _ = try await keeper.frame(for: nil)
        clock.advance(120)
        let gate = Gate()
        gate.close()
        source.duringStop = { await gate.pass() }
        let idle = Task { await keeper.stopIfIdle() }
        await eventually { gate.arrivalCount == 1 }
        // Notes how many stops were done when the new request reached the source.
        let sawStop = Flag()
        source.duringFrame = { [unowned source] in
            if source.stopCount == 1 { sawStop.set() }
        }
        let request = Task { try await keeper.frame(for: nil) }
        while await !keeper.isRunning { await Task.yield() }
        gate.open()
        _ = try await request.value
        _ = await idle.value
        XCTAssertTrue(sawStop.isSet)
        source.duringFrame = nil
        source.duringStop = nil
        await keeper.stop()
    }

    func testCaptureIsNotIdleDuringARequest() async throws {
        let clock = FakeClock()
        let source = FakeSource()
        let keeper = FrameKeeper(source: source, now: { clock.now }, sleep: { _ in
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
        })
        let stoppedEarly = Flag()
        source.duringFrame = {
            clock.advance(500)
            if await keeper.stopIfIdle() { stoppedEarly.set() }
        }
        _ = try await keeper.frame(for: nil)
        source.duringFrame = nil
        XCTAssertFalse(stoppedEarly.isSet)
        XCTAssertEqual(source.stopCount, 0)
        await keeper.stop()
    }

    func testPermissionChecksAgreeWithTheSystem() {
        // Only the status checks: the request functions would prompt.
        XCTAssertEqual(ScreenPermissions.hasAccessibility, AXIsProcessTrusted())
        XCTAssertEqual(ScreenPermissions.hasScreenRecording, CGPreflightScreenCaptureAccess())
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Waits until the condition holds, for at most ten seconds.
func eventually(_ condition: () -> Bool) async {
    for _ in 0..<2000 where !condition() {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    XCTAssertTrue(condition())
}
