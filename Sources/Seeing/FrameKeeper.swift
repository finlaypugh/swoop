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
    /// Stops the capture and gives up any request in progress. A capture that the user ended stays off until this is
    /// called with `endOfTask`.
    func stop(endOfTask: Bool) async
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
    /// Changes with every `stop`. A request that holds an older one must not start or keep a capture.
    private(set) var ticket = 0
    private(set) var isRunning = false
    /// An idle stop on its way to the source. A new request waits for it, so that it cannot hit the new capture.
    private var idleStop: Task<Void, Never>?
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

    /// `ticket` is the one the caller read before it began; without one, the request begins now.
    func frame(for window: ScreenRect?, ticket requested: Int? = nil) async throws -> CapturedFrame {
        let mine = requested ?? ticket
        guard mine == ticket else { throw ScreenReadingError.noFrame }
        inFlight += 1
        isRunning = true
        idle.touch(at: now())
        let result: Result<CapturedFrame, Error>
        do {
            await idleStop?.value
            guard mine == ticket else { throw ScreenReadingError.noFrame }
            result = .success(try await source.frame(for: window))
        } catch {
            result = .failure(error)
        }
        inFlight -= 1
        idle.touch(at: now())
        guard mine == ticket else {
            // The stop may have reached the source before this request did. A newer request keeps its own watch.
            if !isRunning { await source.stop(endOfTask: true) }
            throw ScreenReadingError.noFrame
        }
        startWatchdog()
        return try result.get()
    }

    func stop() async {
        ticket += 1
        watchdog?.cancel()
        watchdog = nil
        isRunning = false
        await source.stop(endOfTask: true)
    }

    /// Stops the capture if it has been idle long enough. Returns true once nothing is left to watch.
    func stopIfIdle() async -> Bool {
        guard isRunning else { return true }
        guard inFlight == 0, idle.remaining(at: now()) <= 0 else { return false }
        isRunning = false
        watchdog?.cancel()
        watchdog = nil
        let stopping = Task { [source] in await source.stop(endOfTask: false) }
        idleStop = stopping
        await stopping.value
        idleStop = nil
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
