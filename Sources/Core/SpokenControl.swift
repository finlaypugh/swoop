import Foundation

/// Something the user says about the commands themselves.
///
/// None of these may ever answer a question from Swoop: "continue" is not a yes.
public enum SpokenControl: Equatable, Sendable {
    /// End everything, and forget what has not started.
    case stop
    /// Pause. Also "no" alone, which mostly has more after it.
    case hold
    /// Go on after a pause.
    case goOn
    /// Drop the last command.
    case callOff
    /// Change the last command: "no, the second one". The caller treats it as a new command when there is none.
    case change
    /// Switch the microphone off. Commands go on.
    case stopListening

    /// The control these words are, when they are nothing else. "stop the music" is not one.
    public static func read(_ text: String) -> SpokenControl? {
        let line = SpokenLine(HeardWords(text))
        let start = line.start(from: 0)
        guard let found = find(in: line, from: start, isEnd: true), found.end == line.count else { return nil }
        return found.control
    }

    /// Whether it only ever makes Swoop do less, so that it may be read from words that are unsure.
    public var onlyStops: Bool {
        switch self {
        case .stop, .hold, .callOff, .stopListening: return true
        case .goOn, .change: return false
        }
    }

    /// The control at the start of these words, and the number of words up to its end.
    /// `isEnd` says that the user has finished talking.
    static func find(in line: SpokenLine, from start: Int, isEnd: Bool = false) -> (control: SpokenControl, end: Int)? {
        guard start < line.count else { return nil }
        if let found = chain(in: line, from: start, isEnd: isEnd) { return found }
        if endsInStop(line, from: start) { return (.stop, line.count) }
        guard let end = changeEnd(in: line, from: start, isEnd: isEnd) else { return nil }
        return (.change, end)
    }

    /// Whether words that may be a control stand here.
    static func opens(_ line: SpokenLine, at index: Int) -> Bool {
        match(line, at: index) != nil || line.length(of: changes + refusals, at: index) > 0
    }

    /// How words begin that may take something back.
    public enum Opening: Equatable, Sendable {
        /// "No", which mostly changes the last command.
        case no
        /// "Don't", "never", "stop" or "cancel", also after "no".
        case refusal
        case wait
    }

    /// What words that begin like that turn out to be, once they are complete.
    public enum Meaning: Equatable, Sendable {
        /// About what Swoop is doing or was asked to do: "stop, that's wrong", "don't click that".
        case change
        /// Either. Nothing may go on until the user says so.
        case unclear
        /// Something else to do: "stop the music", "wait for the page to load".
        case command
    }

    /// How these words begin, after "um", "okay" and the like. Nil when they take nothing back. It is there from the
    /// first word on, long before it is clear what the user wants instead.
    public static func opening(of heard: HeardWords) -> Opening? { scan(SpokenLine(heard)).opening }

    /// What these words are, when they are all there. Nil when they do not begin like taking something back.
    /// `open` are the commands that are not done yet: "cancel the email" is about one that says "email".
    public static func meaning(of heard: HeardWords, open: [String] = []) -> Meaning? {
        let line = SpokenLine(heard)
        if remindsOnly(line, at: line.start(from: 0)) { return .command }
        let found = scan(line)
        guard let opening = found.opening, opening != .no else { return nil }
        var rest = Array(line.words[found.end...])
        while let last = rest.last, CommandWords.closing.contains(last) || CommandWords.hesitation.contains(last) {
            rest.removeLast()
        }
        let isAboutSwoop = rest.contains { aboutSwoop.contains($0) }
        if opening == .wait {
            let after = SpokenLine(HeardWords(line.text(found.end..<line.count)))
            if isAboutSwoop || scan(after).opening == .refusal { return .change }
            guard !found.saysNo, line.words[found.end - 1] == "wait", rest.count > 1, let first = rest.first,
                  ["for", "until", "till"].contains(first), rest != ["for", "it"],
                  !rest.contains(where: { moments.contains($0) }) else { return .unclear }
            return .command
        }
        guard found.isStopOrCancel, let first = rest.first, !isAboutSwoop else { return .change }
        if ["it", "its"].contains(first) || (rest.count == 1 && ["that", "this"].contains(first)) { return .change }
        if isDoing(first), !otherDoings.contains(first) { return .change }
        guard !found.saysNo else { return .unclear }

        let things = rest.filter { !owners.contains($0) }
        guard !things.isEmpty else { return .unclear }
        let asked = open.flatMap { SpokenLine(HeardWords($0)).words }
        let isNamed = things.contains { thing in
            unclearThings.contains(thing) || isDoing(thing) || asked.contains { isSameThing(thing, $0) }
        }
        if isNamed || ["that", "this"].contains(first) { return .unclear }
        return found.isJoined || owners.contains(first) || clearThings.contains(first) ? .command : .unclear
    }

    private struct Scan {
        var opening: Opening?
        /// Where the words end that say so.
        var end = 0
        var saysNo = false
        var isJoined = false
        var isStopOrCancel = false
    }

    private static func scan(_ line: SpokenLine) -> Scan {
        var scan = Scan()
        var index = 0
        func found(_ opening: Opening, _ length: Int, isStopOrCancel: Bool = false) -> Scan {
            scan.opening = opening
            scan.end = index + length
            scan.isStopOrCancel = isStopOrCancel
            return scan
        }
        while index < line.count {
            let joins = scan.saysNo ? 0 : line.leadingJoin(at: index)
            if joins > 0 {
                scan.isJoined = true
                index += joins
                continue
            }
            let phrase = match(line, at: index)
            if let phrase, phrase.control == nil || phrase.control == .stopListening { break }
            if remindsOnly(line, at: index) { break }
            switch line.words[index] {
            case "dont", "never": return found(.refusal, 1)
            case "do" where line.has(["do", "not"], at: index): return found(.refusal, 2)
            case "stop", "cancel": return found(.refusal, 1, isStopOrCancel: true)
            case "wait": return found(.wait, 1)
            case "no", "nope": scan.saysNo = true
            default:
                // "Hold on", "forget it". A single word such as "pause" mostly begins a command.
                guard let phrase, phrase.length > 1 else { break }
                if phrase.control == .hold { return found(.wait, phrase.length) }
                if phrase.control == .stop { return found(.refusal, phrase.length) }
            }
            let length = max(line.length(of: changes, at: index), line.length(of: CommandWords.polite + fillers, at: index))
            guard length > 0 else { break }
            index += length
        }
        if scan.saysNo { scan.opening = .no }
        return scan
    }

    /// "Don't forget to save it" asks for something.
    private static func remindsOnly(_ line: SpokenLine, at index: Int) -> Bool {
        line.length(of: [["dont", "forget"], ["do", "not", "forget"]], at: index) > 0
    }

    /// "Clicking", but not "meeting".
    private static func isDoing(_ word: String) -> Bool {
        word.count > 4 && word.hasSuffix("ing") && !["recording", "meeting", "briefing", "morning", "evening"].contains(word)
    }

    /// Whether two words may name the same thing, as "email" and "emails" do.
    private static func isSameThing(_ one: String, _ other: String) -> Bool {
        one == other || (min(one.count, other.count) >= 4 && (one.hasPrefix(other) || other.hasPrefix(one)))
    }

    private static let owners: Set<String> = ["the", "my", "a", "an", "our", "his", "her", "their"]
    /// Said about Swoop, or to it.
    private static let aboutSwoop: Set<String> = [
        "you", "your", "youre", "youve", "swoop", "i", "im", "ill", "ive", "id", "doing", "wrong", "thats", "whats", "what",
        "whatever", "dont", "no", "not", "never", "everything", "anything", "all", "there", "here", "task", "tasks",
        "command", "commands", "mistake",
    ]
    /// Swoop does nothing of the kind for long, or it may just as well be the one that does it.
    private static let otherDoings: Set<String> = [
        "recording", "playing", "streaming", "sharing", "downloading", "uploading", "printing",
    ]
    /// Things that may well be what Swoop is making or doing.
    private static let unclearThings: Set<String> = [
        "one", "ones", "rest", "other", "others", "last", "first", "second", "third", "next", "previous", "thing", "things",
        "search", "action", "step", "steps", "request", "job", "process", "work", "click", "clicks", "scroll", "message",
        "reply", "email", "mail", "text", "draft", "note", "post", "order", "payment", "purchase", "transfer",
        "download", "upload", "print", "copy", "move", "change", "changes", "edit", "form", "file", "invite", "invitation",
        "event", "appointment", "reservation", "reminder",
    ]
    /// Things that go on by themselves, so that even "stop music" is clear.
    private static let clearThings: Set<String> = [
        "recording", "music", "playback", "video", "song", "podcast", "radio", "timer", "alarm",
    ]
    /// After "wait for" or "wait until", these are about the user or a moment.
    private static let moments: Set<String> = [
        "me", "us", "we", "second", "seconds", "sec", "moment", "minute", "minutes", "bit", "now",
    ]

    // MARK: Whole phrases

    /// One or more control phrases and nothing else: "wait stop", "no no cancel that please". The strongest one counts.
    /// "Don't" alone counts only at the end: until then, what not to do may still come.
    private static func chain(
        in line: SpokenLine, from start: Int, isEnd: Bool = false
    ) -> (control: SpokenControl, end: Int)? {
        var index = start
        var strongest: SpokenControl?
        var isOnlyNo = true
        while index < line.count {
            if let found = match(line, at: index) {
                guard let control = found.control else { return nil }
                if strongest.map({ rank(control) > rank($0) }) ?? true { strongest = control }
                isOnlyNo = isOnlyNo && ["no", "nope"].contains(line.words[index])
                index += found.length
            } else if isEnd, line.isOver(after: index + line.length(of: refusals, at: index)),
                      line.length(of: refusals, at: index) > 0 {
                if strongest.map({ rank(.callOff) > rank($0) }) ?? true { strongest = .callOff }
                index = line.count
            } else {
                let filler = line.length(of: fillers, at: index)
                guard filler > 0 else { break }
                index += filler
            }
            // The user may stop here and go on with something else.
            if index < line.count, let strongest, !isOnlyNo {
                let goesOn = line.connector(at: index) > 0 || line.isNextCommand(at: index)
                if goesOn || line.isPause(after: index) || line.isSentenceEnd(after: index) { return (strongest, index) }
            }
        }
        guard index == line.count, let strongest else { return nil }
        return (strongest, index)
    }

    private static func rank(_ control: SpokenControl) -> Int {
        switch control {
        case .change: return 0
        case .goOn: return 1
        case .hold: return 2
        case .stopListening: return 3
        case .callOff: return 4
        case .stop: return 5
        }
    }

    /// The longest phrase at this place. Its control is nil when it is known not to be one.
    private static func match(_ line: SpokenLine, at index: Int) -> (control: SpokenControl?, length: Int)? {
        var best: (control: SpokenControl?, length: Int)?
        for (control, phrases) in table {
            let length = line.length(of: phrases, at: index)
            if length > best?.length ?? 0 { best = (control, length) }
        }
        return best
    }

    private static func split(_ phrases: String...) -> [[String]] {
        phrases.map { $0.split(separator: " ").map(String.init) }
    }

    private static let table: [(control: SpokenControl?, phrases: [[String]])] = [
        (.stop, split(
            "stop", "stop it", "stop that", "stop this", "stop there", "stop everything", "stop all", "stop all of it",
            "stop doing that", "cancel", "cancel it", "cancel that", "cancel this", "cancel everything", "cancel all",
            "never mind", "nevermind", "never mind that", "nevermind that", "forget it", "forget that", "forget about it", "abort", "quit it"
        )),
        (.hold, split(
            "no", "nope", "wait", "wait a second", "wait a sec", "wait a minute", "wait a moment", "wait there", "wait up", "hold up",
            "hold on", "hold on a second", "hold on a sec", "hold on a minute", "hold on a moment", "hold it", "hang on",
            "hang on a second", "hang on a sec", "hang on a minute", "pause", "one second", "one moment", "one sec"
        )),
        (.goOn, split("continue", "resume", "go on", "carry on", "keep going", "go ahead")),
        (.callOff, split(
            "dont do that", "dont do it", "dont do this", "do not do that", "do not do it", "scratch that", "strike that",
            "ignore that", "not that",
            "not that one", "not this", "not this one", "leave it"
        )),
        (.stopListening, split(
            "stop listening", "microphone off", "mic off", "turn off the microphone", "turn the microphone off",
            "turn off the mic", "turn the mic off", "turn off microphone", "switch off the microphone",
            "switch the microphone off", "switch off the mic", "switch the mic off", "mute the microphone", "mute the mic",
            "mute yourself"
        )),
        (nil, split("dont stop", "dont wait", "dont cancel", "dont pause", "do not stop", "do not wait", "do not cancel")),
    ]
    private static let refusals: [[String]] = [["dont"], ["do", "not"]]
    private static let fillers: [[String]] = politeWords + CommandWords.hesitation.map { [$0] }
    private static let politeWords: [[String]] = [
        ["actually"], ["oh"], ["please"], ["thanks"], ["thank", "you"], ["now"], ["ok"], ["okay"],
    ]

    // MARK: Stop at the end

    /// "open Mail and, no, stop". Words that may belong to a name or to dictated text do not count, unless the user paused
    /// before them. Then even a message that ends in "stop" is given up: better that than a "stop" that does nothing.
    private static func endsInStop(_ line: SpokenLine, from start: Int) -> Bool {
        if let pause = line.lastInnerPause, pause > start, let last = chain(in: line, from: line.start(from: pause)),
           last.control == .stop, last.end == line.count,
           !CommandSplitter.isDictation(line, start..<pause) || !CommandSplitter.isUnfinished(line, start..<pause) {
            return true
        }
        guard !CommandSplitter.isDictation(line, start..<line.count) else { return false }
        var end = line.count
        while end > start, CommandWords.closing.contains(line.words[end - 1]) { end -= 1 }
        let length = stopEndings.filter { end - $0.count > start && line.has($0, at: end - $0.count) }.map(\.count).max() ?? 0
        guard length > 0, !namingVerbs.contains(line.words[start]) else { return false }
        return !beforeNamedStop.contains(line.words[end - length - 1])
    }

    private static let stopEndings: [[String]] = [
        ["stop"], ["never", "mind"], ["nevermind"], ["cancel", "that"], ["stop", "that"], ["stop", "it"],
    ]
    /// After these, "stop" is likely part of what is looked for.
    private static let namingVerbs: Set<String> = [
        "play", "search", "find", "look", "google", "click", "press", "hit", "tap", "select", "highlight", "watch", "copy",
        "read", "explain", "get", "show",
    ]
    private static let beforeNamedStop: Set<String> = [
        "the", "a", "an", "to", "called", "bus", "train", "tram", "next", "last", "first", "full", "non", "pit", "dont", "not",
        "never", "cant", "wont", "one", "this", "my", "press", "click", "hit", "tap", "for", "or", "door", "tab", "until",
        "when", "that", "it", "will",
    ]

    // MARK: Changes

    private static let changes: [[String]] = [
        ["no"], ["nope"], ["actually"], ["instead"], ["sorry"], ["i", "mean"], ["i", "meant"], ["rather"], ["not", "that"],
    ]
    /// After "no" or "actually" these are an answer or a remark, not a change.
    private static let remarks: Set<String> = [
        "yes", "yeah", "yep", "problem", "problems", "worries", "thanks", "thank", "idea", "one", "way", "need", "matter",
        "sure", "fine", "good", "great", "ok", "okay", "thats", "its", "i", "im",
    ]

    private static func changeEnd(in line: SpokenLine, from start: Int, isEnd: Bool) -> Int? {
        var index = start
        while true {
            let length = max(line.length(of: changes, at: index), line.length(of: fillers, at: index))
            if length == 0 { break }
            index += length
        }
        guard line.length(of: changes, at: start) > 0, index < line.count, !remarks.contains(line.words[index]) else {
            return nil
        }
        if isEnd { return line.count }
        let later = (index + 1)..<line.count
        let end = later.first { line.isPause(after: $0) && line.startsCommand(at: line.start(from: $0)) } ?? line.count
        let isWhole = !CommandSplitter.isDictation(line, start..<end) && !CommandSplitter.isUnfinished(line, start..<end)
        return isWhole ? end : nil
    }
}
