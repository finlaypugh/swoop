import Foundation
import SwoopShared

/// Reads key names from commands. How a key is spelled is decided by `KeyStroke.canonicalKey` alone.
enum KeyNames {
    static let navigation: Set<String> = ["left", "right", "up", "down", "home", "end", "pageup", "pagedown"]

    private static let modifiers: [String: KeyModifier] = [
        "cmd": .command, "command": .command, "shift": .shift, "option": .option, "opt": .option, "alt": .option,
        "ctrl": .control, "control": .control,
    ]

    /// The same key press with the key spelled the one way, or nil when it is not a key Swoop knows.
    /// A capital letter on its own means shift and that letter; in "cmd+S" it is just how people write shortcuts.
    static func canonical(_ stroke: KeyStroke) -> KeyStroke? {
        guard let key = stroke.canonicalKey else { return nil }
        let isCapital = stroke.key.count == 1 && stroke.key != stroke.key.lowercased()
        return KeyStroke(key: key, modifiers: isCapital && stroke.modifiers.isEmpty ? [.shift] : stroke.modifiers)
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
        let key = parts.removeLast()
        var held: Set<KeyModifier> = []
        for part in parts {
            guard let modifier = modifiers[part.lowercased()], held.insert(modifier).inserted else { return nil }
        }
        return canonical(KeyStroke(key: key, modifiers: held))
    }
}
