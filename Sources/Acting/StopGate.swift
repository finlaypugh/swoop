import os

/// Decides whether Swoop may act.
///
/// It starts closed. Only `InputPerformer.begin` opens it, and only while an `InterruptMonitor` is watching. Any stop
/// or pause closes it again, and everything that was started or queued before that stays dead, also after a reopening.
public final class StopGate: Sendable {
    public enum State: Equatable, Sendable {
        /// Not opened yet, or monitoring has ended.
        case closed
        case open
        case paused
        case stopped
    }

    /// A moment in the history of stops. Opening with a mark fails if there was a stop after it.
    public struct Mark: Equatable, Sendable {
        fileprivate let stops: Int
    }

    /// Permission to act until the next stop, pause or opening.
    struct Pass: Equatable, Sendable {
        fileprivate let generation: Int
    }

    private struct Monitor: Sendable {
        let id: Int
        let isAlive: @Sendable () -> Bool
    }

    private struct Box: Sendable {
        var state = State.closed
        var generation = 0
        var stops = 0
        var lastStop = 0
        var monitor: Monitor?
        var lastMonitorID = 0

        mutating func close(as newState: State) {
            state = newState
            generation += 1
            stops += 1
            lastStop = generation
        }
    }

    private let box = OSAllocatedUnfairLock(initialState: Box())

    public init() {}

    public var state: State { box.withLock { $0.state } }

    /// Now. Take it as early as possible: when the user starts a request, or when a question or Resume button appears.
    public var mark: Mark { box.withLock { Mark(stops: $0.stops) } }

    /// Refuse everything until the next task.
    public func stop() {
        box.withLock { $0.close(as: .stopped) }
    }

    /// Refuse everything until the user resumes. Never downgrades a stop. Returns true if the gate was open.
    @discardableResult
    public func pause() -> Bool {
        box.withLock {
            $0.generation += 1
            guard $0.state == .open else { return false }
            $0.state = .paused
            return true
        }
    }

    /// Opens the gate and ends every earlier pass. Pauses since the mark are forgiven, stops are not.
    func open(since mark: Mark) throws -> Pass {
        // Outside the lock: a monitor that finds itself dead closes this gate.
        guard let monitor = box.withLock({ $0.monitor }), monitor.isAlive() else { throw ActingError.notMonitoring }
        return try box.withLock {
            guard $0.monitor?.id == monitor.id else { throw ActingError.notMonitoring }
            guard $0.stops == mark.stops else { throw ActingError.stopped }
            $0.state = .open
            $0.generation += 1
            return Pass(generation: $0.generation)
        }
    }

    func validate(_ pass: Pass) throws {
        let now = box.withLock { $0 }
        switch now.state {
        case .closed: throw ActingError.notMonitoring
        case .paused: throw ActingError.paused
        case .stopped: throw ActingError.stopped
        case .open:
            if now.generation == pass.generation { return }
            throw now.lastStop > pass.generation ? ActingError.stopped : ActingError.superseded
        }
    }

    /// Called when a monitor starts watching. The gate stays, or becomes, closed.
    func monitoringBegan(isAlive: @escaping @Sendable () -> Bool) -> Int {
        box.withLock {
            $0.lastMonitorID += 1
            $0.monitor = Monitor(id: $0.lastMonitorID, isAlive: isAlive)
            $0.state = .closed
            $0.generation += 1
            return $0.lastMonitorID
        }
    }

    /// Called when that monitor stops watching, for any reason.
    func monitoringEnded(_ id: Int) {
        box.withLock {
            guard $0.monitor?.id == id else { return }
            $0.monitor = nil
            $0.close(as: .closed)
        }
    }
}
