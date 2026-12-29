import Foundation
import SwoopShared

/// Cuts what the user is saying into commands while they are still speaking.
///
/// It reads only the user's own words, and decides only where a command ends. Each command still goes through all the
/// safety checks. When in doubt it does not cut: the words then wait until the user has finished, and nothing is lost.
public enum CommandSplitter {
    /// Why a command must not start before the user has finished talking.
    public enum Wait: Equatable, Sendable {
        /// It may send, delete, close or save something, or do anything else that asks first.
        case risky
        /// It has a word such as "not" or "unless", and later words often change those commands.
        case limited
        /// The microphone would hear what it plays.
        case makesSound
    }

    public struct Cut: Equatable, Sendable {
        /// The command in the user's words, without "and then", "um" or "can you" in front.
        public let text: String
        /// How many words of the pending text it uses up, together with what was left out in front.
        public let wordCount: Int
        /// Nil when it may start at once.
        public let wait: Wait?
        /// It only opens things, so it makes sense even if the command before it failed.
        public let standsAlone: Bool
        /// It does not start like a command, so it may go on from the one before.
        public let isContinuation: Bool
        /// What was said after it takes it back, so it must wait until that has been read.
        public let isTakenBack: Bool
    }

    public enum Reading: Equatable, Sendable {
        case cut(Cut)
        /// Said about the commands. Uses up this many words.
        case control(SpokenControl, words: Int)
        /// A command or control may end here. Read again when the words have been the same for this much longer.
        case askAgain(after: Duration)
        /// Nothing can be cut from these words as they are. More words may change that.
        case untilTalkingEnds
        /// There is nothing but words such as "um" and "and then".
        case nothing
    }

    /// How long the words must stay the same when the next command has already begun.
    static let nextBegunPause: Duration = .milliseconds(300)
    /// The same for "stop" and the other controls.
    static let controlPause: Duration = .milliseconds(500)
    /// The same when nothing but the silence shows that the command is over.
    static let endPause: Duration = .seconds(2)
    /// The same for commands that must wait.
    static let carefulPause: Duration = .milliseconds(2500)
    /// More words than this without a command to cut are not commands.
    static let mostWords = 300

    /// Reads the first command or control. `quiet` is how long the words have been the same. After a cut, hand over its
    /// words and read again.
    public static func read(_ heard: HeardWords, unchangedFor quiet: Duration) -> Reading {
        let line = SpokenLine(heard)
        guard line.count <= mostWords else { return .untilTalkingEnds }
        let start = line.start(from: 0)
        guard start < line.count else { return .nothing }

        if let found = SpokenControl.find(in: line, from: start) {
            guard !heard.isUnsure || found.control.onlyStops else { return .untilTalkingEnds }
            let needed = found.control == .change ? endPause : controlPause
            guard line.isPause(after: found.end) || quiet >= needed else { return .askAgain(after: needed - quiet) }
            return .control(found.control, words: found.end)
        }
        guard !heard.isUnsure else { return .untilTalkingEnds }

        let next = ((start + 1)..<line.count).first { nextBegins(line, start, at: $0) }
        let takenBack = takenBackEnd(line, from: start, isEnd: false)
        if let end = [next, takenBack].compactMap({ $0 }).min() {
            guard quiet >= nextBegunPause else { return .askAgain(after: nextBegunPause - quiet) }
            return .cut(cut(line, start..<end, isTakenBack: end == takenBack))
        }

        let all = start..<line.count
        guard line.startsCommand(at: start), !isDictation(line, all), !isUnfinished(line, all) else {
            return .untilTalkingEnds
        }
        let last = cut(line, all)
        let needed = last.wait == nil ? openPause(last.text) ?? endPause : carefulPause
        guard line.isPause(after: line.count) || quiet >= needed else { return .askAgain(after: needed - quiet) }
        return .cut(last)
    }

    /// Whether the words end in something that only stops, such as "scratch that". It must be reached at once, however many
    /// commands come before it.
    public static func endsInStopping(_ heard: HeardWords) -> Bool {
        let line = SpokenLine(heard)
        let start = line.start(from: 0)
        guard start < line.count, line.count <= mostWords else { return false }
        return stops(line, from: start, isEnd: false) || takenBackEnd(line, from: start, isEnd: false) != nil
    }

    /// The control at the start, of those that only stop, when no more words come. For words that may be wrong.
    public static func leadingStop(_ heard: HeardWords) -> (control: SpokenControl, words: Int)? {
        let line = SpokenLine(heard)
        let start = line.start(from: 0)
        guard let found = SpokenControl.find(in: line, from: start, isEnd: true), found.control.onlyStops else { return nil }
        return (found.control, found.end)
    }

    /// Reads what is left when the user has finished talking: one command, whatever is in it, or the controls at its start
    /// or end. Hand over the words and read again.
    public static func last(_ heard: HeardWords) -> Reading {
        let line = SpokenLine(heard)
        let start = line.start(from: 0)
        guard start < line.count else { return .nothing }
        if let found = SpokenControl.find(in: line, from: start, isEnd: true) {
            return .control(found.control, words: found.end)
        }
        if line.count <= mostWords, let end = takenBackEnd(line, from: start, isEnd: true) {
            return .cut(cut(line, start..<end, isTakenBack: true))
        }
        return .cut(cut(line, start..<line.count))
    }

    // MARK: Where a command ends

    /// Whether the words from `start` to `end` are a whole command and another one begins after them.
    private static func nextBegins(_ line: SpokenLine, _ start: Int, at end: Int) -> Bool {
        let piece = start..<end
        if line.isNextCommand(at: end) { return isCommand(line, from: end) && !isUnfinished(line, piece) }
        guard line.startsCommand(at: start) else { return false }

        let connector = line.connector(at: end)
        let isNext: Bool
        if line.isPause(after: end) {
            isNext = line.startsCommand(at: line.start(from: end)) || isCommand(line, from: end)
        } else if connector > 0 || line.isSentenceEnd(after: end) {
            isNext = isCommand(line, from: end)
        } else if line.words[end] == "and" || line.tokens[end - 1].hasSuffix(",") {
            isNext = isOpen(spoken(line, piece)) && isOpenNext(line, from: end)
        } else {
            return false
        }
        guard isNext, !isDictation(line, piece), !isUnfinished(line, piece) else { return false }
        // "if it asks, then press Escape"
        return connector == 0 || !line.words[piece].contains(where: { CommandWords.conditions.contains($0) })
    }

    /// Whether something that only stops comes here, and nothing after it.
    private static func stops(_ line: SpokenLine, from index: Int, isEnd: Bool) -> Bool {
        guard let found = SpokenControl.find(in: line, from: line.start(from: index), isEnd: isEnd) else { return false }
        return found.end == line.count && found.control.onlyStops && found.control != .stopListening
    }

    /// Where the words end that are taken back at once: "undo and then scratch that". After a pause this counts for the
    /// user's own text as well.
    private static func takenBackEnd(_ line: SpokenLine, from start: Int, isEnd: Bool) -> Int? {
        guard start + 1 < line.count else { return nil }
        return ((start + 1)..<line.count).first { end in
            let isPause = line.isPause(after: end)
            guard isPause || line.connector(at: end) > 0 || line.isSentenceEnd(after: end) || line.isNextCommand(at: end),
                  stops(line, from: end, isEnd: isEnd) else { return false }
            return !isDictation(line, start..<end) || (isPause && !isUnfinished(line, start..<end))
        }
    }

    /// Whether a command with something to act on, or a control and nothing else, comes here.
    private static func isCommand(_ line: SpokenLine, from index: Int) -> Bool {
        let start = line.start(from: index)
        guard start < line.count else { return false }
        if line.startsCommand(at: start), line.count - start >= 2 || isInstant(line.words[start]) { return true }
        return SpokenControl.find(in: line, from: start).map { $0.end == line.count } ?? false
    }

    /// Whether "open ..." comes here, with a name.
    private static func isOpenNext(_ line: SpokenLine, from index: Int) -> Bool {
        let start = line.start(from: index)
        guard start < line.count else { return false }
        return !SpokenOpens.read(line.text(start..<line.count)).opens.isEmpty
    }

    /// Whether the words are clearly not a whole command yet.
    static func isUnfinished(_ line: SpokenLine, _ range: Range<Int>) -> Bool {
        let text = spoken(line, range)
        var words = SpokenLine(HeardWords(text)).words
        while let last = words.last, CommandWords.closing.contains(last) { words.removeLast() }
        guard let last = words.last else { return true }
        // "um" at the very end means that more is coming.
        if range.upperBound == line.count, CommandWords.hesitation.contains(line.words[range.upperBound - 1]) { return true }
        if isOpen(text) { return CommandWords.unfinishedNames.union(CommandWords.unfinished).contains(last) }
        if isInstant(text) { return false }
        if CommandWords.unfinished.contains(last), !CommandWords.finished.contains(words) { return true }
        if words.count == 1 || CommandWords.bareStems.contains(words) { return true }
        // "open Mail and then close": what to close is still to come.
        let isAfterJoin = words.count > 1 && ["and", "then"].contains(words[words.count - 2])
        return isAfterJoin && CommandWords.verbs.contains(last) && !isInstant(last)
    }

    /// Whether the user's own text, such as a message, is part of the words. It may hold anything, also "and then".
    static func isDictation(_ line: SpokenLine, _ range: Range<Int>) -> Bool {
        if isOpen(spoken(line, range)) { return false }
        return range.contains { index in
            if CommandWords.dictation.contains(line.words[index]) { return true }
            let isFirst = index == range.lowerBound || ["and", "then"].contains(line.words[index - 1])
            return isFirst && CommandWords.dictationVerbs.contains(line.words[index])
        }
    }

    // MARK: What a command is

    private static func cut(_ line: SpokenLine, _ range: Range<Int>, isTakenBack: Bool = false) -> Cut {
        let text = spoken(line, range)
        // What takes it back is read next, so it must not have started by then.
        let reason = Self.wait(for: text) ?? (isTakenBack ? .limited : nil)
        return Cut(
            text: text, wordCount: range.upperBound, wait: reason, standsAlone: reason == nil && isOpen(text),
            isContinuation: !line.startsCommand(at: range.lowerBound), isTakenBack: isTakenBack
        )
    }

    /// The words without "um" and the like, which stay only in the user's own text.
    private static func spoken(_ line: SpokenLine, _ range: Range<Int>) -> String {
        let isOwnText = range.contains { CommandWords.dictation.contains(line.words[$0]) }
        let kept = range.filter { isOwnText || !CommandWords.hesitation.contains(line.words[$0]) }
        let text = kept.map { line.tokens[$0] }.joined(separator: " ")
        return text.hasSuffix(",") ? String(text.dropLast()) : text
    }

    /// Why this command must wait for the end of talking. Nil when it need not.
    public static func wait(for text: String) -> Wait? {
        let words = SpokenLine(HeardWords(text)).words
        let phrase = words.filter { !CommandWords.closing.contains($0) }.joined(separator: " ")
        if CommandWords.harmless.contains(phrase) { return nil }
        func has(_ list: Set<String>) -> Bool { words.contains { list.contains($0) } }
        if isOpen(text) { return has(CommandWords.limits) ? .limited : nil }

        let plain = PlainText(text)
        let isRiskyKey = has(CommandWords.presses) && has(CommandWords.riskyKeys)
        if !plain.isReadable || !RiskWords.kinds(of: plain).isEmpty || has(CommandWords.risks) || isRiskyKey { return .risky }
        if has(CommandWords.limits) { return .limited }
        let playsRecording = has(CommandWords.recordings) && !has(CommandWords.quietVerbs)
        return has(CommandWords.sounds) || playsRecording ? .makesSound : nil
    }

    private static func isInstant(_ text: String) -> Bool { InstantCommands.action(for: text) != nil }

    /// Whether the words only open or bring up apps and the fixed websites.
    private static func isOpen(_ text: String) -> Bool {
        guard let action = InstantCommands.action(for: text) else { return OpenChain.read(text) != nil }
        switch action {
        case .openApp, .openSite: return true
        default: return false
        }
    }

    /// How long the name of something to open must stay the same. Nil when the words do anything else.
    private static func openPause(_ text: String) -> Duration? {
        guard isOpen(text) else { return nil }
        return (OpenChain.read(text) ?? SpokenOpens.read(text).opens).last?.pause ?? endPause
    }
}
