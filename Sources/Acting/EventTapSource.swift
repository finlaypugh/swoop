import CoreGraphics
import Foundation
import SwoopShared

/// Listens to all mouse and keyboard events with an event tap on its own thread. It can only listen, so it never delays
/// or changes the user's input.
final class EventTapSource: InputSource, @unchecked Sendable {
    /// Seconds between checks that the tap still works.
    private static let checkInterval = 0.25
    static let types: [CGEventType] = [
        .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
        .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
    ]

    // Guarded by `lock`.
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var isStopped = false
    private var onEvent: (@Sendable (InterruptEvent) -> Void)?
    private var onCheck: (@Sendable () -> Void)?

    func start(
        onEvent: @escaping @Sendable (InterruptEvent) -> Void, onCheck: @escaping @Sendable () -> Void
    ) throws {
        guard CGPreflightListenEventAccess() else { throw InterruptMonitorError.keysHidden }
        listen(onEvent: onEvent, onCheck: onCheck)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { self.run(ready) }
        thread.name = "Swoop interrupts"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        if !isAlive { throw InterruptMonitorError.unavailable }
    }

    func listen(
        onEvent: @escaping @Sendable (InterruptEvent) -> Void, onCheck: @escaping @Sendable () -> Void
    ) {
        lock.withLock {
            self.onEvent = onEvent
            self.onCheck = onCheck
        }
    }

    var isAlive: Bool {
        // Without this permission the tap stays on but may get no keys.
        guard CGPreflightListenEventAccess() else { return false }
        return lock.withLock {
            guard let tap, !isStopped else { return false }
            return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
        }
    }

    func stop() {
        lock.withLock {
            isStopped = true
            onEvent = nil
            onCheck = nil
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        }
    }

    private func run(_ ready: DispatchSemaphore) {
        let mask = Self.types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        // Unretained is safe: this method keeps the object alive for as long as the tap exists.
        let created = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
            callback: { _, type, event, info in
                if let info {
                    Unmanaged<EventTapSource>.fromOpaque(info).takeUnretainedValue().handle(event, type: type)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let created, let loopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0) else {
            ready.signal()
            return
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), loopSource, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        lock.withLock { tap = created }
        ready.signal()

        while !lock.withLock({ isStopped }) {
            autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, Self.checkInterval, false) }
            let isWorking = isAlive
            lock.withLock { onCheck }?()
            if !isWorking { break }
        }
        CGEvent.tapEnable(tap: created, enable: false)
        CFMachPortInvalidate(created)
    }

    func handle(_ event: CGEvent, type: CGEventType) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Something may have been missed. Not switched on again here: the app must know.
            let tap = lock.withLock { self.tap }
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            lock.withLock { onCheck }?()
            return
        }
        // The time of arrival: the unit of the event's own timestamp differs between Macs.
        if let converted = Self.convert(event, type: type, time: ProcessInfo.processInfo.systemUptime) {
            lock.withLock { onEvent }?(converted)
        }
    }

    static func convert(_ event: CGEvent, type: CGEventType, time: Double) -> InterruptEvent? {
        let flags = event.flags
        let held = Set(KeyModifier.allCases.filter { flags.contains($0.eventFlag) })
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let place = ScreenPoint(x: event.location.x, y: event.location.y)

        let kind: InterruptEvent.Kind
        var location: ScreenPoint?
        switch type {
        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            kind = .keyDown(code: code, modifiers: held, isRepeat: isRepeat)
        case .flagsChanged:
            // Letting go of Fn is no more input than letting go of Shift.
            if code == FixedKeyCodes.function && !flags.contains(.maskSecondaryFn) { return nil }
            kind = .modifiersChanged(code: code, modifiers: held)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            kind = .mouseDown
            location = place
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            kind = .mouseMoved(x: place.x, y: place.y)
            location = place
        case .scrollWheel:
            // The list still rolling after the fingers have left the trackpad.
            if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return nil }
            // Fingers resting on the trackpad.
            let distances: [CGEventField] = [
                .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
            ]
            if distances.allSatisfy({ event.getIntegerValueField($0) == 0 }) { return nil }
            kind = .scroll
            location = place
        default:
            return nil
        }
        return InterruptEvent(
            kind: kind, time: time, tag: event.getIntegerValueField(.eventSourceUserData), location: location)
    }
}
