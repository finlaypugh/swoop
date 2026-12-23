import Foundation
import SwoopShared

/// Simple requests that need no model. The result still goes through `StepGate` like any other action.
public enum InstantCommands {
    static let scrollAmount = 3

    /// The action the user asked for, or nil when the request is not one simple thing Swoop is sure about.
    /// "open Gmail" gives an app to open even if there is no such app; when opening it fails, give the request to the
    /// model instead. `request` must be the user's own words, never text from the screen.
    public static func action(for request: String) -> Action? {
        guard request.unicodeScalars.count <= 300,
              !request.unicodeScalars.contains(where: { Scalars.isControl($0) || Scalars.isLineBreak($0) }) else { return nil }
        let text = request.trimmingCharacters(in: .whitespaces)
        if let typed = quotedText(text) { return ActionLimits.checked(.type(text: typed)) }

        guard !text.contains(where: { ",;:&/\"\u{201C}\u{201D}".contains($0) }) else { return nil }
        var words = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
            .split(separator: " ").map(String.init)
        if words.first?.lowercased() == "please" { words.removeFirst() }
        if words.last?.lowercased() == "please" { words.removeLast() }
        guard let first = words.first?.lowercased() else { return nil }

        if words.count > 1, ["open", "launch", "quit"].contains(first) {
            guard let name = appName(Array(words.dropFirst())) else { return nil }
            if first == "quit" { return ActionLimits.checked(.quitApp(name: name)) }
            if let site = Website(spoken: name) { return .openSite(site) }
            return ActionLimits.checked(.openApp(name: name))
        }
        let phrase = words.map { $0.lowercased() }.joined(separator: " ")
        return fixed[phrase] ?? scroll(phrase) ?? press(phrase)
    }

    /// The text in: type "hello". The quotes must wrap everything after "type".
    private static func quotedText(_ text: String) -> String? {
        guard text.lowercased().hasPrefix("type ") else { return nil }
        let rest = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
        let quotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}"]
        guard rest.count > 2, let open = rest.first, let close = rest.last,
              quotes.contains(open), quotes.contains(close) else { return nil }
        let inside = String(rest.dropFirst().dropLast())
        return inside.contains(where: { quotes.contains($0) }) ? nil : inside
    }

    /// Words that show the request is about something other than an app's name.
    private static let notAppWords: Set<String> = [
        "the", "my", "a", "an", "this", "that", "it", "in", "on", "at", "from", "to", "with", "of", "for", "by", "up",
        "and", "then", "or", "also", "after", "before", "new", "tab", "window", "link", "file", "folder", "menu",
        "page", "website", "site", "email", "message", "document", "first", "second", "last", "next", "latest",
        "everything", "all", "app", "apps", "click", "type", "press", "scroll", "send", "delete", "search", "go",
        "find", "play", "not", "dont", "without",
    ]

    private static func appName(_ words: [String]) -> String? {
        guard words.count <= 3 else { return nil }
        for word in words {
            guard !notAppWords.contains(word.lowercased()),
                  word.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        }
        return words.joined(separator: " ")
    }

    private static func scroll(_ phrase: String) -> Action? {
        var words = phrase.split(separator: " ").map(String.init)
        guard words.count >= 2, words.removeFirst() == "scroll",
              let direction = ScrollDirection(rawValue: words.removeFirst()) else { return nil }
        let amount: Int
        switch words.joined(separator: " ") {
        case "": amount = scrollAmount
        case "a bit", "a little": amount = 1
        case "a lot", "more": amount = 10
        default: return nil
        }
        return .scroll(direction: direction, amount: amount, target: nil)
    }

    private static func press(_ phrase: String) -> Action? {
        for verb in ["press ", "hit "] where phrase.hasPrefix(verb) {
            var name = String(phrase.dropFirst(verb.count))
            if name.hasPrefix("the ") { name = String(name.dropFirst(4)) }
            if name.hasSuffix(" key") { name = String(name.dropLast(4)) }
            return keys[name].map { .key(KeyStroke(key: $0)) }
        }
        return nil
    }

    private static let keys = [
        "enter": "return", "return": "return", "escape": "escape", "esc": "escape", "tab": "tab", "space": "space",
        "delete": "delete", "backspace": "delete", "up": "up", "down": "down", "left": "left", "right": "right",
        "up arrow": "up", "down arrow": "down", "left arrow": "left", "right arrow": "right", "home": "home",
        "end": "end", "page up": "pageup", "page down": "pagedown",
    ]

    private static let fixed: [String: Action] = {
        func command(_ key: String, _ extra: Set<KeyModifier> = []) -> Action {
            .key(KeyStroke(key: key, modifiers: extra.union([.command])))
        }
        return [
            "page up": .key(KeyStroke(key: "pageup")), "page down": .key(KeyStroke(key: "pagedown")),
            "copy": command("c"), "copy that": command("c"), "copy this": command("c"), "copy it": command("c"),
            "paste": command("v"), "paste it": command("v"), "paste that": command("v"),
            "cut": command("x"), "undo": command("z"), "undo that": command("z"),
            "redo": command("z", [.shift]), "redo that": command("z", [.shift]),
            "select all": command("a"), "save": command("s"),
        ]
    }()
}
