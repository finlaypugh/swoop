import ApplicationServices
import Foundation
import SwoopShared
import os

/// Errors from starting the interrupt monitor.
public enum InterruptMonitorError: Error, Equatable, LocalizedError {
    /// Without Accessibility permission, keys in other apps are invisible, so Escape would not work.
    case notTrusted
    /// macOS says that Swoop may not listen to the keyboard.
    case keysHidden
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .notTrusted: return "Swoop needs Accessibility permission to watch for double Escape."
        case .keysHidden: return "Swoop needs Input Monitoring permission to watch for double Escape."
        case .unavailable: return "Swoop could not start watching the mouse and keyboard."
        }
    }
}

/// Where the monitor gets its events. The callbacks may come on any thread.
protocol InputSource: Sendable {
    /// `onCheck` is called at least a few times a second, and at once when the source finds that it has died.
    func start(
        onEvent: @escaping @Sendable (InterruptEvent) -> Void, onCheck: @escaping @Sendable () -> Void
    ) throws
    var isAlive: Bool { get }
    /// Must not wait for a callback to end.
    func stop()
}

/// Tells the user's input to Swoop's own windows apart.
protocol OwnWindowChecking: Sendable {
    /// False when in doubt, so that the input counts.
    func received(_ event: InterruptEvent) -> Bool
    /// Asks for a fresh look at the windows. Does not wait for it.
    func refresh()
}

/// Watches the mouse and keyboard everywhere, on its own thread, so that it works while the app is busy.
///
/// It closes the gate itself before telling the handler. The handler is called on a queue of its own, one interrupt after
/// the other, and may take its time and call this monitor. A call that was already waiting can still come after `stop`.
/// Not seen: media keys and trackpad gestures other than scrolling. While secure keyboard entry
/// is on macOS hides all keys, Escape included, which is why `InputPerformer` does nothing then.
public final class InterruptMonitor: InterruptMonitoring, Sendable {
    private struct Run: Sendable {
        let id: Int
        var source: (any InputSource)?
    }

    private struct State: Sendable {
        var classifier = InterruptClassifier()
        var handler: (@Sendable (UserInterrupt) -> Void)?
        var run: Run?
        /// The time of the user's last click, scroll or key outside Swoop's own windows.
        var lastFirmInput = -Double.infinity
    }

    private let gate: StopGate
    private let shouldIgnore: @Sendable (InterruptEvent) -> Bool
    private let isTrusted: @Sendable () -> Bool
    private let ownWindows: (any OwnWindowChecking)?
    private let makeSource: @Sendable () -> any InputSource
    private let deliver: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Makes each `start` and `stop` one step. Never taken by a callback.
    private let lifecycle = NSLock()

    /// `shouldIgnore` leaves out the app's own hotkey. It cannot hide Escape, and must return at once.
    public convenience init(
        gate: StopGate,
        ignoring shouldIgnore: @escaping @Sendable (InterruptEvent) -> Bool = { _ in false }
    ) {
        self.init(
            gate: gate, ignoring: shouldIgnore, isTrusted: { AXIsProcessTrusted() }, ownWindows: SwoopWindows.shared,
            makeSource: { EventTapSource() }, deliver: Self.serialDelivery())
    }

    /// Shows the macOS request for Input Monitoring, for when `start` throws `.keysHidden`. Returns true if it is
    /// already allowed.
    @discardableResult
    public static func requestInputMonitoring() -> Bool { CGRequestListenEventAccess() }

    /// Runs the handler away from the thread that listens, which must stay free to see the second Escape in time.
    static func serialDelivery() -> @Sendable (@escaping @Sendable () -> Void) -> Void {
        let queue = DispatchQueue(label: "Swoop interrupt handler", qos: .userInteractive)
        return { work in queue.async(execute: work) }
    }

    init(
        gate: StopGate,
        ignoring shouldIgnore: @escaping @Sendable (InterruptEvent) -> Bool = { _ in false },
        isTrusted: @escaping @Sendable () -> Bool,
        ownWindows: (any OwnWindowChecking)? = nil,
        makeSource: @escaping @Sendable () -> any InputSource,
        deliver: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        self.gate = gate
        self.shouldIgnore = shouldIgnore
        self.isTrusted = isTrusted
        self.ownWindows = ownWindows
        self.makeSource = makeSource
        self.deliver = deliver
    }

    deinit {
        end(state.withLock { $0.run })
    }

    /// Starting again replaces the earlier handler and closes the gate.
    public func start(handler: @escaping @Sendable (UserInterrupt) -> Void) throws {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        finish()
        if !isTrusted() { throw InterruptMonitorError.notTrusted }

        let id = gate.monitoringBegan(isAlive: { [weak self] in self?.check() ?? false })
        state.withLock {
            $0.classifier = InterruptClassifier()
            $0.handler = handler
            $0.run = Run(id: id, source: nil)
        }
        let source = makeSource()
        do {
            try source.start(
                onEvent: { [weak self] in self?.receive($0, from: id) },
                onCheck: { [weak self] in _ = self?.check(id) })
            guard source.isAlive else { throw InterruptMonitorError.unavailable }
        } catch {
            source.stop()
            finish()
            throw error
        }
        state.withLock { $0.run?.source = source }
        // Checks before this line found no source to look at. A tap that died meanwhile is reported here.
        _ = check(id)
    }

    public func stop() {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        finish()
    }

    /// Whether the user clicked, scrolled or pressed a key outside Swoop's own windows at or after `time`, in seconds
    /// of system uptime. Moving the pointer does not count, nor does the talk key. True when nothing is watching.
    public func hasFirmInput(since time: Double) -> Bool {
        state.withLock { $0.run == nil || $0.lastFirmInput >= time }
    }

    private func finish() {
        let run = state.withLock { state -> Run? in
            defer {
                state.run = nil
                state.handler = nil
            }
            return state.run
        }
        end(run)
    }

    private func end(_ run: Run?) {
        guard let run else { return }
        gate.monitoringEnded(run.id)
        run.source?.stop()
    }

    private func check() -> Bool {
        guard let id = state.withLock({ $0.run?.id }) else { return false }
        return check(id)
    }

    /// True while double Escape can be seen. The first time it cannot, closes the gate and reports it.
    private func check(_ id: Int) -> Bool {
        let source = state.withLock { state -> (any InputSource)? in
            guard let run = state.run, run.id == id else { return nil }
            return run.source
        }
        guard let source else { return false }
        if source.isAlive && isTrusted() {
            ownWindows?.refresh()
            return true
        }
        let lost = state.withLock { state -> State? in
            guard state.run?.id == id else { return nil }
            defer {
                state.run = nil
                state.handler = nil
            }
            return state
        }
        if let lost {
            end(lost.run)
            tell(lost.handler, .monitoringLost)
        }
        return false
    }

    func setHandler(_ handler: @escaping @Sendable (UserInterrupt) -> Void) {
        state.withLock { $0.handler = handler }
    }

    /// Events of a source that was replaced are dropped, or one Escape could count twice.
    private func receive(_ event: InterruptEvent, from id: Int) {
        if state.withLock({ $0.run?.id }) == id { receive(event) }
    }

    func receive(_ event: InterruptEvent) {
        // The app's and the window callbacks run outside the lock, so they may call this monitor.
        let ignored = event.tag != SwoopEventTag.value && shouldIgnore(event)
        let result = state.withLock { $0.classifier.classify(event, ignoring: { _ in ignored }) }
        guard let result else { return }
        switch result {
        case .stop, .monitoringLost:
            gate.stop()
        case .userInput:
            if case .mouseMoved = event.kind, gate.state != .open { return }
            if let ownWindows, ownWindows.received(event) {
                state.withLock { $0.classifier.usedOwnWindow(at: event.time) }
                return
            }
            if case .mouseMoved = event.kind {} else {
                state.withLock { $0.lastFirmInput = max($0.lastFirmInput, event.time) }
            }
            // Report a pause once, and never after a stop. A single Escape while paused is still passed on.
            let changed = gate.pause()
            guard changed || (event.isEscape && gate.state == .paused) else { return }
        }
        tell(state.withLock { $0.handler }, result)
    }

    private func tell(_ handler: (@Sendable (UserInterrupt) -> Void)?, _ interrupt: UserInterrupt) {
        if let handler { deliver { handler(interrupt) } }
    }
}
