import Foundation
import SwoopShared

/// Simple requests that need no model. The result still goes through `StepGate` like any other action.
public enum InstantCommands {
    static let scrollAmount = 3
    /// Other ways to ask for an app or a website to be brought to the front.
    static let reachVerbs = ["switch over to", "switch to", "go to", "bring up"]

    /// The action the user asked for, or nil when the request is not one simple thing Swoop is sure about.
    /// "open Gmail" or "switch to Mail" gives an app to open even if there is no such app; when opening it fails, give
    /// the request to the model instead. `request` must be the user's own words, never text from the screen.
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
        let phrase = words.map { $0.lowercased() }.joined(separator: " ")
        if let action = fixed[phrase] { return action }

        if words.count > 1, ["open", "launch", "quit"].contains(first) {
            guard let name = appName(Array(words.dropFirst())) else { return nil }
            if first == "quit" { return ActionLimits.checked(.quitApp(name: name)) }
            if let site = Website(spoken: name) { return .openSite(site) }
            return ActionLimits.checked(.openApp(name: name))
        }
        for verb in reachVerbs where phrase.hasPrefix(verb + " ") {
            let rest = Array(words.dropFirst(verb.split(separator: " ").count))
            return reach(rest, isSwitch: verb.hasPrefix("switch"))
        }
        return scroll(phrase) ?? press(phrase)
    }

    /// Words that after "go to" or "switch to" more likely mean a place inside an app, a setting or a choice of model
    /// than an app. Some of them are also the end of an app's name, which would be opened by that word alone.
    private static let notDestinations: Set<String> = [
        "settings", "preferences", "options", "home", "inbox", "downloads", "documents", "desktop", "applications",
        "trash", "bin", "sent", "drafts", "spam", "junk", "archive", "library", "history", "bookmarks", "favorites",
        "favourites", "profile", "account", "checkout", "cart", "basket", "top", "bottom", "end", "beginning", "start",
        "back", "forward", "previous", "other", "one", "same", "line", "here", "there", "me", "him", "her", "them", "us",
        "sleep", "bed", "work", "mode", "view", "screen", "fullscreen", "full", "dark", "light", "private", "incognito",
        "volume", "brightness", "code", "editor", "player", "monitor", "access", "utility", "assistant",
        "haiku", "sonnet", "opus", "fable", "auto", "automatic", "model",
    ]

    /// "switch to" a website more likely means a tab that is already open, so the model looks for it.
    private static func reach(_ words: [String], isSwitch: Bool) -> Action? {
        guard !words.contains(where: { notDestinations.contains($0.lowercased()) }),
              let name = appName(words) else { return nil }
        if let site = Website(spoken: name) { return isSwitch ? nil : .openSite(site) }
        return ActionLimits.checked(.openApp(name: name))
    }

    /// Whether the request asked with one of the looser verbs, such as "go to". What follows those need not be an app,
    /// so the caller opens one only when it is installed, and gives the request to the model otherwise.
    public static func usesReachVerb(_ request: String) -> Bool {
        var words = request.lowercased().split { $0 == " " || ".!?".contains($0) }.map(String.init)
        if words.first == "please" { words.removeFirst() }
        let phrase = words.joined(separator: " ")
        return reachVerbs.contains { phrase.hasPrefix($0 + " ") }
    }

    /// Whether an instant action means in this app what the user asked for. Command and a square bracket go back and
    /// forward in a browser or Finder, and do other things elsewhere, such as moving text in an editor.
    public static func fits(_ action: Action, in app: AppInfo?) -> Bool {
        guard case .key(let stroke) = action, stroke.modifiers == [.command], ["[", "]"].contains(stroke.key) else {
            return true
        }
        guard let app else { return false }
        return AppKinds.isBrowser(app) || AppKinds.isFinder(app)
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
        "find", "play", "not", "dont", "without", "open", "launch", "quit", "close", "hide", "stop", "switch",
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
        case "a bit", "a little", "a little bit": amount = 1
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
            "new tab": command("t"), "open a new tab": command("t"),
            "go back": command("["), "go back a page": command("["),
            "go forward": command("]"), "go forward a page": command("]"),
        ]
    }()
}
