import CoreGraphics
import SwoopShared

/// The newest frame of one display.
struct CapturedFrame: @unchecked Sendable {
    var image: CGImage
    var displayFrame: ScreenRect
}

/// A running capture that can be asked for its newest frame.
protocol FrameSource: AnyObject, Sendable {
    /// Returns a current frame of the display showing `window`, starting capture if needed.
    func frame(for window: ScreenRect?) async throws -> CapturedFrame
    func stop() async
}

/// Decides when an unused capture should be shut down.
struct IdleTimeout: Sendable {
    var limit: Double
    private(set) var lastUse: Double

    init(limit: Double, now: Double) {
        self.limit = limit
        lastUse = now
    }

    mutating func touch(at now: Double) {
        lastUse = now
    }

    /// Seconds left before the capture counts as idle; zero or less means it does.
    func remaining(at now: Double) -> Double {
        lastUse + limit - now
    }
}

/// Keeps a capture alive while it is being used and stops it after two idle minutes.
actor FrameKeeper {
    private let source: FrameSource
    private let now: @Sendable () -> Double
    private let sleep: @Sendable (Double) async -> Void
    private var idle: IdleTimeout
    private var inFlight = 0
    private(set) var isRunning = false
    private(set) var watchdog: Task<Void, Never>?

    init(
        source: FrameSource,
        idleLimit: Double = 120,
        now: @escaping @Sendable () -> Double,
        sleep: @escaping @Sendable (Double) async -> Void
    ) {
        self.source = source
        self.now = now
        self.sleep = sleep
        idle = IdleTimeout(limit: idleLimit, now: now())
    }

    func frame(for window: ScreenRect?) async throws -> CapturedFrame {
        inFlight += 1
        isRunning = true
        defer {
            inFlight -= 1
            idle.touch(at: now())
            startWatchdog()
        }
        idle.touch(at: now())
        return try await source.frame(for: window)
    }

    func stop() async {
        watchdog?.cancel()
        watchdog = nil
        isRunning = false
        await source.stop()
    }

    /// Stops the capture if it has been idle long enough. Returns true once nothing is left to watch.
    func stopIfIdle() async -> Bool {
        guard isRunning else { return true }
        guard inFlight == 0, idle.remaining(at: now()) <= 0 else { return false }
        isRunning = false
        watchdog?.cancel()
        watchdog = nil
        await source.stop()
        return true
    }

    private func startWatchdog() {
        guard watchdog == nil, isRunning else { return }
        watchdog = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let delay = await self?.secondsUntilIdle() else { return }
                await sleep(delay)
                if Task.isCancelled { return }
                if await self?.stopIfIdle() ?? true { return }
            }
        }
    }

    private func secondsUntilIdle() -> Double {
        max(1, idle.remaining(at: now()))
    }
}
