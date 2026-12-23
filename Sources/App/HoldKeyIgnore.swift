import os
import SwoopActing
import SwoopInterface

/// Keeps the user's talk key from counting as input that pauses a task. It can never hide an Escape.
final class HoldKeyIgnore: Sendable {
    private let keyCode: UInt16
    private let filter: OSAllocatedUnfairLock<HoldKeyFilter>

    init(_ holdKey: HoldKey) {
        keyCode = holdKey.keyCode
        filter = OSAllocatedUnfairLock(initialState: HoldKeyFilter(holdKey))
    }

    func ignores(_ event: InterruptEvent) -> Bool {
        let keyboard: HoldKeyFilter.Event
        let isFreshPress: Bool
        switch event.kind {
        case .keyDown(let code, let modifiers, let isRepeat):
            keyboard = .keyDown(keyCode: code, modifiers: modifiers)
            isFreshPress = code == keyCode && !isRepeat
        case .modifiersChanged(_, let modifiers):
            keyboard = .modifiersChanged(modifiers)
            isFreshPress = false
        case .mouseDown, .mouseMoved, .scroll: return false
        }
        let released = HoldKeyFilter.Event.keyUp(keyCode: keyCode)
        return filter.withLock {
            // The monitor reports no key-ups. A fresh press means the key was let go before it.
            if isFreshPress { _ = $0.isHoldKey(released) }
            return $0.isHoldKey(keyboard)
        }
    }
}
