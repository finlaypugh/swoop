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
    var onlyStops: Bool {
        switch self {
        case .stop, .hold, .callOff, .stopListening: return true
        case .goOn, .change: return false
        }
    }

    /// The control at the start of these words, and the number of words up to its end.
    /// `isEnd` says that the user has finished talking.
    static func find(in line: SpokenLine, from start: Int, isEnd: Bool = false) -> (control: SpokenControl, end: Int)? {
        guard start < line.count else { return nil }
        if let found = chain(in: line, from: start) { return found }
        if endsInStop(line, from: start) { return (.stop, line.count) }
        guard let end = changeEnd(in: line, from: start, isEnd: isEnd) else { return nil }
        return (.change, end)
    }

    /// Whether words that may be a control stand here.
    static func opens(_ line: SpokenLine, at index: Int) -> Bool {
        match(line, at: index) != nil || line.length(of: changes, at: index) > 0
    }

    // MARK: Whole phrases

    /// One or more control phrases and nothing else: "wait stop", "no no cancel that please". The strongest one counts.
    private static func chain(in line: SpokenLine, from start: Int) -> (control: SpokenControl, end: Int)? {
        var index = start
        var strongest: SpokenControl?
        var isOnlyNo = true
        while index < line.count {
            if let found = match(line, at: index) {
                guard let control = found.control else { return nil }
                if strongest.map({ rank(control) > rank($0) }) ?? true { strongest = control }
                isOnlyNo = isOnlyNo && ["no", "nope"].contains(line.words[index])
                index += found.length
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
            "dont", "dont do that", "dont do it", "dont do this", "do not", "do not do that", "do not do it", "scratch that",
            "not that", "not that one", "not this", "not this one", "leave it"
        )),
        (.stopListening, split(
            "stop listening", "microphone off", "mic off", "turn off the microphone", "turn the microphone off",
            "turn off the mic", "turn the mic off", "turn off microphone", "switch off the microphone",
            "switch the microphone off", "switch off the mic", "switch the mic off", "mute the microphone", "mute the mic",
            "mute yourself"
        )),
        (nil, split("dont stop", "dont wait", "dont cancel", "dont pause", "do not stop", "do not wait", "do not cancel")),
    ]
    private static let fillers: [[String]] = politeWords + CommandWords.hesitation.map { [$0] }
    private static let politeWords: [[String]] = [
        ["actually"], ["oh"], ["please"], ["thanks"], ["thank", "you"], ["now"], ["ok"], ["okay"],
    ]

    // MARK: Stop at the end

    /// "open Mail and, no, stop". Words that may belong to a name or to dictated text do not count, unless the user paused
    /// before them.
    private static func endsInStop(_ line: SpokenLine, from start: Int) -> Bool {
        guard !CommandSplitter.isDictation(line, start..<line.count) else { return false }
        if let pause = line.lastInnerPause, pause > start, let last = chain(in: line, from: line.start(from: pause)),
           last.control == .stop, last.end == line.count { return true }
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
