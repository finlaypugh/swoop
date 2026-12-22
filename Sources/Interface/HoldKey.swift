import SwoopShared

/// The key the user holds to talk.
public struct HoldKey: Equatable, Sendable {
    /// Hardware key code, as in `NSEvent.keyCode`.
    public let keyCode: UInt16
    /// Modifiers that must be held with the key.
    public let modifiers: Set<KeyModifier>
    /// Name shown to the user.
    public let displayName: String

    public init(keyCode: UInt16, modifiers: Set<KeyModifier>, displayName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayName = displayName
    }

    /// Control+Shift+Space. Control+Option+Space is avoided: it is VoiceOver's "activate" command
    /// and the macOS shortcut for switching input source.
    public static let standard = HoldKey(keyCode: 49, modifiers: [.control, .shift], displayName: "Control+Shift+Space")

    /// True only for this exact key with exactly these modifiers, which is how a press looks. It misses the
    /// key-up when a modifier was let go first, and the modifiers' own events. Use `HoldKeyFilter` for those.
    public func matches(keyCode: UInt16, modifiers: Set<KeyModifier>) -> Bool {
        keyCode == self.keyCode && modifiers == self.modifiers
    }
}

/// Tells the talk key apart from other keyboard input, so that using it does not count as interrupting a task.
///
/// Give it every keyboard event from the user, in order, for as long as Swoop runs. After a press of the talk
/// key, its repeats and key-up belong to it, even if some modifiers were let go first, and so do the modifier
/// changes until all its modifiers are up.
///
/// Modifiers pressed before the key do count as input, on purpose: nobody can know yet what they are for, and
/// a held modifier would change what Swoop types. The talk key starts nothing during a task anyway.
public struct HoldKeyFilter: Sendable {
    public enum Event: Equatable, Sendable {
        case keyDown(keyCode: UInt16, modifiers: Set<KeyModifier>)
        case keyUp(keyCode: UInt16)
        /// The modifiers held after the change.
        case modifiersChanged(Set<KeyModifier>)
    }

    private let holdKey: HoldKey
    private var isKeyDown = false
    private var hasModifiersDown = false

    public init(_ holdKey: HoldKey) {
        self.holdKey = holdKey
    }

    /// True if the event belongs to the talk key and must not pause a task.
    public mutating func isHoldKey(_ event: Event) -> Bool {
        switch event {
        case .keyDown(let keyCode, let modifiers):
            if isKeyDown, keyCode == holdKey.keyCode, modifiers.isSubset(of: holdKey.modifiers) { return true }
            guard holdKey.matches(keyCode: keyCode, modifiers: modifiers) else { return false }
            isKeyDown = true
            hasModifiersDown = true
            return true
        case .keyUp(let keyCode):
            guard isKeyDown, keyCode == holdKey.keyCode else { return false }
            isKeyDown = false
            return true
        case .modifiersChanged(let modifiers):
            guard hasModifiersDown else { return false }
            hasModifiersDown = !modifiers.isDisjoint(with: holdKey.modifiers)
            // Any other modifier is new input.
            return modifiers.isSubset(of: holdKey.modifiers)
        }
    }
}
