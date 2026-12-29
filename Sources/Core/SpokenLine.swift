import Foundation

/// Spoken words as `CommandSplitter` and `SpokenControl` read them: numbered, in lowercase, without punctuation.
struct SpokenLine {
    let tokens: [String]
    let words: [String]
    private let pauses: Set<Int>

    var count: Int { words.count }

    init(_ heard: HeardWords) {
        tokens = heard.text.split(whereSeparator: \.isWhitespace).map(String.init)
        words = tokens.map { token in
            token.lowercased().filter { $0 != "'" && $0 != "\u{2019}" }
                .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"\u{2026}\u{201C}\u{201D}"))
        }
        pauses = Set(heard.pauses)
    }

    /// Whether the user paused after this many words.
    func isPause(after count: Int) -> Bool { pauses.contains(count) }

    /// The last pause that has words after it.
    var lastInnerPause: Int? { pauses.filter { $0 > 0 && $0 < count }.max() }

    /// Whether a sentence ends after this many words. Only when Speech gives punctuation.
    func isSentenceEnd(after count: Int) -> Bool {
        guard count > 0, count < self.count, let last = tokens[count - 1].last, ".?!".contains(last) else { return false }
        let word = words[count - 1]
        return word.count > 1 && !word.contains(where: \.isNumber) && !word.contains(".") && !Self.abbreviations.contains(word)
    }

    func has(_ phrase: [String], at index: Int) -> Bool {
        index >= 0 && words[min(index, count)...].starts(with: phrase)
    }

    /// The length of the longest of these phrases that stands here, or 0.
    func length(of phrases: [[String]], at index: Int) -> Int {
        phrases.filter { has($0, at: index) }.map(\.count).max() ?? 0
    }

    func text(_ range: Range<Int>) -> String { tokens[range].joined(separator: " ") }

    /// Whether nothing but "please" and the like comes after this many words.
    func isOver(after index: Int) -> Bool { words[min(index, count)...].allSatisfy { CommandWords.closing.contains($0) } }

    // MARK: Between commands

    /// The length of words such as "and then" at this place, or 0.
    func leadingJoin(at index: Int) -> Int { length(of: Self.leadingJoins, at: index) }

    /// How many words at this place say that another command comes next, as "and then" does.
    func connector(at index: Int) -> Int {
        let found = length(of: Self.connectors, at: index)
        guard found > 0, index > 0 else { return found }
        let before = words[index - 1]
        let isPartOfPhrase = words[index] == "after" || has(["and", "after"], at: index)
            ? Self.beforeAfterThat.contains(before) : Self.beforeThen.contains(before)
        let isEveryNowAndThen = before == "now" && index > 1 && ["every", "just"].contains(words[index - 2])
        return isPartOfPhrase || isEveryNowAndThen ? 0 : found
    }

    /// "next command" on its own, not as something being talked about.
    func isNextCommand(at index: Int) -> Bool {
        has(Self.nextCommand, at: index) && (index == 0 || !CommandWords.unfinished.contains(words[index - 1]))
    }

    /// Where the command at this place really starts, after words such as "and then", "um" and "can you please". When
    /// no known command comes, only words such as "and then" are left out. Equals `count` when nothing else is there.
    func start(from index: Int) -> Int {
        var place = index
        var afterJoins: Int?
        while place < count {
            let joins = length(of: Self.leadingJoins, at: place)
            if joins > 0 {
                place += joins
                continue
            }
            if afterJoins == nil { afterJoins = place }
            if startsCommand(at: place) { return place }
            let polite = length(of: CommandWords.polite, at: place)
            guard polite > 0 else { break }
            place += polite
        }
        if place == count || SpokenControl.opens(self, at: place) { return place }
        return afterJoins ?? place
    }

    /// Whether a word that Swoop knows as the start of a command stands here.
    func startsCommand(at index: Int) -> Bool {
        guard index < count else { return false }
        let next = index + 1 < count ? words[index + 1] : ""
        if let needed = CommandWords.verbsWithNext[words[index]] { return needed.contains(next) }
        return CommandWords.verbs.contains(words[index])
    }

    private static let nextCommand = ["next", "command"]
    private static let connectors: [[String]] = [
        ["and", "then"], ["then"], ["after", "that"], ["and", "after", "that"], ["then", "after", "that"],
    ]
    private static let leadingJoins: [[String]] = connectors + [["and"], ["also"], ["and", "also"], nextCommand]
    private static let beforeThen: Set<String> = ["until", "till", "by", "since", "than", "if", "from"]
    private static let beforeAfterThat: Set<String> = [
        "one", "ones", "day", "week", "month", "year", "the", "right", "just", "soon", "page", "line", "thing",
    ]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "vs", "etc", "no", "inc", "ltd", "co", "corp", "jr", "sr", "dept", "approx",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]
}

/// The English words that `CommandSplitter` goes by. A command that starts with a word not listed here is never cut
/// off while the user is speaking.
enum CommandWords {
    static let verbs: Set<String> = [
        "open", "launch", "switch", "go", "bring", "scroll", "click", "press", "hit", "tap", "select", "highlight", "copy",
        "paste", "cut", "undo", "redo", "save", "close", "quit", "minimise", "minimize", "maximise", "maximize", "hide",
        "show", "find", "search", "look", "google", "read", "play", "pause", "resume", "stop", "cancel", "continue",
        "mute", "unmute", "turn", "set", "create", "make", "add", "delete", "remove", "move", "drag", "drop", "rename",
        "reply", "respond", "answer", "send", "email", "message", "text", "call", "tell", "ask", "note", "dictate", "type",
        "write", "say", "draft", "compose", "check", "tick", "untick", "uncheck", "toggle", "start", "refresh", "reload",
        "zoom", "download", "upload", "print", "buy", "order", "join", "fill", "enter", "change", "put", "insert", "replace",
        "summarise", "summarize", "explain", "translate", "use", "skip", "log", "sign", "submit", "post", "share",
        "install", "empty", "clear", "schedule", "remind", "expand", "collapse", "sort", "filter", "attach", "forward",
        "archive", "mark", "pin", "bookmark", "watch", "wait", "take", "get", "give", "duplicate", "merge", "export",
        "import", "restart", "lock", "shut",
    ]
    /// Words that start a command only when one of these comes next.
    static let verbsWithNext: [String: Set<String>] = [
        "right": ["click"], "double": ["click"], "page": ["up", "down"], "new": ["tab", "window", "folder", "document"],
    ]
    /// Hesitation, and polite words in front of a command.
    static let polite: [[String]] = politePhrases + hesitation.map { [$0] }
    private static let politePhrases: [[String]] = [
        ["please"], ["ok"], ["okay"], ["so"], ["well"], ["right"], ["now"], ["hey"], ["oh"], ["yeah"], ["just"], ["swoop"],
        ["can", "you"], ["could", "you"], ["would", "you"], ["will", "you"], ["can", "we"], ["lets"],
        ["i", "want", "you", "to"], ["i", "need", "you", "to"], ["id", "like", "you", "to"], ["go", "ahead", "and"],
        ["i", "want", "to"], ["i", "need", "to"], ["id", "like", "to"], ["first"],
    ]
    static let hesitation: Set<String> = ["um", "umm", "uh", "uhm", "er", "erm", "ah", "hmm", "mm"]
    /// Polite words that may follow a command.
    static let closing: Set<String> = ["please", "thanks", "now"]

    /// After these the user has more to say.
    static let unfinished: Set<String> = hesitation.union([
        "and", "then", "to", "the", "a", "an", "for", "with", "in", "on", "at", "of", "from", "by", "into", "onto", "about",
        "called", "named", "titled", "saying", "says", "say", "that", "but", "or", "if", "my", "your", "his", "her", "their",
        "our", "its", "as", "is", "are", "was", "than", "because", "so", "which", "who", "whose", "where", "when", "until",
        "till", "unless", "while", "after", "before", "without", "except", "not", "dont", "only", "also", "just", "very",
        "new", "next", "last", "first", "second", "third", "latest", "other", "same", "between", "through", "under", "some",
        "any", "every", "number", "like", "no", "actually", "wait", "sorry", "instead", "rather", "mean", "i", "can", "you",
    ])
    /// Whole endings that are complete although their last word is listed above.
    static let finished: [[String]] = [
        ["zoom", "in"], ["log", "in"], ["sign", "in"], ["copy", "that"], ["click", "that"], ["close", "that"],
        ["open", "that"], ["select", "that"], ["save", "that"], ["read", "that"], ["undo", "that"], ["do", "that"],
    ]
    /// Two words that are only the beginning of a command.
    static let bareStems: Set<[String]> = [
        ["bring", "up"], ["turn", "on"], ["turn", "off"], ["turn", "up"], ["turn", "down"], ["look", "up"], ["look", "at"],
        ["right", "click"], ["double", "click"], ["go", "up"], ["go", "down"], ["switch", "over"], ["set", "up"],
        ["fill", "out"], ["put", "down"], ["get", "me"], ["show", "me"], ["give", "me"], ["tell", "me"], ["find", "me"],
    ]
    /// First words of longer app names.
    static let unfinishedNames: Set<String> = [
        "system", "activity", "microsoft", "visual", "app", "adobe", "final", "logic", "apple", "disk", "font", "voice",
    ]

    /// What follows these is the user's own text, which may hold any words at all.
    static let dictation: Set<String> = [
        "say", "saying", "says", "write", "writing", "type", "typing", "reply", "replying", "respond", "responding", "tell",
        "telling", "message", "text", "note", "dictate", "called", "named", "titled", "name", "title", "subject", "caption",
        "rename", "comment", "ask", "asking", "remind", "reminder", "todo", "task", "tweet",
        "quote", "how", "what", "whats", "why", "who", "lyrics", "event", "appointment", "invite",
    ]
    /// The same, but only as the first word of a command: "press enter" is not dictation, "enter my name" is.
    static let dictationVerbs: Set<String> = [
        "email", "enter", "put", "fill", "add", "insert", "replace", "change", "google",
        "answer", "draft", "compose", "translate", "post", "schedule",
    ]

    /// Words that make a later "then" part of the same command: "if it asks, then press Escape".
    static let conditions: Set<String> = ["if", "when", "whenever", "unless", "until", "till", "once", "while"]
    /// What comes after these often changes the command.
    static let limits: Set<String> = conditions.union([
        "not", "dont", "never", "except", "only", "before", "without", "but", "no", "actually", "wait", "sorry", "instead",
        "rather", "mean", "unlike", "besides", "apart",
    ])
    /// Risky besides everything in `RiskWords`.
    static let risks: Set<String> = [
        "close", "save", "move", "rename", "cut", "drag", "drop", "replace", "merge", "archive", "lock", "shut", "turn",
        "cancel", "email", "message", "text", "tell", "mark",
    ]
    static let presses: Set<String> = ["press", "hit", "tap", "push"]
    static let riskyKeys: Set<String> = ["return", "enter", "delete", "backspace"]
    /// Harmless, although "forward" is a risky word.
    static let harmless: Set<String> = ["go forward", "go forward a page"]
    /// Swoop would hear the sound and could take it for the user.
    static let sounds: Set<String> = [
        "play", "unmute", "join", "watch", "listen", "ring", "aloud", "loud", "louder", "resume", "continue", "skip",
    ]
    /// Things that make a sound when they are clicked or started.
    static let recordings: Set<String> = [
        "music", "song", "video", "podcast", "radio", "movie", "film", "trailer", "episode", "playlist", "album", "track",
    ]
    static let quietVerbs: Set<String> = ["stop", "pause", "mute", "quit"]
}
