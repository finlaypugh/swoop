import XCTest
@testable import SwoopCore

final class SpeechLedgerTests: XCTestCase {
    private typealias Results = [(Int, String, SpeechLedger.Mark)]

    /// Each result comes so many milliseconds after the one before.
    private func play(_ results: Results, startsAgainAfterPause: Bool? = nil) -> Talk {
        var talk = Talk(startsAgainAfterPause: startsAgainAfterPause)
        for (time, text, mark) in results {
            talk.wait(time)
            talk.hear(text, mark)
        }
        return talk
    }

    // MARK: Whole recordings

    /// The same commands come out, once each and in order, however Speech behaves at a pause.
    func testEveryKindOfPauseGivesTheSameCommands() {
        let rows: [([String], [String])] = [
            (["open Mail", "scroll down", "scroll up"], ["open Mail", "scroll down", "scroll up"]),
            (["open Notes", "open Mail", "open Notes"], ["open Notes", "open Mail", "open Notes"]),
            (["scroll down", "scroll down", "scroll down"], ["scroll down", "scroll down", "scroll down"]),
            (["scroll down a bit", "scroll down a lot"], ["scroll down a bit", "scroll down a lot"]),
            (["open Mail and then scroll down", "close the window"], ["open Mail", "scroll down", "close the window*"]),
            (["open", "Mail"], ["open Mail"]),
            (["um", "open Mail"], ["open Mail"]),
            (["find the report and", "open it"], ["find the report and open it"]),
            (["find the report", "and then open it"], ["find the report", "open it"]),
            (["search for", "cats", "open the first result"], ["search for cats", "open the first result"]),
            (["reply to Sam", "and say hello", "and then call me"], ["end: reply to Sam and say hello and then call me"]),
            (["open Mail", "reply to Sam", "say hello"], ["open Mail", "end: reply to Sam say hello"]),
            (["scroll down", "stop", "open Mail"], ["scroll down", "[stop]", "open Mail"]),
            (["find the report", "no the second one", "open Notes"], ["find the report", "[change]", "open Notes"]),
            (["find the report", "from last week"], ["find the report", "end: from last week"]),
            (["what time is it"], ["end: what time is it"]),
            (["open Mail", "what time is it", "scroll down"], ["open Mail", "end: what time is it scroll down"]),
            (["delete the draft", "open Mail"], ["delete the draft*", "open Mail"]),
        ]
        for (phrases, expected) in rows {
            for style in Talk.Style.allCases {
                XCTAssertEqual(Talk.log(phrases, style), expected, "\(phrases) \(style)")
            }
        }
    }

    // MARK: Changed words

    func testChangesToWordsThatWereHandedOver() {
        let rows: [(Results, [String])] = [
            // Capitals, punctuation, spaces and numbers.
            ([(0, "open youtube", .partial), (900, "Open You Tube.", .partial), (100, "Open YouTube.", .final)], ["open youtube"]),
            ([(0, "scroll down two pages", .partial), (2100, "Scroll down 2 pages", .final)], ["scroll down two pages"]),
            ([(0, "open Pok\u{00E9}mon", .partial), (900, "open pokemon", .final)], ["open Pok\u{00E9}mon"]),
            // Small words.
            ([(0, "scroll the notes", .partial), (2100, "scroll the note", .final)], ["scroll the notes", "~1 scroll the note (small)"]),
            ([(0, "select row", .partial), (2100, "select the row", .final)], ["select row", "~1 select the row (small)"]),
            // Something else was meant.
            ([(0, "open Chrome", .partial), (900, "open Google Chrome", .final)], ["open Chrome", "~1 open Google Chrome"]),
            ([(0, "scroll down", .partial), (2100, "scroll up", .final)], ["scroll down", "~1 scroll up"]),
            ([(0, "open Chrome", .partial), (900, "close Chrome", .final)], ["open Chrome", "~1 close Chrome"]),
            // Told once only.
            ([(0, "scroll down", .partial), (2100, "scroll up", .partial), (100, "scroll up", .final)], ["scroll down", "~1 scroll up"]),
            // The second of two, and words put in between them.
            ([(0, "open Mail and then find it", .partial), (2300, "open Mail and then find him", .final)],
             ["open Mail", "find it", "~2 find him"]),
            ([(0, "open Chrome then find it", .partial), (400, "open Chrome Canary then find it", .partial), (2000, "", .final)],
             ["open Chrome", "~1 open Chrome Canary", "find it"]),
        ]
        for (results, expected) in rows { XCTAssertEqual(play(results).log, expected, "\(results)") }
    }

    func testAddedWordsAreNewWords() {
        let talk = play([(0, "open Chrome", .partial), (900, "open Chrome Canary", .partial)])
        XCTAssertEqual(talk.log, ["open Chrome"])
        XCTAssertEqual(talk.ledger.pending, HeardWords("Canary"))
    }

    func testWordsTakenBackAndGivenAgainAreNotNew() {
        let rows: [Results] = [
            [(0, "open Google Chrome", .partial), (850, "open", .partial), (100, "open Google Chrome", .partial)],
            [(0, "scroll down", .partial), (2100, "scroll", .partial), (100, "scroll down", .partial)],
            [(0, "open Mail", .partial), (900, "", .partial), (100, "open Mail", .partial)],
            [(0, "open Mail", .partial), (900, "", .phraseEnd), (100, "", .final)],
        ]
        // Speech is known not to start again here, so a shorter text can only be a correction.
        for results in rows {
            let talk = play(results, startsAgainAfterPause: false)
            XCTAssertEqual(talk.log.count, 1, "\(results)")
            XCTAssertEqual(talk.ledger.pending, HeardWords(""), "\(results)")
        }
    }

    func testLostWordsStopAllCutting() {
        var talk = play([(0, "undo then select the first row", .partial), (2400, "copy then select the first row", .partial)])
        XCTAssertEqual(talk.log, ["undo", "select the first row", "~lost"])
        XCTAssertEqual(talk.ledger.pending, HeardWords("copy then select the first row", isUnsure: true))
        talk.hear("copy then select the first row and then open Mail and then scroll down")
        talk.wait(9000)
        XCTAssertEqual(talk.log.count, 3)
        // Nothing of the text is left as it was, so it may just as well be new.
        var other = play([(0, "open Chrome", .partial), (900, "what time is it", .partial)])
        XCTAssertEqual(other.ledger.pending, HeardWords("what time is it", isUnsure: true))
        other.wait(9000)
        XCTAssertEqual(other.log, ["open Chrome"])
    }

    func testWrongFirstGuessesAreReplaced() {
        let rows: [Results] = [
            [(0, "oh", .partial), (200, "open", .partial), (200, "open Mail", .partial)],
            [(0, "I'll pen", .partial), (200, "open Mail", .partial)],
            [(0, "open", .partial), (200, "open male", .partial), (200, "open Mail", .partial)],
        ]
        for results in rows { XCTAssertEqual(play(results).ledger.pending, HeardWords("open Mail"), "\(results)") }
    }

    // MARK: Starting again

    func testATextThatStartsAgainWithoutAPauseIsUnsure() {
        var talk = play([(0, "find the quarterly report", .partial), (200, "scroll", .partial), (200, "scroll down", .partial)])
        XCTAssertEqual(talk.ledger.pending, HeardWords("find the quarterly report scroll down", isUnsure: true))
        talk.wait(9000)
        XCTAssertEqual(talk.log, [])
        talk.hear("scroll down", .final)
        XCTAssertTrue(talk.ledger.pending.isUnsure)
    }

    func testAShortTextForAMomentIsNoReasonToDoubt() {
        var talk = play([(0, "find the quarterly report", .partial), (200, "find", .partial)])
        XCTAssertTrue(talk.ledger.pending.isUnsure)
        talk.hear("find the quarterly report now")
        XCTAssertEqual(talk.ledger.pending, HeardWords("find the quarterly report now"))
        // This time other words follow.
        talk.wait(100)
        talk.hear("find")
        talk.hear("find my keys")
        XCTAssertEqual(talk.ledger.pending, HeardWords("find the quarterly report now find my keys", isUnsure: true))
    }

    /// Speech ends a phrase after a minute of talking, in the middle of a sentence.
    func testAPhraseCutOffWhileTalkingIsNoPause() {
        var talk = play([
            (0, "find the", .partial), (200, "find the report", .phraseEnd), (300, "about", .partial), (200, "about cats", .partial),
        ])
        XCTAssertEqual(talk.log, [])
        XCTAssertEqual(talk.ledger.pending, HeardWords("find the report about cats"))
        talk.wait(2000)
        XCTAssertEqual(talk.log, ["find the report about cats"])
    }

    func testAnEchoOfAnEndedPhraseIsNotNew() {
        let rows: [Results] = [
            [(0, "scroll down", .partial), (2000, "scroll down", .phraseEnd), (100, "scroll down", .partial)],
            [(0, "scroll down", .partial), (1900, "scroll down", .phraseEnd), (100, "Scroll down.", .phraseEnd)],
            [(0, "scroll down", .partial), (1900, "scroll down", .phraseEnd), (5000, "scroll down", .final)],
            [(0, "scroll down", .partial), (1900, "scroll down", .phraseEnd), (5000, "", .final)],
        ]
        for results in rows {
            let talk = play(results)
            XCTAssertEqual(talk.log, ["scroll down"], "\(results)")
            XCTAssertEqual(talk.ledger.pending, HeardWords(""), "\(results)")
        }
        // Only the last part comes again.
        let part = play([
            (0, "open Mail then scroll down", .partial), (2100, "open Mail then scroll down", .phraseEnd), (100, "scroll down", .partial),
        ])
        XCTAssertEqual(part.log, ["open Mail", "scroll down", "~again"])
        XCTAssertEqual(part.ledger.pending, HeardWords(""))
    }

    /// "undo", and after a pause "undo" once more: a repeat by Speech looks the same, so it is reported and not done.
    func testTheSameWordsAfterAPause() {
        let results: Results = [
            (0, "undo", .partial), (2000, "undo", .phraseEnd), (1500, "undo", .partial), (300, "undo", .partial),
        ]
        XCTAssertEqual(play(results).log, ["undo", "~again"])
        // Once Speech is known to start again, they can only be new.
        var talk = play(results, startsAgainAfterPause: true)
        talk.wait(2000)
        XCTAssertEqual(talk.log, ["undo", "undo"])
    }

    func testSlightlyShorterTextAfterAPauseWaitsForMore() {
        let start: Results = [
            (0, "scroll down please", .partial), (2000, "scroll down please", .phraseEnd), (900, "scroll down", .partial),
        ]
        XCTAssertEqual(play(start).ledger.pending, HeardWords("scroll down", isUnsure: true))
        let again = play(start + [(100, "scroll down please", .partial)])
        XCTAssertEqual(again.log, ["scroll down please", "~again"])
        XCTAssertEqual(again.ledger.pending, HeardWords(""))
        let other = play(start + [(100, "scroll down a lot", .partial), (2100, "scroll down a lot", .phraseEnd)])
        XCTAssertEqual(other.log, ["scroll down please", "scroll down a lot"])
        let ended = play(start + [(2000, "scroll down", .phraseEnd)])
        XCTAssertEqual(ended.log, ["scroll down please", "scroll down"])
        let finished = play(start + [(100, "scroll down", .final)])
        XCTAssertTrue(finished.ledger.pending.isUnsure)
    }

    func testAStopInUnclearWordsIsTakenOnce() {
        let talk = play([
            (0, "stop doing that", .partial), (2000, "stop doing that", .phraseEnd), (900, "stop doing", .partial),
            (100, "stop that", .partial), (600, "stop that", .phraseEnd),
        ])
        XCTAssertEqual(talk.log, ["[stop]", "[stop]"])
        let unclear = play([
            (0, "wait there please", .partial), (2000, "wait there please", .phraseEnd), (900, "wait there", .partial), (600, "", .final),
        ])
        XCTAssertEqual(unclear.log, ["[hold]", "[hold]"])
        XCTAssertEqual(unclear.ledger.pending, HeardWords("", isUnsure: true))
    }

    func testTheLastResultMayStillCorrectAPhrase() {
        let shorter = play([(0, "scroll down now", .partial), (2000, "scroll down now", .phraseEnd), (900, "scroll down", .final)])
        XCTAssertEqual(shorter.log, ["scroll down now"])
        XCTAssertEqual(shorter.ledger.pending, HeardWords(""))
        let unlike = play([(0, "select this row", .partial), (1200, "what time is it", .final)])
        XCTAssertEqual(unlike.ledger.pending, HeardWords("select this row what time is it", pauses: [3, 7], isUnsure: true))
    }

    func testItLearnsWhetherSpeechStartsAgain() {
        let rows: [(Talk.Style, Bool)] = [(.growingMarked, false), (.restartingMarked, true), (.restarting, true)]
        for (style, expected) in rows {
            var talk = Talk()
            talk.say("select the row")
            talk.pause(style)
            XCTAssertNil(talk.ledger.startsAgainAfterPause)
            talk.say("copy that")
            XCTAssertEqual(talk.ledger.startsAgainAfterPause, expected, "\(style)")
        }
        // A long text that goes on is believed, whatever was learned before.
        let talk = play([
            (0, "select the row", .partial), (2000, "select the row", .phraseEnd), (900, "select the row copy that", .partial),
        ], startsAgainAfterPause: true)
        XCTAssertEqual(talk.ledger.startsAgainAfterPause, false)
        XCTAssertEqual(talk.ledger.pending, HeardWords("copy that"))
    }

    func testWordsAreSettledOnlyWhenSpeechSaysSo() {
        let rows: [(Results, Bool)] = [
            ([(0, "copy that", .partial)], false),
            ([(0, "copy that", .partial), (2000, "copy that", .phraseEnd)], true),
            ([(0, "copy that", .partial), (100, "copy that", .phraseEnd)], false),
            ([(0, "copy that", .partial), (100, "copy that", .final)], true),
            ([(0, "copy that", .partial), (100, "", .final)], false),
            ([(0, "copy that", .partial), (2000, "copy that", .phraseEnd), (2000, "", .final)], true),
            ([(0, "copy that", .partial), (2000, "copy that", .phraseEnd), (900, "copy that now", .partial)], false),
        ]
        for (results, expected) in rows { XCTAssertEqual(play(results).ledger.isSettled, expected, "\(results)") }
    }

    // MARK: Handing over by hand

    func testAPieceCanSpanARestartAndGrow() {
        let start = ContinuousClock.now
        var ledger = SpeechLedger()
        XCTAssertEqual(ledger.unchangedTime(at: start), .zero)
        XCTAssertEqual(ledger.hear("the blue", at: start), [])
        XCTAssertEqual(ledger.hear("the blue", .phraseEnd, at: start.advanced(by: .seconds(2))), [])
        XCTAssertEqual(ledger.unchangedTime(at: start.advanced(by: .seconds(2))), .seconds(2))
        XCTAssertEqual(ledger.hear("one here", at: start.advanced(by: .seconds(3))), [])
        XCTAssertEqual(ledger.pending, HeardWords("the blue one here", pauses: [2]))
        ledger.take(words: 0, as: 7)
        ledger.take(words: 1, as: 7)
        ledger.take(words: 2, as: 7)
        XCTAssertEqual(ledger.pending, HeardWords("here"))
        ledger.take(words: 99, as: 7)
        XCTAssertEqual(ledger.pending, HeardWords(""))
        let changes = ledger.hear("one there", at: start.advanced(by: .seconds(3.5)))
        XCTAssertEqual(changes, [.reworded(piece: 7, text: "the blue one there", isSmall: false)])
        // It can still grow after Speech has started its text again.
        XCTAssertEqual(ledger.hear("please", at: start.advanced(by: .seconds(6))), [])
        ledger.take(words: 1, as: 7)
        let last = ledger.hear("pleased", at: start.advanced(by: .seconds(6.2)))
        XCTAssertEqual(last, [.reworded(piece: 7, text: "the blue one there pleased", isSmall: false)])
    }

    func testSignsAndLoosePunctuation() {
        let ledger = play([(0, ". what is 5 + 3 ?", .partial)]).ledger
        XCTAssertEqual(ledger.pending, HeardWords("what is 5 + 3?"))
    }

    func testAVeryLongTextThatChangesEarlyIsUnsure() {
        let words = (0..<400).map { "word\($0)" }
        let changed = ["other"] + Array(words.dropFirst())
        let talk = play([(0, words.joined(separator: " "), .partial), (200, changed.joined(separator: " "), .partial)])
        XCTAssertTrue(talk.ledger.pending.isUnsure)
    }

    func testSilenceBeforeNewWordsIsAPauseWithoutASign() {
        let start = ContinuousClock.now
        for word in ["stop", "wait", "never mind"] {
            for (seconds, isPause) in [(0.5, false), (3, true)] {
                var ledger = SpeechLedger()
                _ = ledger.hear("reply to Sam that I am late", at: start)
                let later = start.advanced(by: .milliseconds(Int(seconds * 1000)))
                _ = ledger.hear("reply to Sam that I am late " + word, at: later)
                XCTAssertEqual(ledger.pending.pauses, isPause ? [7] : [], word)
                _ = ledger.hear("Reply to Sam, that I am late " + word, at: later.advanced(by: .milliseconds(200)))
                XCTAssertEqual(ledger.pending.pauses, isPause ? [7] : [], word)
            }
        }
    }

    // MARK: The same words again

    func testARepeatedStopIsToldEveryTime() {
        let start = ContinuousClock.now
        func at(_ seconds: Int) -> ContinuousClock.Instant { start.advanced(by: .seconds(seconds)) }
        for (text, tells) in [("stop", 3), ("scratch that", 3), ("open mail", 1)] {
            var ledger = SpeechLedger(startsAgainAfterPause: false)
            _ = ledger.hear(text, at: at(0))
            _ = ledger.hear(text, .phraseEnd, at: at(2))
            ledger.take(words: ledger.pending.text.split(separator: " ").count, as: 1)
            let changes = [4, 6, 8].flatMap { ledger.hear(text, at: at($0)) }
            XCTAssertEqual(changes, Array(repeating: .heardAgain(text), count: tells), text)
            XCTAssertEqual(ledger.pending.text, "")
        }
        // Where Speech does not mark the end of a phrase.
        var ledger = SpeechLedger()
        _ = ledger.hear("stop", at: at(0))
        ledger.take(words: 1, as: 1)
        XCTAssertEqual(ledger.hear("stop", at: start.advanced(by: .milliseconds(500))), [])
        XCTAssertEqual(ledger.hear("stop", at: at(3)), [.heardAgain("stop")])
        XCTAssertEqual(ledger.hear("stop", .phraseEnd, at: at(5)), [])
    }

    // MARK: A new request

    func testAfterAFreshStartNothingIsRepeatedOrLost() {
        let start = ContinuousClock.now
        for learned in [nil, true, false] {
            var ledger = SpeechLedger(startsAgainAfterPause: learned)
            _ = ledger.hear("open mail and then find", at: start)
            ledger.take(words: 2, as: 1)
            ledger.startAgain()
            XCTAssertEqual(ledger.pending.text, "and then find")
            XCTAssertFalse(ledger.pending.isUnsure)
            XCTAssertEqual(ledger.pending.pauses, [3])
            // The same words once more are new ones, whatever this Mac does after a pause.
            XCTAssertEqual(ledger.hear("open mail", at: start.advanced(by: .milliseconds(300))), [])
            XCTAssertEqual(ledger.pending.text, "and then find open mail")
            // A piece that goes on after the fresh start is still the same piece.
            ledger.take(words: 5, as: 1)
            XCTAssertEqual(ledger.pending.text, "")
        }
    }

    func testAfterLostSoundOnlyNewWordsCount() {
        let start = ContinuousClock.now
        var ledger = SpeechLedger()
        _ = ledger.hear("open mail and close the", at: start)
        ledger.take(words: 2, as: 1)
        ledger.startAgain(dropsPending: true)
        XCTAssertEqual(ledger.pending.text, "")
        XCTAssertFalse(ledger.pending.isUnsure)
        _ = ledger.hear("open notes", at: start.advanced(by: .seconds(1)))
        XCTAssertEqual(ledger.pending.text, "open notes")
    }

    // MARK: Lining up

    func testTheFewestChangesWin() throws {
        let rows: [(String, String, [Int])] = [
            ("open chrome", "open google chrome", [1, 3]), ("open youtube", "open you tube now", [1, 3]),
            ("open you tube", "open youtube now", [1, 2, 2]), ("open the mail", "open mail now", [1, 1, 2]),
            ("scroll down", "scroll up now", [1, 2]), ("scroll down", "scroll", [1, 1]), ("open mail", "", [0, 0]),
            ("scroll down", "scroll down down", [1, 2]), ("", "open mail", []),
        ]
        for (old, new, ends) in rows {
            func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }
            XCTAssertEqual(try XCTUnwrap(WordAlignment(from: words(old), to: words(new))).ends, ends, "\(old) / \(new)")
        }
    }
}
