import Foundation
@testable import SwoopCore

/// Plays back what Speech would send while someone talks, and cuts commands from it the way the app is meant to:
/// after every result, and again whenever `CommandSplitter` asks for it. No real time passes.
struct Talk {
    /// How Speech behaves at a pause.
    enum Style: CaseIterable {
        /// The text goes on, and nothing marks the pause.
        case growing
        /// The text goes on, and the end of the phrase is marked.
        case growingMarked
        /// The text starts again after a marked end.
        case restartingMarked
        /// The text starts again without a sign.
        case restarting

        var isMarked: Bool { self == .growingMarked || self == .restartingMarked }
        var restarts: Bool { self == .restarting || self == .restartingMarked }
    }

    private(set) var ledger: SpeechLedger
    /// Everything that happened, in a short form: "open Mail", "close it*" for a command that must wait, "[stop]" for a
    /// control, "~1 open Notes" for a change to the first piece.
    private(set) var log: [String] = []
    private var now = ContinuousClock.now
    private var text = ""
    private var pieces = 0

    init(startsAgainAfterPause: Bool? = nil) {
        ledger = SpeechLedger(startsAgainAfterPause: startsAgainAfterPause)
    }

    mutating func wait(_ milliseconds: Int) {
        let target = now.advanced(by: .milliseconds(milliseconds))
        while true {
            switch CommandSplitter.read(ledger.pending, unchangedFor: ledger.unchangedTime(at: now)) {
            case .cut(let cut):
                hand(over: cut.wordCount, cut.text + (cut.wait == nil ? "" : "*"))
                continue
            case .control(let control, let words):
                hand(over: words, "[\(control)]")
                continue
            case .askAgain(let time) where now.advanced(by: time) <= target:
                now = now.advanced(by: time)
                continue
            case .askAgain, .untilTalkingEnds, .nothing:
                now = target
                return
            }
        }
    }

    private mutating func hand(over words: Int, _ entry: String) {
        pieces += 1
        log.append(entry)
        ledger.take(words: words, as: pieces)
    }

    mutating func hear(_ words: String, _ mark: SpeechLedger.Mark = .partial) {
        for change in ledger.hear(words, mark, at: now) {
            switch change {
            case .reworded(let piece, let text, let isSmall): log.append("~\(piece) \(text)" + (isSmall ? " (small)" : ""))
            case .lost: log.append("~lost")
            case .heardAgain: log.append("~again")
            }
        }
        wait(0)
    }

    /// One word every quarter of a second, each with a result that holds all the text so far.
    mutating func say(_ words: String) {
        for word in words.split(separator: " ") {
            wait(250)
            text += (text.isEmpty ? "" : " ") + word
            hear(text)
        }
    }

    /// The user is silent long enough for Speech to end the phrase.
    mutating func pause(_ style: Style) {
        wait(2000)
        if style.isMarked { hear(text, .phraseEnd) }
        wait(600)
        if style.restarts { text = "" }
    }

    /// The user lets go of the key. What is left is one command.
    mutating func finish() {
        wait(200)
        hear(text, .final)
        let rest = ledger.pending
        switch CommandSplitter.last(rest) {
        case .cut(let cut): log.append((rest.isUnsure ? "unsure: " : "end: ") + cut.text)
        case .control(let control, _): log.append("end: [\(control)]")
        case .askAgain, .untilTalkingEnds, .nothing: break
        }
    }

    /// The whole of a recording, with a pause between the phrases.
    static func log(_ phrases: [String], _ style: Style) -> [String] {
        var talk = Talk()
        for (index, phrase) in phrases.enumerated() {
            if index > 0 { talk.pause(style) }
            talk.say(phrase)
        }
        talk.finish()
        return talk.log
    }
}

/// A reading in a short form: "cut 2: open Mail", "stop 1", "ask 300", "wait" or "nothing".
func short(_ reading: CommandSplitter.Reading) -> String {
    switch reading {
    case .cut(let cut):
        return "cut \(cut.wordCount): \(cut.text)" + (cut.wait.map { " (\($0))" } ?? "") + (cut.isContinuation ? " (goes on)" : "")
    case .control(let control, let words): return "\(control) \(words)"
    case .askAgain(let time):
        let parts = time.components
        return "ask \(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)"
    case .untilTalkingEnds: return "wait"
    case .nothing: return "nothing"
    }
}
