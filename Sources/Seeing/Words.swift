import Foundation

/// Spots words that give away a terminal or a password field, in labels and in developer identifiers.
enum Words {
    /// True when a text names a terminal. `inContainer` uses fewer words, to avoid marking unrelated text fields.
    static func nameTerminal(_ texts: [String], inContainer: Bool = false) -> Bool {
        texts.contains { text in
            let lower = text.lowercased()
            guard ["term", "shell", "console", "command"].contains(where: { lower.contains($0) }) else { return false }
            return [split(text, atCapitals: true), split(text, atCapitals: false)].contains { words in
                if words.contains(where: { hasEdge($0, ["terminal", "xterm"]) }) { return true }
                if zip(words, words.dropFirst()).contains(where: { $0 == "command" && $1 == "line" }) { return true }
                return !inContainer && words.contains { ["shell", "powershell", "console"].contains($0) }
            }
        }
    }

    /// True when one of the words that Core's terminal rule knows stands alone in the label. An apostrophe or a hyphen
    /// joins words here, since a marker too many does no harm.
    static func sayTerminalPlainly(_ label: String) -> Bool {
        let words = label.lowercased().split(whereSeparator: \.isWhitespace).map { word in
            word.trimmingCharacters(in: CharacterSet(charactersIn: "()[],.:;"))
        }
        return words.contains { ["terminal", "xterm", "shell", "powershell", "console"].contains($0) }
            || zip(words, words.dropFirst()).contains { $0 == "command" && $1 == "line" }
    }

    /// Words for a password in some other common languages. Fields named in any other language are not spotted.
    private static let foreignPasswords = [
        "passwort", "kennwort", "contraseña", "contrasena", "senha", "wachtwoord", "lösenord", "adgangskode", "hasło",
        "пароль",
    ]

    /// True when a text names a password, passcode, passphrase or PIN.
    static func namePassword(_ texts: [String]) -> Bool {
        texts.contains { text in
            let lower = text.lowercased()
            if lower.contains("mot de passe") || foreignPasswords.contains(where: { lower.contains($0) }) { return true }
            guard ["pass", "pin", "pwd"].contains(where: { lower.contains($0) }) else { return false }
            let words = split(text, atCapitals: true) + split(text, atCapitals: false)
            return words.contains { word in
                if ["pin", "pwd", "passwd"].contains(word) { return true }
                // "passwords" is about a list of them, such as the search field of a password manager.
                return word != "passwords" && hasEdge(word, ["password", "passcode", "passphrase"])
            }
        }
    }

    /// Lowercase runs of letters, also split inside names such as "loginPassword" and "PINCode" when asked.
    static func split(_ text: String, atCapitals: Bool) -> [String] {
        let characters = Array(text)
        var words: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            guard character.isLetter else {
                if !current.isEmpty { words.append(current) }
                current = ""
                continue
            }
            if atCapitals, !current.isEmpty, character.isUppercase {
                let nextIsLower = index + 1 < characters.count && characters[index + 1].isLowercase
                if characters[index - 1].isLowercase || nextIsLower {
                    words.append(current)
                    current = ""
                }
            }
            current += character.lowercased()
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// Joined names such as "webterminal" and "passwordfield" have the word at one end.
    private static func hasEdge(_ word: String, _ parts: [String]) -> Bool {
        parts.contains { word.hasPrefix($0) || word.hasSuffix($0) }
    }
}
