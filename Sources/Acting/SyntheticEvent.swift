import CoreGraphics
import Foundation
import SwoopShared

/// Marks every event Swoop posts, so its own input is never mistaken for the user's.
public enum SwoopEventTag {
    /// Value stored in `eventSourceUserData` ("SWOOP" in ASCII).
    public static let value: Int64 = 0x53_574F_4F50
}

/// One low-level input event, before it becomes a CGEvent.
public enum SyntheticEvent: Equatable, Sendable {
    case mouseMoved(to: ScreenPoint)
    case mouseDown(button: MouseButton, at: ScreenPoint, clickState: Int)
    case mouseUp(button: MouseButton, at: ScreenPoint, clickState: Int)
    /// A key or modifier key going down or up, with exactly these modifiers held.
    case key(code: UInt16, down: Bool, modifiers: Set<KeyModifier>)
    /// One typed character, independent of the keyboard layout.
    case text(String, down: Bool)
    /// Positive `vertical` scrolls up, positive `horizontal` scrolls left.
    case scroll(vertical: Int, horizontal: Int)
}

/// Sends events to the system. Tests record them instead.
public protocol EventPosting: Sendable {
    func post(_ event: SyntheticEvent) throws
}

/// Posts real CGEvents, each tagged with `SwoopEventTag.value`.
public struct CGEventPoster: EventPosting {
    public init() {}

    public func post(_ event: SyntheticEvent) throws {
        guard let cgEvent = Self.makeCGEvent(event) else { throw ActingError.eventUnavailable }
        cgEvent.post(tap: .cghidEventTap)
    }

    /// Builds the tagged CGEvent without posting it.
    static func makeCGEvent(_ event: SyntheticEvent) -> CGEvent? {
        // A private source and explicit flags keep keys the user is holding out of Swoop's events.
        let source = CGEventSource(stateID: .privateState)
        let result: CGEvent?
        var flags: CGEventFlags = []
        switch event {
        case .mouseMoved(let point):
            result = CGEvent(
                mouseEventSource: source, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: .left)
        case .mouseDown(let button, let point, let clickState):
            result = CGEvent(
                mouseEventSource: source, mouseType: button == .left ? .leftMouseDown : .rightMouseDown,
                mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: button == .left ? .left : .right)
            result?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        case .mouseUp(let button, let point, let clickState):
            result = CGEvent(
                mouseEventSource: source, mouseType: button == .left ? .leftMouseUp : .rightMouseUp,
                mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: button == .left ? .left : .right)
            result?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        case .key(let code, let down, let modifiers):
            result = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            flags = Self.flags(for: modifiers)
        case .text(let string, let down):
            result = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            let units = Array(string.utf16)
            result?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        case .scroll(let vertical, let horizontal):
            result = CGEvent(
                scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                wheel1: Int32(clamping: vertical), wheel2: Int32(clamping: horizontal), wheel3: 0)
        }
        result?.flags = flags
        result?.setIntegerValueField(.eventSourceUserData, value: SwoopEventTag.value)
        return result
    }

    private static func flags(for modifiers: Set<KeyModifier>) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        return flags
    }
}
