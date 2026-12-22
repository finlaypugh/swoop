import CoreGraphics
import CoreImage
import Foundation
import SwoopShared

/// Which display a capture shows, and whether it leaves out Swoop's own windows.
struct CaptureTarget: Equatable, Sendable {
    var displayID: UInt32
    var displayFrame: ScreenRect
    /// False only when the system does not list Swoop, which should mean that it has no windows.
    var excludesSwoop: Bool

    /// True when a capture of this target will do for `wanted`.
    func covers(_ wanted: CaptureTarget) -> Bool {
        displayID == wanted.displayID && displayFrame == wanted.displayFrame && (excludesSwoop || !wanted.excludesSwoop)
    }
}

/// The capture calls `StreamFrameSource` depends on, so the rest can be tested without permission or a display.
/// Errors are `ScreenReadingError`.
protocol ScreenCapturing: Sendable {
    /// Chooses the display showing `window`, and leaves Swoop out.
    func prepare(for window: ScreenRect?) async throws -> any PreparedCapture
    /// True when any window of Swoop is on screen.
    func isSwoopOnScreen() -> Bool
}

protocol PreparedCapture: Sendable {
    var target: CaptureTarget { get }
    func start(into box: FrameBox) async throws -> any CaptureSession
}

protocol CaptureSession: Sendable {
    func stop() async
}

/// How long to wait, in seconds.
struct CaptureLimits: Sendable {
    /// For the system to answer, and again for a stream to start.
    var startUp = 5.0
    /// For the first frame, once a new stream has started.
    var firstFrame = 2.0
    /// For a running stream to confirm that its frame is current. After that it is replaced.
    var confirmation = 1.0
}

/// A stream of one display. Only the newest frame is held, in memory.
///
/// A picture is only returned when it is known to be current and to be free of Swoop's own windows.
actor StreamFrameSource: FrameSource {
    private struct Running {
        var session: any CaptureSession
        var box: FrameBox
        var target: CaptureTarget
        /// Every frame is newer than this.
        var startedAt: Double
    }

    private let capturer: any ScreenCapturing
    private let limits: CaptureLimits
    private let context = CIContext()
    private var running: Running?
    private var stopCount = 0
    private var isEndedByUser = false
    /// Finishes when the last request does. Requests take turns, so none can disturb the stream of another.
    private var lastRequest: Task<Void, Never>?
    /// Requests in progress or waiting, so that a stop can end them at once.
    private var requests: [Int: Task<CapturedFrame, Error>] = [:]
    private var requestCount = 0

    init(capturer: any ScreenCapturing = LiveCapturer(), limits: CaptureLimits = CaptureLimits()) {
        self.capturer = capturer
        self.limits = limits
    }

    func frame(for window: ScreenRect?) async throws -> CapturedFrame {
        let requested = Self.now()
        let stops = stopCount
        let previous = lastRequest
        let task = Task { () async throws -> CapturedFrame in
            // Can be cancelled while it waits. The limit is only a formality: every request ends by itself.
            if let previous { try await withTimeLimit(seconds: 300) { await previous.value } }
            return try await self.take(window, requested: requested, stops: stops)
        }
        // Holds no picture, unlike `task`.
        lastRequest = Task {
            await previous?.value
            _ = await task.result
        }
        requestCount += 1
        let number = requestCount
        requests[number] = task
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        requests[number] = nil
        guard stops == stopCount else { throw ScreenReadingError.noFrame }
        return try result.get()
    }

    func stop(endOfTask: Bool) async {
        stopCount += 1
        let old = running
        for request in requests.values { request.cancel() }
        if endOfTask { isEndedByUser = false }
        if let old { await retire(old, stops: endOfTask ? nil : stopCount) }
    }

    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    private func take(_ window: ScreenRect?, requested: Double, stops: Int) async throws -> CapturedFrame {
        // The second round is for a Swoop window that opened while the system did not list Swoop yet.
        for _ in 0..<2 {
            try checkWanted(stops)
            let capturer = self.capturer
            let prepared = try await withTimeLimit(seconds: limits.startUp) { try await capturer.prepare(for: window) }
            try checkWanted(stops)

            var current: Running
            if let running, running.box.stopReason == nil, running.target.covers(prepared.target) {
                current = running
            } else {
                current = try await start(prepared, stops: stops)
            }
            let wasSwoopOnScreen = capturer.isSwoopOnScreen()
            var isFresh = try await waitForFrame(from: current, requested: requested)
            if !isFresh, current.startedAt < requested {
                try checkWanted(stops)
                current = try await start(prepared, stops: stops)
                isFresh = try await waitForFrame(from: current, requested: requested)
            }
            try checkWanted(stops)
            guard isFresh, let buffer = current.box.freshBuffer(since: requested, startedAt: current.startedAt) else {
                let reason = current.box.stopReason ?? .noFrame
                await retire(current, stops: stops)
                throw reason
            }
            if !current.target.excludesSwoop, wasSwoopOnScreen || capturer.isSwoopOnScreen() {
                await retire(current, stops: stops)
                continue
            }
            let picture = CIImage(cvPixelBuffer: buffer)
            guard let image = context.createCGImage(picture, from: picture.extent) else {
                throw ScreenReadingError.encodingFailed
            }
            return CapturedFrame(image: image, displayFrame: current.target.displayFrame)
        }
        throw ScreenReadingError.noFrame
    }

    /// Throws when the request was cancelled or stopped, or when the user ended the capture.
    private func checkWanted(_ stops: Int) throws {
        try Task.checkCancellation()
        guard stops == stopCount else { throw ScreenReadingError.noFrame }
        if running?.box.stopReason == .stoppedByUser { isEndedByUser = true }
        if isEndedByUser { throw ScreenReadingError.stoppedByUser }
    }

    private func start(_ prepared: any PreparedCapture, stops: Int) async throws -> Running {
        if let running { await retire(running, stops: stops) }
        try checkWanted(stops)
        let box = FrameBox()
        let startedAt = Self.now()
        let session = try await withTimeLimit(seconds: limits.startUp, late: { await $0.stop() }) {
            try await prepared.start(into: box)
        }
        let started = Running(session: session, box: box, target: prepared.target, startedAt: startedAt)
        do {
            try checkWanted(stops)
        } catch {
            await retire(started, stops: stops)
            throw error
        }
        running = started
        return started
    }

    /// Stops one stream. Leaves any other alone. Remembers that the user ended it, unless `stops` is out of date: then
    /// the task it belonged to is over.
    private func retire(_ old: Running, stops: Int?) async {
        if old.box.stopReason == .stoppedByUser, stops == stopCount { isEndedByUser = true }
        if running?.box === old.box { running = nil }
        old.box.markStopped(.noFrame)
        let session = old.session
        try? await withTimeLimit(seconds: limits.startUp) { await session.stop() }
    }

    /// Returns true once the stream holds a current frame, false when it takes too long or has stopped.
    private func waitForFrame(from current: Running, requested: Double) async throws -> Bool {
        let deadline = Self.now() + (current.startedAt < requested ? limits.confirmation : limits.firstFrame)
        while true {
            if current.box.stopReason != nil { return false }
            if current.box.freshBuffer(since: requested, startedAt: current.startedAt) != nil { return true }
            guard Self.now() < deadline else { return false }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
