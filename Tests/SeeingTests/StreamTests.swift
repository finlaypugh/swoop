import CoreVideo
import ScreenCaptureKit
import SwoopShared
import XCTest
@testable import SwoopSeeing

private func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

private func makePixels(width: Int = 4) -> CVPixelBuffer? {
    var pixels: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, 4, kCVPixelFormatType_32BGRA, nil, &pixels)
    return pixels
}

private extension FrameBox {
    /// Delivers a new frame, shown just now. Its width tells which one it is.
    func show(width: Int = 4) {
        receive(.complete, pixels: makePixels(width: width), displayTime: uptime(), now: uptime())
    }
}

/// A made-up capture system. Stream number n shows frames of width n.
private final class FakeCapturer: ScreenCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var madeBoxes: [FrameBox] = []
    private var stopped: [Int] = []

    /// What the system answers to each preparation in turn; the last one repeats.
    var excludesSwoop = [true]
    private var preparations = 0
    var isSwoopShown = false
    var startDelay = 0.0
    var startFailure: ScreenReadingError?
    /// Called with each new stream, once it is up.
    var onStart: @Sendable (FrameBox, Int) -> Void = { box, number in box.show(width: number) }

    var boxes: [FrameBox] { lock.withLock { madeBoxes } }
    var stops: [Int] { lock.withLock { stopped } }

    func prepare(for window: ScreenRect?) async throws -> any PreparedCapture {
        let excludes = lock.withLock { () -> Bool in
            defer { preparations += 1 }
            return excludesSwoop[min(preparations, excludesSwoop.count - 1)]
        }
        return Prepared(owner: self, target: CaptureTarget(
            displayID: 1, displayFrame: ScreenRect(x: 0, y: 0, width: 4, height: 4), excludesSwoop: excludes))
    }

    func isSwoopOnScreen() -> Bool { isSwoopShown }

    private func start(_ box: FrameBox) async throws -> any CaptureSession {
        if startDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(startDelay * 1_000_000_000)) }
        if let startFailure { throw startFailure }
        let number = lock.withLock { () -> Int in
            madeBoxes.append(box)
            return madeBoxes.count
        }
        onStart(box, number)
        return Session(owner: self, number: number)
    }

    private struct Prepared: PreparedCapture {
        let owner: FakeCapturer
        let target: CaptureTarget
        func start(into box: FrameBox) async throws -> any CaptureSession { try await owner.start(box) }
    }

    private struct Session: CaptureSession {
        let owner: FakeCapturer
        let number: Int
        func stop() async { owner.lock.withLock { owner.stopped.append(number) } }
    }
}

final class StreamTests: XCTestCase {
    private let quick = CaptureLimits(startUp: 5, firstFrame: 0.2, confirmation: 0.1)

    private func assertThrows(
        _ expected: ScreenReadingError, line: UInt = #line, _ work: () async throws -> CapturedFrame
    ) async {
        do {
            _ = try await work()
            XCTFail("expected an error", line: line)
        } catch {
            XCTAssertEqual(error as? ScreenReadingError, expected, line: line)
        }
    }

    // MARK: Freshness

    func testOnlyAFrameConfirmedAfterTheRequestIsFresh() {
        let box = FrameBox()
        XCTAssertNil(box.freshBuffer(since: 10, startedAt: 20))
        box.receive(.complete, pixels: makePixels(), displayTime: 9, now: 11)
        XCTAssertNil(box.freshBuffer(since: 10, startedAt: 5), "shown before the request, delivered after it")
        XCTAssertNotNil(box.freshBuffer(since: 10, startedAt: 10), "the stream is newer than the request")
        box.receive(.idle, pixels: nil, displayTime: nil, now: 12)
        XCTAssertNotNil(box.freshBuffer(since: 10, startedAt: 5))
        XCTAssertNil(box.freshBuffer(since: 13, startedAt: 5))
        box.receive(.blank, pixels: nil, displayTime: nil, now: 14)
        XCTAssertNil(box.freshBuffer(since: 13, startedAt: 5))
    }

    func testStoppedStreamHasNoFrameAndKeepsItsFirstReason() {
        let box = FrameBox()
        box.show()
        box.markStopped(.stoppedByUser)
        box.markStopped(.noFrame)
        box.show()
        XCTAssertNil(box.freshBuffer(since: 0, startedAt: 1))
        XCTAssertEqual(box.stopReason, .stoppedByUser)
    }

    func testCaptureErrorsAreTranslated() {
        func reason(_ code: SCStreamError.Code) -> ScreenReadingError {
            CaptureFailure.reason(for: NSError(domain: SCStreamErrorDomain, code: code.rawValue))
        }
        XCTAssertEqual(reason(.userDeclined), .screenRecordingNotAllowed)
        XCTAssertEqual(reason(.userStopped), .stoppedByUser)
        XCTAssertEqual(reason(.noDisplayList), .noDisplay)
        XCTAssertEqual(reason(.internalError), .noFrame)
        XCTAssertEqual(CaptureFailure.reason(for: CancellationError()), .noFrame)
    }

    // MARK: Requests

    func testRunningStreamIsReusedWhenItConfirmsItsFrame() async throws {
        let capturer = FakeCapturer()
        let source = StreamFrameSource(capturer: capturer, limits: CaptureLimits(confirmation: 10))
        _ = try await source.frame(for: nil)
        let second = Task { try await source.frame(for: nil) }
        try await Task.sleep(nanoseconds: 50_000_000)
        capturer.boxes[0].show(width: 9)
        let width = try await second.value.image.width
        XCTAssertEqual(width, 9)
        XCTAssertEqual(capturer.boxes.count, 1)
        await source.stop(endOfTask: true)
        XCTAssertEqual(capturer.stops, [1])
    }

    func testOldFrameIsNeverReturned() async throws {
        let capturer = FakeCapturer()
        let source = StreamFrameSource(capturer: capturer, limits: quick)
        _ = try await source.frame(for: nil)
        // The first stream stays silent, so it is replaced.
        let width = try await source.frame(for: nil).image.width
        XCTAssertEqual(width, 2)
        XCTAssertEqual(capturer.stops, [1])
        // And when the new one is silent too, there is no picture.
        capturer.onStart = { _, _ in }
        await assertThrows(.noFrame) { try await source.frame(for: nil) }
        XCTAssertEqual(capturer.stops, [1, 2, 3])
    }

    func testOverlappingFirstRequestsShareOneStream() async throws {
        let capturer = FakeCapturer()
        capturer.startDelay = 0.05
        let source = StreamFrameSource(capturer: capturer, limits: CaptureLimits(confirmation: 10))
        // Keeps confirming, as a real stream does.
        capturer.onStart = { box, _ in
            Task {
                while box.stopReason == nil {
                    box.show()
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
            }
        }
        async let first = source.frame(for: nil)
        async let second = source.frame(for: nil)
        _ = try await (first, second)
        XCTAssertEqual(capturer.boxes.count, 1)
        await source.stop(endOfTask: true)
    }

    func testStopDuringStartUpEndsTheRequestAndTheStream() async {
        let capturer = FakeCapturer()
        let source = StreamFrameSource(capturer: capturer, limits: quick)
        capturer.onStart = { box, _ in
            box.show()
            Task { await source.stop(endOfTask: true) }
            // The stop is handled before the start returns.
            Thread.sleep(forTimeInterval: 0.1)
        }
        await assertThrows(.noFrame) { try await source.frame(for: nil) }
        XCTAssertEqual(capturer.stops, [1])
    }

    func testStopWhileWaitingForAFrameEndsTheRequest() async {
        let capturer = FakeCapturer()
        capturer.onStart = { _, _ in }
        let source = StreamFrameSource(capturer: capturer, limits: CaptureLimits(firstFrame: 60))
        let request = Task { try await source.frame(for: nil) }
        await eventually { capturer.boxes.count == 1 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        await source.stop(endOfTask: true)
        await assertThrows(.noFrame) { try await request.value }
        XCTAssertEqual(capturer.stops, [1])
        XCTAssertEqual(capturer.boxes.count, 1)
    }

    func testStartUpThatHangsIsGivenUpAndItsLateStreamStopped() async {
        let capturer = FakeCapturer()
        capturer.startDelay = 0.5
        let source = StreamFrameSource(
            capturer: capturer, limits: CaptureLimits(startUp: 0.05, firstFrame: 0.1, confirmation: 0.1))
        await assertThrows(.noFrame) { try await source.frame(for: nil) }
        await eventually { capturer.stops == [1] }
    }

    func testCancellationEndsARequest() async {
        let capturer = FakeCapturer()
        capturer.onStart = { _, _ in }
        let source = StreamFrameSource(capturer: capturer, limits: CaptureLimits(firstFrame: 60))
        let request = Task { try await source.frame(for: nil) }
        await eventually { capturer.boxes.count == 1 }
        request.cancel()
        do {
            _ = try await request.value
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        await source.stop(endOfTask: true)
    }

    func testFailureToStartKeepsItsReason() async {
        let capturer = FakeCapturer()
        capturer.startFailure = .screenRecordingNotAllowed
        let source = StreamFrameSource(capturer: capturer, limits: quick)
        await assertThrows(.screenRecordingNotAllowed) { try await source.frame(for: nil) }
    }

    func testCaptureEndedByTheUserStaysOffUntilTheTaskEnds() async throws {
        let capturer = FakeCapturer()
        let source = StreamFrameSource(capturer: capturer, limits: quick)
        _ = try await source.frame(for: nil)
        capturer.boxes[0].markStopped(.stoppedByUser)
        await assertThrows(.stoppedByUser) { try await source.frame(for: nil) }
        await source.stop(endOfTask: false)
        await assertThrows(.stoppedByUser) { try await source.frame(for: nil) }
        XCTAssertEqual(capturer.boxes.count, 1)
        await source.stop(endOfTask: true)
        _ = try await source.frame(for: nil)
        XCTAssertEqual(capturer.boxes.count, 2)
        await source.stop(endOfTask: true)
    }

    // MARK: Swoop's own windows

    func testPictureThatMayShowSwoopIsNeverReturned() async {
        let capturer = FakeCapturer()
        capturer.excludesSwoop = [false]
        capturer.isSwoopShown = true
        let source = StreamFrameSource(capturer: capturer, limits: quick)
        await assertThrows(.noFrame) { try await source.frame(for: nil) }
        XCTAssertEqual(capturer.stops, [1, 2])
    }

    func testSwoopWindowThatOpensDuringTheRequestIsLeftOutOfANewPicture() async throws {
        let capturer = FakeCapturer()
        capturer.excludesSwoop = [false, true]
        capturer.onStart = { [unowned capturer] box, number in
            box.show(width: number)
            capturer.isSwoopShown = true
        }
        let source = StreamFrameSource(capturer: capturer, limits: quick)
        let width = try await source.frame(for: nil).image.width
        XCTAssertEqual(width, 2)
        XCTAssertEqual(capturer.stops, [1])
        await source.stop(endOfTask: true)
    }

    func testStreamThatShowsSwoopIsReplacedOnceSwoopIsListed() async throws {
        let capturer = FakeCapturer()
        capturer.excludesSwoop = [false, true]
        let source = StreamFrameSource(capturer: capturer, limits: CaptureLimits(confirmation: 10))
        _ = try await source.frame(for: nil)
        let width = try await source.frame(for: nil).image.width
        XCTAssertEqual(width, 2)
        await source.stop(endOfTask: true)
        XCTAssertEqual(capturer.stops, [1, 2])
    }

    func testSwoopIsRecognised() {
        func isSwoop(_ processID: Int32, _ bundleID: String, own: String?) -> Bool {
            LiveCapturer.isSwoop(processID: processID, bundleID: bundleID, ownProcessID: 7, ownBundleID: own)
        }
        XCTAssertTrue(isSwoop(7, "", own: nil))
        XCTAssertTrue(isSwoop(8, "org.example.swoop", own: "org.example.swoop"))
        XCTAssertFalse(isSwoop(8, "org.example.player", own: "org.example.swoop"))
        XCTAssertFalse(isSwoop(8, "", own: ""))
    }
}
