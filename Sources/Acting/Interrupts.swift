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

    public init(kind: Kind, time: Double, tag: Int64 = 0) {
        self.kind = kind
        self.time = time
        self.tag = tag
    }
}

/// Decides what an event means. Pure: all timing comes from the events.
public struct InterruptClassifier: Sendable {
    public static let escapeKeyCode: UInt16 = 53
    public static let doubleEscapeWindow = 0.5
    /// Movement in points that is put down to a bumped desk or resting hand.
    public static let jitterDistance = 4.0
    /// After this long without movement, distance is measured afresh.
    public static let jitterResetAfter = 0.5

    private var lastEscape: Double?
    private var anchor: (x: Double, y: Double)?
    private var lastMove = 0.0

    public init() {}

    /// `ignore` lets the app leave out its own hotkey. It can never hide an Escape.
    public mutating func classify(
        _ event: InterruptEvent,
        ignoring ignore: (InterruptEvent) -> Bool = { _ in false }
    ) -> UserInterrupt? {
        if event.tag == SwoopEventTag.value {
            // Swoop moved the pointer itself, so the old starting point means nothing.
            anchor = nil
            return nil
        }
        if case .keyDown(Self.escapeKeyCode, _, let isRepeat) = event.kind {
            // A held key is one press.
            if isRepeat { return nil }
            if let last = lastEscape, event.time - last <= Self.doubleEscapeWindow {
                lastEscape = nil
                return .stop
            }
            lastEscape = event.time
            return .userInput
        }
        if ignore(event) { return nil }
        switch event.kind {
        case .keyDown, .mouseDown, .scroll:
            return .userInput
        case .modifiersChanged(_, let modifiers):
            return modifiers.isEmpty ? nil : .userInput
        case .mouseMoved(let x, let y):
            let quiet = event.time - lastMove > Self.jitterResetAfter
            lastMove = event.time
            guard let start = anchor, !quiet else {
                anchor = (x, y)
                return nil
            }
            if hypot(x - start.x, y - start.y) <= Self.jitterDistance { return nil }
            anchor = (x, y)
            return .userInput
        }
    }
}
