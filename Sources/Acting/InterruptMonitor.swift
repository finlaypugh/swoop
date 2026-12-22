import AppKit
import ApplicationServices
import SwoopShared

/// Errors from starting the interrupt monitor.
public enum InterruptMonitorError: Error, Equatable, LocalizedError {
    /// Without Accessibility permission, keys in other apps are invisible, so Escape would not work.
    case notTrusted
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .notTrusted: return "Swoop needs Accessibility permission to watch for double Escape."
        case .unavailable: return "Swoop could not start watching the mouse and keyboard."
        }
    }
}

/// Watches the mouse and keyboard, in other apps and in Swoop's own windows.
/// It closes the gate itself before telling the handler.
public final class InterruptMonitor: InterruptMonitoring, @unchecked Sendable {
    private let gate: StopGate
    private let shouldIgnore: @Sendable (InterruptEvent) -> Bool
    private let isTrusted: @Sendable () -> Bool

    // Guarded by `lock`.
    private let lock = NSLock()
    private var classifier = InterruptClassifier()
    private var handler: (@Sendable (UserInterrupt) -> Void)?
    private var monitors: [Any] = []

    public init(
        gate: StopGate,
        ignoring shouldIgnore: @escaping @Sendable (InterruptEvent) -> Bool = { _ in false },
        isTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() }
    ) {
        self.gate = gate
        self.shouldIgnore = shouldIgnore
        self.isTrusted = isTrusted
    }

    public func start(handler: @escaping @Sendable (UserInterrupt) -> Void) throws {
        if !isTrusted() { throw InterruptMonitorError.notTrusted }
        stop()
        setHandler(handler)
        let installed = onMain { self.install() }
        if !installed {
            stop()
            throw InterruptMonitorError.unavailable
        }
    }

    public func stop() {
        onMain {
            self.lock.lock()
            let old = self.monitors
            self.monitors = []
            self.handler = nil
            self.classifier = InterruptClassifier()
            self.lock.unlock()
            for monitor in old { NSEvent.removeMonitor(monitor) }
        }
    }

    func setHandler(_ handler: @escaping @Sendable (UserInterrupt) -> Void) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func receive(_ event: InterruptEvent) {
        lock.lock()
        let result = classifier.classify(event, ignoring: shouldIgnore)
        let handler = self.handler
        lock.unlock()
        guard let result else { return }
        switch result {
        case .stop: gate.stop()
        case .userInput: gate.pause()
        }
        handler?(result)
    }

    private func onMain<T: Sendable>(_ work: @Sendable () -> T) -> T {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }

    private func install() -> Bool {
        let mask: NSEvent.EventTypeMask = [
            .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
        ]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.observe(event)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.observe(event)
            return event
        }
        lock.lock()
        monitors = [global, local].compactMap { $0 }
        let count = monitors.count
        lock.unlock()
        return count == 2
    }

    private func observe(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        if let converted = Self.convert(event, mouseX: location.x, mouseY: location.y) {
            receive(converted)
        }
    }

    static func convert(_ event: NSEvent, mouseX: Double, mouseY: Double) -> InterruptEvent? {
        var held: Set<KeyModifier> = []
        if event.modifierFlags.contains(.command) { held.insert(.command) }
        if event.modifierFlags.contains(.shift) { held.insert(.shift) }
        if event.modifierFlags.contains(.option) { held.insert(.option) }
        if event.modifierFlags.contains(.control) { held.insert(.control) }

        let kind: InterruptEvent.Kind
        switch event.type {
        case .keyDown:
            kind = .keyDown(code: event.keyCode, modifiers: held, isRepeat: event.isARepeat)
        case .flagsChanged:
            kind = .modifiersChanged(code: event.keyCode, modifiers: held)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            kind = .mouseDown
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            kind = .mouseMoved(x: mouseX, y: mouseY)
        case .scrollWheel:
            kind = .scroll
        default:
            return nil
        }
        let tag = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
        return InterruptEvent(kind: kind, time: event.timestamp, tag: tag)
    }
}
