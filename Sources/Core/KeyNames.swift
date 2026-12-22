import Foundation
import SwoopShared

/// Turns the many ways of naming a key into the one spelling used by the safety checks and by the keyboard code,
/// so both always mean the same key.
enum KeyNames {
    static let named: Set<String> = [
        "return", "tab", "escape", "delete", "forwarddelete", "space", "left", "right", "up", "down", "home", "end",
        "pageup", "pagedown",
    ]
    static let navigation: Set<String> = ["left", "right", "up", "down", "home", "end", "pageup", "pagedown"]

    private static let aliases = [
        "enter": "return", "\n": "return", "\r": "return", "\u{3}": "return", "\t": "tab", "esc": "escape",
        "\u{1B}": "escape", "backspace": "delete", "\u{8}": "delete", "\u{7F}": "delete", " ": "space",
    ]
    private static let modifiers: [String: KeyModifier] = [
        "cmd": .command, "command": .command, "shift": .shift, "option": .option, "opt": .option, "alt": .option,
        "ctrl": .control, "control": .control,
    ]

    /// The one spelling of a key name, or nil when it is not a key Swoop knows.
    static func canonical(_ name: String) -> String? {
        if let alias = aliases[name] { return alias }
        let plain = name.precomposedStringWithCompatibilityMapping.lowercased()
        if named.contains(plain) { return plain }
        if let alias = aliases[plain] { return alias }
        let scalars = Array(plain.unicodeScalars)
        guard scalars.count == 1, scalars[0].value > 0x20, scalars[0].value < 0x7F else { return nil }
        return plain
    }

    static func canonical(_ stroke: KeyStroke) -> KeyStroke? {
        canonical(stroke.key).map { KeyStroke(key: $0, modifiers: stroke.modifiers) }
    }

    /// Reads "cmd+shift+s". Strict: no spaces, no repeated modifiers, exactly one key, which comes last.
    static func parse(_ text: String) -> KeyStroke? {
        guard !text.isEmpty, text.unicodeScalars.count <= 40,
              text.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else { return nil }
        var parts: [String]
        if text == "+" {
            parts = ["+"]
        } else if text.hasSuffix("++") {
            parts = text.dropLast(2).split(separator: "+", omittingEmptySubsequences: false).map(String.init) + ["+"]
        } else {
            parts = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        }
        guard let key = canonical(parts.removeLast()) else { return nil }
        var held: Set<KeyModifier> = []
        for part in parts {
            guard let modifier = modifiers[part.lowercased()], held.insert(modifier).inserted else { return nil }
        }
        return KeyStroke(key: key, modifiers: held)
    }
}
