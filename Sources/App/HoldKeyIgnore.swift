import os
import SwoopActing
import SwoopInterface
import SwoopShared

/// Keeps the user's talk key from counting as input that pauses a task. It can never hide an Escape.
final class HoldKeyIgnore: Sendable {
    private struct State: Sendable {
        var filter: HoldKeyFilter
        /// What the user's own keyboard events last said is held. Swoop's events never come here.
        var modifiers: Set<KeyModifier> = []
    }

    private let holdKey: HoldKey
    private let state: OSAllocatedUnfairLock<State>

    init(_ holdKey: HoldKey) {
        self.holdKey = holdKey
        state = OSAllocatedUnfairLock(initialState: State(filter: HoldKeyFilter(holdKey)))
    }

    /// The talk key went down. For when nothing was watching yet, so that letting go of it does not count as input.
    func talkKeyIsDown() {
        let holdKey = self.holdKey
        state.withLock {
            _ = $0.filter.isHoldKey(.keyDown(keyCode: holdKey.keyCode, modifiers: holdKey.modifiers))
            $0.modifiers = holdKey.modifiers
        }
    }

    /// Whether the talk key's modifiers were seen to go up. Letting go of the talk key alone leaves them down, and
    /// then a click would be a right click.
    var areModifiersUp: Bool {
        let holdKey = self.holdKey
        return state.withLock { $0.modifiers.isDisjoint(with: holdKey.modifiers) }
    }

    func ignores(_ event: InterruptEvent) -> Bool {
        let keyboard: HoldKeyFilter.Event
        let isFreshPress: Bool
        let held: Set<KeyModifier>
        switch event.kind {
        case .keyDown(let code, let modifiers, let isRepeat):
            keyboard = .keyDown(keyCode: code, modifiers: modifiers)
            isFreshPress = code == holdKey.keyCode && !isRepeat
            held = modifiers
        case .modifiersChanged(_, let modifiers):
            keyboard = .modifiersChanged(modifiers)
            isFreshPress = false
            held = modifiers
        case .mouseDown, .mouseMoved, .scroll: return false
        }
        let released = HoldKeyFilter.Event.keyUp(keyCode: holdKey.keyCode)
        return state.withLock {
            $0.modifiers = held
            // The monitor reports no key-ups. A fresh press means the key was let go before it.
            if isFreshPress { _ = $0.filter.isHoldKey(released) }
            return $0.filter.isHoldKey(keyboard)
        }
    }
}
