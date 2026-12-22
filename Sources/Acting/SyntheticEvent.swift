import CoreGraphics
import Foundation
import SwoopShared

/// Marks every event Swoop posts, so its own input is never mistaken for the user's.
enum SwoopEventTag {
    /// Value stored in `eventSourceUserData` ("SWOOP" in ASCII).
    static let value: Int64 = 0x53_574F_4F50
}

/// One low-level input event, before it becomes a CGEvent.
enum SyntheticEvent: Equatable, Sendable {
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

/// An event that is ready to go. Posting it cannot fail, so whoever holds the release of a button or key can always
/// send it.
struct PreparedEvent {
    let post: () -> Void
}

/// Sends events to the system. Tests record them instead.
protocol EventPosting: Sendable {
    /// Throws when macOS would silently drop everything.
    func checkAccess() throws
    func prepare(_ event: SyntheticEvent) throws -> PreparedEvent
}

/// Posts real CGEvents, each tagged with `SwoopEventTag.value`. Internal, because it skips every safeguard.
struct CGEventPoster: EventPosting {
    func checkAccess() throws {
        if !CGPreflightPostEventAccess() { throw ActingError.inputNotAllowed }
    }

    func prepare(_ event: SyntheticEvent) throws -> PreparedEvent {
        guard let cgEvent = Self.makeCGEvent(event) else { throw ActingError.eventUnavailable }
        return PreparedEvent { cgEvent.post(tap: .cghidEventTap) }
    }

    /// Builds the tagged CGEvent without posting it. Never falls back to the default source, which would mix in keys
    /// the user is holding.
    static func makeCGEvent(_ event: SyntheticEvent) -> CGEvent? {
        guard let source = makeSource() else { return nil }
        let result: CGEvent?
        var flags: CGEventFlags = []
        switch event {
        case .mouseMoved(let point):
            result = mouse(.mouseMoved, .left, at: point, source: source)
        case .mouseDown(let button, let point, let clickState):
            let left = button == .left
            result = mouse(left ? .leftMouseDown : .rightMouseDown, left ? .left : .right, at: point, source: source)
            result?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        case .mouseUp(let button, let point, let clickState):
            let left = button == .left
            result = mouse(left ? .leftMouseUp : .rightMouseUp, left ? .left : .right, at: point, source: source)
            result?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        case .key(let code, let down, let modifiers):
            result = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            flags = FixedKeyCodes.ownFlags(of: code)
            for modifier in modifiers { flags.insert(modifier.eventFlag) }
        case .text(let string, let down):
            // Key code 0 is "a". Apps read the text instead, but a virtual machine or remote desktop may read the code.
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

    static func makeSource() -> CGEventSource? {
        guard let source = CGEventSource(stateID: .privateState) else { return nil }
        // Without this, macOS may hold back the user's own input, Escape included, for a moment after each event.
        source.localEventsSuppressionInterval = 0
        let everything: CGEventFilterMask = [
            .permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents,
        ]
        source.setLocalEventsFilterDuringSuppressionState(everything, state: .eventSuppressionStateSuppressionInterval)
        source.setLocalEventsFilterDuringSuppressionState(everything, state: .eventSuppressionStateRemoteMouseDrag)
        return source
    }

    private static func mouse(
        _ type: CGEventType, _ button: CGMouseButton, at point: ScreenPoint, source: CGEventSource
    ) -> CGEvent? {
        CGEvent(
            mouseEventSource: source, mouseType: type,
            mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: button)
    }
}

extension KeyModifier {
    /// The flag macOS puts on events while this modifier is held.
    var eventFlag: CGEventFlags {
        switch self {
        case .command: return .maskCommand
        case .shift: return .maskShift
        case .option: return .maskAlternate
        case .control: return .maskControl
        }
    }
}
