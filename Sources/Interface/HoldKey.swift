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

    /// True only for this exact key with exactly these modifiers. The App uses it so that pressing
    /// the talk key is not treated as the user interrupting a task.
    public func matches(keyCode: UInt16, modifiers: Set<KeyModifier>) -> Bool {
        keyCode == self.keyCode && modifiers == self.modifiers
    }
}
