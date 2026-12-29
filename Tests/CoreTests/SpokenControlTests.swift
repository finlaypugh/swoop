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
        // Even after a message: a lost message is better than a "stop" that does nothing.
        let dictated = HeardWords("tell Sam I am late stop", pauses: [5])
        XCTAssertEqual(CommandSplitter.last(dictated), .control(.stop, words: 6))
        XCTAssertEqual(CommandSplitter.read(dictated, unchangedFor: .milliseconds(500)), .control(.stop, words: 6))
        // Without a pause, or as all of the message, it is what the user wants to say.
        for heard in [HeardWords("tell Sam to stop"), HeardWords("say stop", pauses: [1])] {
            guard case .cut(let cut) = CommandSplitter.last(heard) else { return XCTFail("a message is not a control") }
            XCTAssertEqual(cut.text, heard.text)
        }
    }

    func testHowTakingBackBegins() {
        let rows: [(String, SpokenControl.Opening?)] = [
            ("no", .no), ("um no", .no), ("no the second one", .no), ("and no", .no), ("actually no", .no), ("nope", .no),
            ("don\u{2019}t", .refusal), ("do not click", .refusal), ("never", .refusal), ("okay stop, that's wrong", .refusal),
            ("cancel the meeting", .refusal), ("no don't click that", .refusal), ("and then don't close it", .refusal),
            ("and then stop", .refusal), ("stop", .refusal), ("stop it", .refusal), ("I mean stop", .refusal),
            ("wait", .wait), ("no wait", .wait), ("um wait a bit", .wait), ("and wait", .wait),
            ("", nil), ("um", nil), ("do", nil), ("note this", nil), ("open Mail", nil), ("actually open Mail", nil),
            // Held at once here too. What it means is decided when all of it is there.
            ("and then stop the music", .refusal), ("then wait for the page", .wait), ("and cancel my order", .refusal),
            ("hold on, that's wrong", .wait), ("hang on, don't click that", .wait), ("hold up", .wait),
            ("forget it, I'll do it myself", .refusal), ("nevermind that", .refusal), ("one moment please", .wait),
            ("don't forget to save it", nil), ("pause the video", nil), ("scratch that", nil), ("don't stop", nil), ("do not cancel that", nil), ("stop listening", nil), ("continue", nil),
        ]
        for (text, opening) in rows { XCTAssertEqual(SpokenControl.opening(of: HeardWords(text)), opening, text) }
    }

    func testWhatTakingBackTurnsOutToBe() {
        let rows: [(SpokenControl.Meaning?, [String])] = [
            (.command, [
                "stop the music", "cancel my meeting", "stop recording", "stop music", "and then stop Spotify", "stop my timer",
                "and then stop the video please", "cancel the meeting with Sam", "don't forget to save the report",
                "and don't forget the milk", "wait for the page to load", "and then wait until the page has loaded",
                "wait for it to load",
            ]),
            (.change, [
                "stop, that's wrong", "stop clicking", "stop scrolling down", "stop what you're doing", "stop doing that please",
                "stop it right now", "don't click that", "never do that", "do not send it", "cancel the task",
                "stop the music that's wrong", "and then don't close it", "hang on, don't click that", "hold on, that's wrong",
                "wait, stop clicking", "forget it, I'll do it myself", "wait until I say so", "no, don't click that",
            ]),
            (.unclear, [
                "stop Spotify", "cancel the email", "cancel my order", "cancel this meeting", "stop that video", "stop playing",
                "stop the search", "stop the sending", "cancel the invite", "cancel the last one", "cancel the", "wait for me", "wait for a second", "wait for it",
                "wait a bit", "hold on a little", "no wait for the page", "no stop the music",
            ]),
            (nil, ["", "um", "open Mail", "no the second one", "note this", "don't stop", "stop listening", "and pause the video"]),
        ]
        for (meaning, texts) in rows {
            for text in texts { XCTAssertEqual(SpokenControl.meaning(of: HeardWords(text)), meaning, text) }
        }
        // What was asked for decides.
        for (text, open) in [("stop the music", "play some music"), ("cancel my meeting", "set up two meetings with Sam"),
                             ("and then stop Spotify", "open Spotify and find a song")] {
            XCTAssertEqual(SpokenControl.meaning(of: HeardWords(text), open: ["open the report", open]), .unclear, text)
            XCTAssertEqual(SpokenControl.meaning(of: HeardWords(text), open: ["open the report"]), .command, text)
        }
    }

    func testMoreWaysToTakeBack() {
        for (text, control) in [("hold up", SpokenControl.hold), ("nevermind that", .stop), ("never mind that", .stop),
                                ("ignore that", .callOff), ("strike that", .callOff)] {
            XCTAssertEqual(SpokenControl.read(text), control, text)
        }
    }

    func testOnlyHarmlessControlsAreReadFromUnsureWords() {
        let rows: [(String, String)] = [
            ("stop", "stop 1"), ("wait", "hold 1"), ("no don't", "wait"), ("stop listening", "stopListening 2"),
            ("continue", "wait"), ("no the second one", "wait"), ("open Mail", "wait"), ("open Mail stop", "stop 3"),
        ]
        for (text, expected) in rows {
            let heard = HeardWords(text, isUnsure: true)
            XCTAssertEqual(short(CommandSplitter.read(heard, unchangedFor: .seconds(9))), expected, text)
        }
    }
}
