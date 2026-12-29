import XCTest
@testable import SwoopCore

final class SpokenControlTests: XCTestCase {
    func testControlsAreWholePhrases() {
        let rows: [(String, SpokenControl)] = [
            ("stop", .stop), ("Stop.", .stop), ("stop it", .stop), ("okay stop please", .stop), ("please stop now", .stop),
            ("stop stop stop", .stop), ("cancel", .stop), ("Never mind", .stop), ("nevermind", .stop), ("forget it", .stop),
            ("um, cancel that", .stop), ("and then stop", .stop),
            ("wait", .hold), ("hold on a second", .hold), ("hang on", .hold), ("pause", .hold), ("no", .hold),
            ("no no no", .hold), ("actually, no", .hold), ("no actually", .hold),
            ("continue", .goOn), ("go on", .goOn), ("carry on please", .goOn), ("okay resume", .goOn),
            ("no don't", .callOff), ("no, don\u{2019}t do that", .callOff), ("scratch that", .callOff), ("not that", .callOff),
            ("stop listening", .stopListening), ("microphone off", .stopListening), ("turn the mic off", .stopListening),
        ]
        for (text, control) in rows { XCTAssertEqual(SpokenControl.read(text), control, text) }
    }

    func testTheOneThatDoesLessWins() {
        let rows: [(String, SpokenControl)] = [
            ("wait stop", .stop), ("stop wait", .stop), ("no stop", .stop), ("wait no continue", .hold), ("no wait", .hold), ("no thanks", .hold),
            ("continue no don't", .callOff), ("stop listening stop", .stop),
        ]
        for (text, control) in rows { XCTAssertEqual(SpokenControl.read(text), control, text) }
    }

    func testAChangeNeedsWordsOfItsOwn() {
        let rows: [(String, SpokenControl)] = [
            ("no, the second one", .change), ("actually open Notes", .change), ("instead open Notes", .change),
            ("I meant the blue one", .change), ("no no the other one", .change), ("sorry, Notes", .change),
            ("no say hello instead", .change), ("not that the other one", .change),
        ]
        for (text, control) in rows { XCTAssertEqual(SpokenControl.read(text), control, text) }
    }

    func testOtherWordsAreNoControl() {
        let rows = [
            "", "um", "and then", "open Mail", "stop the music", "stop the video please", "cancel the meeting", "wait for the page",
            "pause the video", "continue reading", "resume the download", "don't stop", "do not stop", "don't cancel that",
            "the bus stop", "next stop", "yes", "actually yes", "no problem", "okay", "sure",
            "tell Sam to please stop", "say stop", "type never mind", "click stop", "press the stop", "play don't stop",
            "find a bus stop", "search for non stop", "go to the next stop",
        ]
        for text in rows { XCTAssertNil(SpokenControl.read(text), text) }
    }

    func testStopAtTheEndOfACommandCounts() {
        let rows = [
            "open Mail stop", "open Mail and stop", "open Mail and then stop", "scroll down no stop", "close the window never mind",
            "delete the draft cancel that", "open Mail stop it please",
        ]
        for text in rows { XCTAssertEqual(SpokenControl.read(text), .stop, text) }
    }

    func testStopAfterAPauseCountsWhateverCameBefore() {
        let row = HeardWords("play some music stop", pauses: [3])
        XCTAssertEqual(CommandSplitter.last(row), .control(.stop, words: 4))
        // Not in the user's own text.
        let dictated = HeardWords("tell Sam I said stop", pauses: [4])
        guard case .cut(let cut) = CommandSplitter.last(dictated) else { return XCTFail("a message is not a control") }
        XCTAssertEqual(cut.text, "tell Sam I said stop")
    }

    func testOnlyHarmlessControlsAreReadFromUnsureWords() {
        let rows: [(String, String)] = [
            ("stop", "stop 1"), ("wait", "hold 1"), ("no don't", "callOff 2"), ("stop listening", "stopListening 2"),
            ("continue", "wait"), ("no the second one", "wait"), ("open Mail", "wait"), ("open Mail stop", "stop 3"),
        ]
        for (text, expected) in rows {
            let heard = HeardWords(text, isUnsure: true)
            XCTAssertEqual(short(CommandSplitter.read(heard, unchangedFor: .seconds(9))), expected, text)
        }
    }
}
