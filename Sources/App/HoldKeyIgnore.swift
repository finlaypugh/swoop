import os
import SwoopActing
import SwoopInterface

/// Keeps the user's talk key from counting as input that pauses a task. It can never hide an Escape.
final class HoldKeyIgnore: Sendable {
    private let filter: OSAllocatedUnfairLock<HoldKeyFilter>

    init(_ holdKey: HoldKey) {
        filter = OSAllocatedUnfairLock(initialState: HoldKeyFilter(holdKey))
    }

    func ignores(_ event: InterruptEvent) -> Bool {
        let keyboard: HoldKeyFilter.Event
        switch event.kind {
        case .keyDown(let code, let modifiers, _): keyboard = .keyDown(keyCode: code, modifiers: modifiers)
        case .modifiersChanged(_, let modifiers): keyboard = .modifiersChanged(modifiers)
        case .mouseDown, .mouseMoved, .scroll: return false
        }
        return filter.withLock { $0.isHoldKey(keyboard) }
    }
}
