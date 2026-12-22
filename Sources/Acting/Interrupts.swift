import Foundation
import SwoopShared

/// One input event as the interrupt monitor sees it.
public struct InterruptEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case keyDown(code: UInt16, modifiers: Set<KeyModifier>, isRepeat: Bool)
        /// A modifier key changed; `modifiers` is what is now held.
        case modifiersChanged(code: UInt16, modifiers: Set<KeyModifier>)
        case mouseDown
        case mouseMoved(x: Double, y: Double)
        case scroll
    }

    public var kind: Kind
    /// Seconds on any steady clock.
    public var time: Double
    /// The event's `eventSourceUserData`.
    public var tag: Int64
    /// Where the pointer was, for mouse events.
    public var location: ScreenPoint?

    public init(kind: Kind, time: Double, tag: Int64 = 0, location: ScreenPoint? = nil) {
        self.kind = kind
        self.time = time
        self.tag = tag
        self.location = location
    }

    var isEscape: Bool {
        if case .keyDown(FixedKeyCodes.escape, _, _) = kind { return true }
        return false
    }
}

/// Decides what an event means. Pure: all timing comes from the events.
struct InterruptClassifier: Sendable {
    static let doubleEscapeWindow = 0.5
    /// Movement in points that is put down to a bumped desk or resting hand.
    static let jitterDistance = 4.0
    /// After this long without movement, distance is measured afresh.
    static let jitterResetAfter = 0.5
    /// For this long after the user was seen using one of Swoop's windows, moving the pointer does not count. It lets
    /// the user move away after pressing Resume. Clicks and keys elsewhere count all the same.
    static let ownWindowGrace = 1.0

    private var lastEscape: Double?
    /// Where the present movement started.
    private var anchor: ScreenPoint?
    private var lastPosition: ScreenPoint?
    private var lastMove = 0.0
    private var held: Set<KeyModifier> = []
    private var graceEnd = -Double.infinity

    /// `ignore` lets the app leave out its own hotkey. It can never hide an Escape.
    mutating func classify(
        _ event: InterruptEvent,
        ignoring ignore: (InterruptEvent) -> Bool = { _ in false }
    ) -> UserInterrupt? {
        if event.tag == SwoopEventTag.value {
            // Swoop moved the pointer itself, so the user's movement is measured from there. Its keys and scrolls say
            // nothing about the pointer.
            if case .mouseMoved(let x, let y) = event.kind {
                anchor = ScreenPoint(x: x, y: y)
                lastPosition = anchor
            }
            return nil
        }
        if case .keyDown(FixedKeyCodes.escape, _, let isRepeat) = event.kind {
            // A held key is one press.
            if isRepeat { return nil }
            if let last = lastEscape, event.time - last <= Self.doubleEscapeWindow {
                lastEscape = nil
                return .stop
            }
            lastEscape = event.time
            return .userInput
        }
        var isRelease = false
        if case .modifiersChanged(_, let modifiers) = event.kind {
            isRelease = modifiers.isEmpty || modifiers.isStrictSubset(of: held)
            held = modifiers
        }
        if ignore(event) { return nil }
        switch event.kind {
        case .keyDown, .mouseDown, .scroll:
            return .userInput
        case .modifiersChanged(let code, _):
            let isPlainKey = code == FixedKeyCodes.capsLock || code == FixedKeyCodes.function
            return isRelease && !isPlainKey ? nil : .userInput
        case .mouseMoved(let x, let y):
            return moved(to: ScreenPoint(x: x, y: y), at: event.time)
        }
    }

    /// The user's last input went to one of Swoop's own windows.
    mutating func usedOwnWindow(at time: Double) {
        graceEnd = time + Self.ownWindowGrace
    }

    private mutating func moved(to point: ScreenPoint, at time: Double) -> UserInterrupt? {
        // A new movement starts where the last one ended, so that even its first event can count.
        if anchor == nil || time - lastMove > Self.jitterResetAfter { anchor = lastPosition }
        lastPosition = point
        lastMove = time
        guard let start = anchor, time > graceEnd else {
            anchor = point
            return nil
        }
        if hypot(point.x - start.x, point.y - start.y) <= Self.jitterDistance { return nil }
        anchor = point
        return .userInput
    }
}
