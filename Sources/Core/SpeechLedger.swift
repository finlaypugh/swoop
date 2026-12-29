import Foundation

/// The words the user has said that have not been handed over as a command yet.
public struct HeardWords: Equatable, Sendable {
    public let text: String
    /// How many of the words come before each pause. The last one equals the number of words when the user has paused
    /// after all of them.
    public let pauses: [Int]
    /// Speech may have changed or lost some of the words, so no command may be cut from them.
    public let isUnsure: Bool

    public init(_ text: String, pauses: [Int] = [], isUnsure: Bool = false) {
        self.text = text
        self.pauses = pauses
        self.isUnsure = isUnsure
    }
}

/// Keeps track of which spoken words were already handed over as commands, while Speech keeps changing its text.
///
/// Speech sends its whole text again and again. It rewords what it sent before, and after a pause it may either go on
/// with the same text or start again from nothing. Both are handled here, so that no word is handed over twice and none
/// disappears. Where the two cannot be told apart, `pending` is unsure and nothing may be cut from it.
///
/// Give it the results of one recording only. Results of an older recognition request must be dropped by the caller.
public struct SpeechLedger: Sendable {
    /// What came with a text.
    public enum Mark: Equatable, Sendable {
        case partial
        /// Speech said that a phrase ended: a result that is not final, but has `speechRecognitionMetadata`.
        case phraseEnd
        /// The last result, without an error.
        case final
    }

    public enum Change: Equatable, Sendable {
        /// Words that were handed over are heard differently now. Small changes do not alter what was asked for.
        case reworded(piece: Int, text: String, isSmall: Bool)
        /// What was handed over cannot be found in the text any more. `pending` then holds all of the text, which may
        /// repeat words that were handed over, and stays unsure.
        case lost
        /// The same words came once more after a pause. They may be a repeat by Speech or by the user, and are not
        /// counted as new words. Told once, but every time when they stop something: stopping twice does no harm.
        case heardAgain(String)
    }

    private struct Word: Sendable {
        let text: String
        /// The word without capitals, accents and punctuation.
        let key: String
        var isBeforePause = false
    }

    private struct Piece: Sendable {
        let id: Int
        /// Words of this piece from before Speech started its text again. They cannot change any more.
        let head: [Word]
        /// Where the piece ends in `phrase`. It starts where the piece before it ends.
        var end: Int
    }

    /// The piece handed over last, as far as it can no longer change.
    private struct Settled: Sendable {
        let id: Int
        let words: [Word]
    }

    /// A text that is only the beginning of the one before. Either Speech took words back or the user started again.
    private struct Held: Sendable {
        let words: [Word]
        let isAfterPhrase: Bool
        let since: ContinuousClock.Instant
    }

    private enum Verdict {
        case goesOn(WordAlignment)
        case startsAgain(isSure: Bool)
        case isRepeat
        case isUnclear
    }

    /// No new words for this long is a pause.
    static let pause: Duration = .seconds(1)
    /// A phrase that ends sooner than this after its last new word was cut off by Speech, not by a pause.
    static let shortestPause: Duration = .milliseconds(800)
    /// Within this time after the end of a phrase, Speech may still send that phrase once more.
    static let echo: Duration = .milliseconds(700)

    /// Whether Speech starts its text again after a pause on this Mac. Nil until it has shown one or the other. It can
    /// be given to the ledger of the next recording.
    public private(set) var startsAgainAfterPause: Bool?
    /// Speech has finished with the last words, so they will not change or go on.
    public private(set) var isSettled = false

    /// Words from before Speech started again that were not handed over.
    private var carried: [Word] = []
    /// The text since Speech last started again.
    private var phrase: [Word] = []
    /// How many words of `phrase` were handed over.
    private var takenCount = 0
    private var pieces: [Piece] = []
    private var settled: Settled?
    private var held: Held?
    private var isUnsure = false
    /// The keys of the latest text, to see whether a new one says anything new.
    private var latest: [String] = []
    private var changedAt: ContinuousClock.Instant?
    /// When the phrase ended, until other words come.
    private var phraseEndedAt: ContinuousClock.Instant?
    private var endedInPause = false
    private var hasToldRepeat = false

    public init(startsAgainAfterPause: Bool? = nil) {
        self.startsAgainAfterPause = startsAgainAfterPause
    }

    /// What was said and not handed over.
    public var pending: HeardWords {
        let words: [Word] = carried + Array(phrase.dropFirst(takenCount)) + (held?.words ?? [])
        return HeardWords(
            Self.text(words),
            pauses: words.indices.filter { words[$0].isBeforePause }.map { $0 + 1 },
            isUnsure: isUnsure || held != nil
        )
    }

    /// How long the words have been the same. Changed capitals and punctuation do not count.
    public func unchangedTime(at now: ContinuousClock.Instant) -> Duration {
        changedAt.map { $0.duration(to: now) } ?? .zero
    }

    /// Hands over the first words of `pending`. Taking more words for the piece handed over last makes it longer.
    public mutating func take(words count: Int, as piece: Int) {
        // Words that are unclear can only be taken by a "stop" or the like. They then count as new ones.
        if let held, count > carried.count + phrase.count - takenCount {
            closePhrase(isPause: false)
            phrase = held.words
            self.held = nil
            phraseEndedAt = nil
            isUnsure = true
        }
        let fromCarried = min(max(count, 0), carried.count)
        let fromPhrase = min(max(count, 0) - fromCarried, phrase.count - takenCount)
        guard fromCarried + fromPhrase > 0 else { return }
        takenCount += fromPhrase
        if let last = pieces.indices.last, pieces[last].id == piece {
            pieces[last].end = takenCount
            return
        }
        var head = Array(carried.prefix(fromCarried))
        carried.removeFirst(fromCarried)
        if let settled, settled.id == piece { head = settled.words + head }
        if fromPhrase > 0 {
            pieces.append(Piece(id: piece, head: head, end: takenCount))
        } else {
            settled = Settled(id: piece, words: head)
        }
    }

    /// Takes in the whole text of a result, and returns what it changes about the words handed over before.
    public mutating func hear(_ text: String, _ mark: Mark = .partial, at now: ContinuousClock.Instant) -> [Change] {
        let new = Self.words(text)
        let quiet = unchangedTime(at: now)
        var changes: [Change] = []
        // An empty text after some words takes nothing back.
        if !new.isEmpty { changes = take(in: new, text, mark, quiet: quiet, at: now) }
        guard mark != .partial else { return changes }

        let isInPause = mark == .final || quiet >= Self.shortestPause
        if isInPause, let last = phrase.indices.last { phrase[last].isBeforePause = true }
        if isInPause, !new.isEmpty { isSettled = true }
        phraseEndedAt = now
        endedInPause = isInPause
        return changes
    }

    private mutating func take(
        in new: [Word], _ text: String, _ mark: Mark, quiet: Duration, at now: ContinuousClock.Instant
    ) -> [Change] {
        var changes: [Change] = []
        let keys = new.map(\.key)
        var hasChanged = keys != latest
        latest = keys
        switch judge(new, mark, quiet: quiet, at: now) {
        case .isRepeat:
            held = nil
            if !hasToldRepeat || Self.stops(text) { changes = [.heardAgain(text)] }
            hasToldRepeat = true
            return changes
        case .isUnclear:
            held = Held(words: new, isAfterPhrase: held?.isAfterPhrase ?? (phraseEndedAt != nil), since: held?.since ?? now)
        case .goesOn(let fit):
            held = nil
            if phraseEndedAt != nil, phrase.count >= 3, fit.exactCount == phrase.count, new.count > phrase.count {
                startsAgainAfterPause = false
            }
            // Where Speech marks nothing, silence before new words is a pause all the same. "Stop" may come after it.
            if quiet >= Self.pause, new.count > phrase.count, let last = phrase.indices.last {
                phrase[last].isBeforePause = true
            }
            changes = reword(new, fit)
            // Without a sign from Speech, a second "stop" looks the same as the first.
            if !hasChanged, mark == .partial, quiet >= Self.pause, takenCount == phrase.count, Self.stops(text) {
                changes.append(.heardAgain(text))
            }
            if hasChanged { phraseEndedAt = nil }
        case .startsAgain(let isSure):
            held = nil
            if isSure, let first = phrase.first, first.key != new.first?.key { startsAgainAfterPause = true }
            if !isSure { isUnsure = true }
            closePhrase(isPause: (phraseEndedAt != nil && endedInPause) || quiet >= Self.pause)
            phrase = new
            phraseEndedAt = nil
            hasChanged = true
        }
        if hasChanged {
            changedAt = now
            isSettled = false
            hasToldRepeat = false
        }
        return changes
    }

    private static func stops(_ text: String) -> Bool { SpokenControl.read(text)?.onlyStops == true }

    /// Speech was given a new request, so its next text starts from nothing. What was heard stands as it is.
    /// `dropsPending` forgets what was not handed over, for when sound was lost in between.
    public mutating func startAgain(dropsPending: Bool = false) {
        closePhrase(isPause: true)
        if let held {
            phrase = held.words
            self.held = nil
            closePhrase(isPause: true)
            isUnsure = true
        }
        if dropsPending {
            carried = []
            isUnsure = false
        }
        latest = []
        phraseEndedAt = nil
        isSettled = true
        hasToldRepeat = false
    }

    /// Keeps what was not handed over, before Speech's text starts again.
    private mutating func closePhrase(isPause: Bool) {
        if let last = pieces.last {
            let start = pieces.count > 1 ? pieces[pieces.count - 2].end : 0
            settled = Settled(id: last.id, words: last.head + Array(phrase[start..<last.end]))
        }
        var rest = Array(phrase.dropFirst(takenCount))
        if isPause, let last = rest.indices.last { rest[last].isBeforePause = true }
        carried += rest
        pieces = []
        takenCount = 0
        phrase = []
    }

    // MARK: Going on or starting again

    private func judge(_ new: [Word], _ mark: Mark, quiet: Duration, at now: ContinuousClock.Instant) -> Verdict {
        let old = phrase
        guard !old.isEmpty else { return .startsAgain(isSure: true) }
        let (oldKeys, newKeys) = (old.map(\.key), new.map(\.key))
        guard let fit = WordAlignment(from: oldKeys, to: newKeys) else { return .startsAgain(isSure: false) }
        let isFinal = mark == .final
        let isSame = oldKeys == newKeys
        let keepsMost = fit.exactCount * 4 >= old.count * 3
        let resembles = fit.foundCount * 4 >= old.count * 3
        let isBeginning = Self.isBeginning(newKeys, of: oldKeys)

        if let held {
            if isBeginning {
                if isFinal { return .startsAgain(isSure: false) }
                // A second phrase has ended, so the user did say these words after the first.
                let isPhrase = mark == .phraseEnd && held.isAfterPhrase && held.since.duration(to: now) >= Self.echo
                return isPhrase ? .startsAgain(isSure: true) : .isUnclear
            }
            if isSame, held.isAfterPhrase { return .isRepeat }
            return keepsMost ? .goesOn(fit) : .startsAgain(isSure: held.isAfterPhrase)
        }

        if let phraseEndedAt {
            let isEcho = isFinal || phraseEndedAt.duration(to: now) < Self.echo
            if isSame {
                if isEcho { return .goesOn(fit) }
                return startsAgainAfterPause == true ? .startsAgain(isSure: true) : .isRepeat
            }
            let addsToAll = old.count >= 3 && fit.exactCount == old.count && new.count > old.count
            if startsAgainAfterPause == true, !isEcho, !addsToAll { return .startsAgain(isSure: true) }
            if isEcho, new.count >= 2, new.count < old.count, oldKeys.suffix(new.count).elementsEqual(newKeys) {
                return .isRepeat
            }
            if isBeginning {
                if isFinal { return .goesOn(fit) }
                let isNewStart = startsAgainAfterPause != false && new.count * 2 <= old.count
                return isNewStart ? .startsAgain(isSure: true) : .isUnclear
            }
            return keepsMost || (resembles && isEcho) ? .goesOn(fit) : .startsAgain(isSure: true)
        }

        if quiet >= Self.pause {
            if isBeginning {
                let isNewStart = !isFinal && startsAgainAfterPause != false && new.count * 2 <= old.count
                return isNewStart ? .startsAgain(isSure: true) : .goesOn(fit)
            }
            if keepsMost || resembles { return .goesOn(fit) }
            let isOther = fit.foundCount * 2 < old.count || new.count * 2 <= old.count
            return isOther ? .startsAgain(isSure: !isFinal) : .goesOn(fit)
        }

        let (oldLength, newLength) = (oldKeys.joined().count, newKeys.joined().count)
        let isMuchShorter = oldLength >= 12 && newLength * 2 <= oldLength
        if isBeginning { return isMuchShorter && !isFinal ? .isUnclear : .goesOn(fit) }
        if fit.foundCount * 2 >= old.count { return .goesOn(fit) }
        // The first word or two are often guessed wrong and replaced.
        let isFirstGuess = takenCount == 0 && (old.count == 1 || (old.count == 2 && newLength >= oldLength))
        let sharesNothing = fit.foundCount == 0 && !isFirstGuess
        return isMuchShorter || sharesNothing ? .startsAgain(isSure: false) : .goesOn(fit)
    }

    /// Whether the new text is shorter and says the same as the old one began with.
    private static func isBeginning(_ new: [String], of old: [String]) -> Bool {
        guard new.count < old.count, new.first == old.first else { return false }
        guard let fit = WordAlignment(from: new, to: old) else { return false }
        return fit.exactCount * 4 >= new.count * 3
    }

    // MARK: Changed words

    /// Puts the new text in place of the old one, and finds the words that were handed over in it.
    private mutating func reword(_ text: [Word], _ fit: WordAlignment) -> [Change] {
        var new = text
        for index in phrase.indices where phrase[index].isBeforePause && fit.ends[index] > 0 {
            new[fit.ends[index] - 1].isBeforePause = true
        }
        guard takenCount > 0 else {
            phrase = new
            return []
        }
        // Speech took back words that were handed over. They are remembered, because they mostly come back.
        if fit.kinds[takenCount - 1] == .gone, fit.ends[takenCount - 1] == new.count {
            phrase = Array(phrase.prefix(takenCount))
            return []
        }
        var changes: [Change] = []
        var moved = pieces
        var (oldStart, newStart) = (0, 0)
        for index in pieces.indices {
            let piece = pieces[index]
            var newEnd = max(newStart, fit.ends[piece.end - 1])
            // Words put in before the next known word go with this piece: "Chrome" became "Chrome Canary".
            if piece.end < phrase.count, fit.kinds[piece.end] == .exact {
                while newEnd < fit.starts[piece.end], !Self.joins.contains(new[newEnd].key) { newEnd += 1 }
            }
            let found = (oldStart..<piece.end).filter { fit.kinds[$0] == .exact || fit.kinds[$0] == .close }.count
            guard found * 2 >= piece.end - oldStart else {
                isUnsure = true
                pieces = []
                takenCount = 0
                phrase = new
                return [.lost]
            }
            let before = Self.withoutJoins(piece.head + Array(phrase[oldStart..<piece.end]))
            let after = Self.withoutJoins(piece.head + Array(new[newStart..<newEnd]))
            if before.map(\.key).joined() != after.map(\.key).joined() {
                let isSmall = Self.gist(before) == Self.gist(after)
                changes.append(.reworded(piece: piece.id, text: Self.text(after), isSmall: isSmall))
            }
            moved[index].end = newEnd
            (oldStart, newStart) = (piece.end, newEnd)
        }
        pieces = moved
        takenCount = newStart
        phrase = new
        return changes
    }

    private static let joins: Set<String> = ["and", "then"]
    /// Words that do not alter what was asked for.
    private static let smallWords: Set<String> = ["a", "an", "the", "please", "um", "uh", "er", "erm", "hmm"]

    private static func withoutJoins(_ words: [Word]) -> [Word] {
        var result = words[...]
        while let first = result.first, joins.contains(first.key) { result.removeFirst() }
        while let last = result.last, joins.contains(last.key) { result.removeLast() }
        return Array(result)
    }

    /// The words that matter, without a plural "s".
    private static func gist(_ words: [Word]) -> String {
        words.map(\.key).filter { !smallWords.contains($0) }
            .map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
            .joined()
    }

    private static func text(_ words: [Word]) -> String { words.map(\.text).joined(separator: " ") }

    // MARK: Words

    private static let numbers: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7",
        "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
    ]

    private static let marks: Set<Character> = [
        ".", ",", "!", "?", ";", ":", "-", "\"", "'",
        "\u{2026}", "\u{2013}", "\u{2014}", "\u{2018}", "\u{2019}", "\u{201C}", "\u{201D}",
    ]

    private static func words(_ text: String) -> [Word] {
        var result: [Word] = []
        for token in text.split(whereSeparator: \.isWhitespace) {
            let folded = token.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            let key = folded.filter { $0.isLetter || $0.isNumber }
            if !key.isEmpty {
                result.append(Word(text: String(token), key: numbers[key] ?? key))
            } else if token.contains(where: { !marks.contains($0) }) {
                // A sign on its own, such as "+".
                result.append(Word(text: String(token), key: folded))
            } else if let last = result.last {
                // Punctuation on its own belongs to the word before it.
                result[result.count - 1] = Word(text: last.text + String(token), key: last.key)
            }
        }
        return result
    }
}

/// Lines up an older text with the beginning of a newer one, with the fewest changes.
struct WordAlignment {
    enum Kind: Equatable { case exact, close, different, gone }

    /// For every old word, where its counterpart starts and ends in the new text.
    private(set) var starts: [Int]
    private(set) var ends: [Int]
    private(set) var kinds: [Kind]

    var exactCount: Int { kinds.filter { $0 == .exact }.count }
    var foundCount: Int { kinds.filter { $0 == .exact || $0 == .close }.count }

    private enum Step { case none, pair, split, merge, gone, added }

    /// Most combinations looked at, so that a long text cannot hold up the app.
    static let largest = 60_000
    private static let addedCost = 3
    private static let closeCost = 3
    private static let differentCost = 5
    /// More than a different word, or else the last word would be dropped and its replacement taken as new.
    private static let goneCost = 6
    /// Between alignments that cost the same, the one with more equal words wins.
    private static let costUnit = 100_000

    /// Nil when too much changed in a very long text.
    init?(from old: [String], to new: [String]) {
        var same = 0
        while same < old.count, same < new.count, old[same] == new[same] { same += 1 }
        starts = Array(0..<same)
        ends = starts.map { $0 + 1 }
        kinds = Array(repeating: .exact, count: same)
        let (rows, columns) = (old.count - same, new.count - same)
        guard rows > 0 else { return }
        let width = columns + 1
        guard (rows + 1) * width <= Self.largest else { return nil }

        var costs = Array(repeating: Int.max, count: (rows + 1) * width)
        var steps = Array(repeating: Step.none, count: costs.count)
        var fits = Array(repeating: Kind.different, count: costs.count)
        costs[0] = 0
        func offer(_ row: Int, _ column: Int, _ cost: Int, _ step: Step, _ kind: Kind) {
            let place = row * width + column
            guard cost < costs[place] else { return }
            costs[place] = cost
            steps[place] = step
            fits[place] = kind
        }
        for row in 0...rows {
            for column in 0...columns {
                let here = costs[row * width + column]
                if column < columns { offer(row, column + 1, here + Self.addedCost * Self.costUnit, .added, .different) }
                guard row < rows else { continue }
                offer(row + 1, column, here + Self.goneCost * Self.costUnit, .gone, .gone)
                guard column < columns else { continue }
                let (oldWord, newWord) = (old[same + row], new[same + column])
                let kind = Self.compare(oldWord, newWord, allowing: 2)
                offer(row + 1, column + 1, here + Self.cost(kind), .pair, kind)
                if column + 1 < columns {
                    let kind = Self.compare(oldWord, newWord + new[same + column + 1], allowing: 4)
                    if kind != .different { offer(row + 1, column + 2, here + Self.cost(kind), .split, kind) }
                }
                if row + 1 < rows {
                    let kind = Self.compare(oldWord + old[same + row + 1], newWord, allowing: 4)
                    if kind != .different { offer(row + 2, column + 1, here + Self.cost(kind), .merge, kind) }
                }
            }
        }

        // Whatever follows in the new text is new.
        var column = 0
        for candidate in 0...columns where costs[rows * width + candidate] <= costs[rows * width + column] {
            column = candidate
        }
        var row = rows
        var found: [(start: Int, end: Int, kind: Kind)] = []
        while row > 0 || column > 0 {
            let place = row * width + column
            let kind = fits[place]
            switch steps[place] {
            case .pair:
                (row, column) = (row - 1, column - 1)
                found.append((column, column + 1, kind))
            case .split:
                (row, column) = (row - 1, column - 2)
                found.append((column, column + 2, kind))
            case .merge:
                (row, column) = (row - 2, column - 1)
                found.append((column, column + 1, kind))
                found.append((column, column + 1, kind))
            case .gone:
                row -= 1
                found.append((column, column, .gone))
            case .added:
                column -= 1
            case .none:
                return nil
            }
        }
        for word in found.reversed() {
            starts.append(same + word.start)
            ends.append(same + word.end)
            kinds.append(word.kind)
        }
    }

    private static func cost(_ kind: Kind) -> Int {
        switch kind {
        case .exact: return -1
        case .close: return closeCost * costUnit
        case .different, .gone: return differentCost * costUnit
        }
    }

    /// Close words differ in at most one letter out of `share`. A number is never close to another.
    private static func compare(_ one: String, _ other: String, allowing share: Int) -> Kind {
        if one == other { return .exact }
        let (first, second) = (Array(one), Array(other))
        let longest = max(first.count, second.count)
        guard abs(first.count - second.count) * share <= longest,
              !first.contains(where: \.isNumber), !second.contains(where: \.isNumber) else { return .different }
        var line = Array(0...second.count)
        for (row, letter) in first.enumerated() {
            var corner = line[0]
            line[0] = row + 1
            for column in second.indices {
                let above = line[column + 1]
                line[column + 1] = min(corner + (letter == second[column] ? 0 : 1), above + 1, line[column] + 1)
                corner = above
            }
        }
        return line[second.count] * share <= longest ? .close : .different
    }
}
