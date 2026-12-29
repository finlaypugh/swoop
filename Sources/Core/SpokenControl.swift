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

    /// How these words begin, after "um", "okay" and the like. Nil when they take nothing back. It is there from the
    /// first word on, long before it is clear what the user wants instead.
    public static func opening(of heard: HeardWords) -> Opening? {
        let line = SpokenLine(heard)
        var index = 0
        var saysNo = false
        var isJoined = false
        while index < line.count {
            let joins = saysNo ? 0 : line.leadingJoin(at: index)
            if joins > 0 {
                isJoined = true
                index += joins
                continue
            }
            if let found = match(line, at: index), found.control == nil || found.control == .stopListening { break }
            let next = index + 1 < line.count ? line.words[index + 1] : ""
            // "And then stop the music" is the next command, but "and then stop" is not.
            let isCommand = isJoined && !saysNo && namedThings.contains(next)
            switch line.words[index] {
            case "dont", "never": return .refusal
            case "do" where next == "not": return .refusal
            case "stop", "cancel": return isCommand ? nil : .refusal
            case "wait": return isCommand ? nil : .wait
            case "no", "nope": saysNo = true
            default: break
            }
            let length = max(line.length(of: changes, at: index), line.length(of: CommandWords.polite + fillers, at: index))
            guard length > 0 else { break }
            index += length
        }
        return saysNo ? .no : nil
    }

    private static let namedThings: Set<String> = ["the", "a", "an", "my", "for", "until", "till", "to"]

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
            "never mind", "nevermind", "forget it", "forget that", "forget about it", "abort", "quit it"
        )),
        (.hold, split(
            "no", "nope", "wait", "wait a second", "wait a sec", "wait a minute", "wait a moment", "wait there", "wait up",
            "hold on", "hold on a second", "hold on a sec", "hold on a minute", "hold on a moment", "hold it", "hang on",
            "hang on a second", "hang on a sec", "hang on a minute", "pause", "one second", "one moment", "one sec"
        )),
        (.goOn, split("continue", "resume", "go on", "carry on", "keep going", "go ahead")),
        (.callOff, split(
            "dont do that", "dont do it", "dont do this", "do not do that", "do not do it", "scratch that", "not that",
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
