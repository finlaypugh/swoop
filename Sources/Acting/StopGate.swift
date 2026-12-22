import os

/// Shuts off all acting after a stop or pause until someone explicitly resets it,
/// so an action that was already queued cannot run afterwards.
public final class StopGate: Sendable {
    /// Whether actions may run.
    public enum State: Equatable, Sendable {
        case open
        case paused
        case stopped
    }

    private struct Box: Sendable {
        var state = State.open
        var generation = 0
    }

    private let box = OSAllocatedUnfairLock(initialState: Box())

    public init() {}

    public var state: State { box.withLock { $0.state } }

    /// Refuse everything until `reset()`.
    public func stop() {
        box.withLock {
            $0.state = .stopped
            $0.generation += 1
        }
    }

    /// Like `stop()`, but never downgrades a stop.
    public func pause() {
        box.withLock {
            if $0.state == .open { $0.state = .paused }
            $0.generation += 1
        }
    }

    /// Call only on the user's say-so: a new request, or resume.
    public func reset() {
        box.withLock { $0.state = .open }
    }

    /// Ticket for one action. It goes stale at the next stop or pause, even if the gate is reset again.
    func ticket() throws -> Int {
        let current = box.withLock { $0 }
        try Self.check(current.state)
        return current.generation
    }

    func validate(_ ticket: Int) throws {
        let current = box.withLock { $0 }
        try Self.check(current.state)
        if current.generation != ticket { throw ActingError.stopped }
    }

    private static func check(_ state: State) throws {
        switch state {
        case .open: return
        case .paused: throw ActingError.paused
        case .stopped: throw ActingError.stopped
        }
    }
}
