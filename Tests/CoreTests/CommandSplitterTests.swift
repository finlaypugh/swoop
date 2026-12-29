import XCTest
@testable import SwoopCore

final class CommandSplitterTests: XCTestCase {
    /// Each row: the words, how long they have been the same in milliseconds, and the reading.
    private func check(_ rows: [(String, Int, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (text, quiet, expected) in rows {
            let reading = CommandSplitter.read(HeardWords(text), unchangedFor: .milliseconds(quiet))
            XCTAssertEqual(short(reading), expected, "\(text) after \(quiet)", file: file, line: line)
        }
    }

    func testACommandEndsWhenTheNextHasBegun() {
        let rows: [(String, Int, String)] = [
            ("open Mail and then scroll down", 300, "cut 2: open Mail"),
            ("open Mail and then scroll down", 299, "ask 1"),
            ("open Mail then scroll down", 300, "cut 2: open Mail"),
            ("open Mail after that scroll down", 300, "cut 2: open Mail"),
            ("open Mail and after that scroll down", 300, "cut 2: open Mail"),
            ("open Mail, and then, um, can you scroll down", 300, "cut 2: open Mail"),
            ("open Mail and then please copy", 300, "cut 2: open Mail"),
            ("find the report and open it then close it", 300, "cut 6: find the report and open it"),
            ("search for cats and then open the first result", 300, "cut 3: search for cats"),
            ("scroll down and then continue", 300, "cut 2: scroll down"),
            ("open Mail and then text Sam hello", 300, "cut 2: open Mail"),
            ("open Mail and then no the other one", 300, "cut 2: open Mail"),
        ]
        check(rows)
    }

    func testTheNextCommandMustBeSureToHaveBegun() {
        let rows: [(String, Int, String)] = [
            ("open Mail and", 9000, "wait"),
            ("open Mail and then", 9000, "wait"),
            ("open Mail and then close", 9000, "wait"),
            ("open Mail and then the", 9000, "wait"),
            ("open and then close it", 1999, "ask 501"),
            ("play and then there were none", 2500, "cut 6: play and then there were none (makesSound)"),
            ("every now and then open the window", 9000, "wait"),
            ("wait until then open Mail", 2500, "cut 5: wait until then open Mail (limited)"),
            ("click OK if it asks then press Escape", 2499, "ask 1"),
            ("click OK if it asks then press Escape", 2500, "cut 8: click OK if it asks then press Escape (risky)"),
            ("click the one after that scroll down", 300, "ask 1700"),
        ]
        check(rows)
    }

    func testABareAndJoinsUnlessBothSidesOpenSomething() {
        let rows: [(String, Int, String)] = [
            ("open Chrome and open Spotify", 300, "cut 2: open Chrome"),
            ("open Chrome, open Spotify", 300, "cut 2: open Chrome"),
            ("open Chrome and switch to Mail", 300, "cut 2: open Chrome"),
            ("open Chrome and Spotify", 799, "ask 1"),
            ("open Chrome and Spotify", 800, "cut 4: open Chrome and Spotify"),
            ("find the report and open it", 1999, "ask 1"),
            ("find the report and open it", 2000, "cut 6: find the report and open it"),
            ("open Chrome and open the report", 2000, "cut 6: open Chrome and open the report"),
            ("open Chrome and find the report", 2000, "cut 6: open Chrome and find the report"),
            ("open Chrome and", 9000, "wait"),
        ]
        check(rows)
    }

    func testSentencesEndCommands() {
        let rows: [(String, Int, String)] = [
            ("Open Mail. Scroll down.", 300, "cut 2: Open Mail."),
            ("Find the report. Open it.", 300, "cut 3: Find the report."),
            ("Find Dr. open the page", 300, "ask 1700"),
            ("Scroll down 2. open Mail", 300, "ask 1700"),
            ("Find plan B. open Mail", 300, "ask 1700"),
            ("Open example.com", 2000, "cut 2: Open example.com"),
            ("Open Mail. The", 9000, "wait"),
            ("Is it open? Scroll down.", 9000, "wait"),
        ]
        check(rows)
    }

    func testNextCommandAlwaysCuts() {
        let rows: [(String, Int, String)] = [
            ("reply to Sam and say hi next command open Mail", 300, "cut 6: reply to Sam and say hi (risky)"),
            ("open Mail next command scroll down", 300, "cut 2: open Mail"),
            ("what time is it next command open Mail", 300, "cut 4: what time is it (goes on)"),
            ("next command open Mail", 800, "cut 4: open Mail"),
            ("say the next command is open Mail", 9000, "wait"),
            ("say hi next command", 9000, "wait"),
            ("say hi next command is on the way", 9000, "wait"),
            ("type next command open Mail", 9000, "wait"),
        ]
        check(rows)
    }

    func testDictationIsNeverCut() {
        let rows = [
            "reply to Sam and say I'll be late and then call me", "write a poem about the sea. Open your eyes.",
            "type hello and then press the button", "tell Sam to open Mail and then close it", "send Sam a message saying hi",
            "create a folder called now and then open plans", "remind me to buy milk and then call mum",
            "add milk and then add eggs", "email Sam and then call him", "find the page and email Sam the link then close it",
            "search for how to cut and then paste text", "enter my name and then open the menu", "say stop",
            "dictate hello", "rename it to open plans", "make a note to call Sam then delete it",
        ]
        for text in rows {
            let everyPause = Array(1...text.split(separator: " ").count)
            for heard in [HeardWords(text), HeardWords(text, pauses: everyPause)] {
                let reading = CommandSplitter.read(heard, unchangedFor: .seconds(60))
                guard case .cut(let cut) = reading else {
                    XCTAssertEqual(reading, .untilTalkingEnds, text)
                    continue
                }
                // Only something before the user's own text may be cut.
                XCTAssertEqual(text, "find the page and email Sam the link then close it")
                XCTAssertEqual(cut.text, "find the page")
            }
        }
    }

    func testAPauseEndsAWholeCommand() {
        let rows: [(String, Int, String)] = [
            ("scroll down", 1999, "ask 1"),
            ("scroll down", 2000, "cut 2: scroll down"),
            ("copy", 2000, "cut 1: copy"),
            ("select the first row", 2000, "cut 4: select the first row"),
            ("click that", 2000, "cut 2: click that"),
            ("zoom in", 2000, "cut 2: zoom in"),
            ("right click the file", 2000, "cut 4: right click the file"),
            ("Right, scroll down", 2000, "cut 3: scroll down"),
            ("um can you please, uh, scroll um down", 2000, "cut 8: scroll down"),
            ("open Mail", 799, "ask 1"),
            ("open Mail", 800, "cut 2: open Mail"),
            ("open Text Edit", 800, "cut 3: open Text Edit"),
            ("open YouTube", 800, "cut 2: open YouTube"),
            ("open Google", 1499, "ask 1"),
            ("open Google", 1500, "cut 2: open Google"),
            ("open Mail and Google", 1499, "ask 1"),
        ]
        check(rows)
    }

    func testAPauseInTheMiddleOfACommandDoesNot() {
        let rows = [
            "open", "open the", "open my", "scroll", "click", "click on", "click the", "click the button that", "go to", "go",
            "switch to", "bring up", "turn off", "turn the light on", "right click", "new", "page", "find the report from",
            "find the report and", "find the report, um", "search for", "send it to", "move it into", "open Microsoft", "open Visual",
            "open System", "open Mail actually", "open Mail no", "open Mail wait", "scroll down but", "delete everything except",
            "delete the draft if", "close it when", "select the last", "find the file named", "go to page number",
            "find the report and then open", "show me", "move the", "add",
        ]
        for text in rows {
            for heard in [HeardWords(text), HeardWords(text, pauses: [text.split(separator: " ").count])] {
                XCTAssertEqual(CommandSplitter.read(heard, unchangedFor: .seconds(60)), .untilTalkingEnds, text)
            }
        }
    }

    func testUnknownOpeningsWait() {
        let rows = [
            "what time is it", "the blue one", "from last week and then open it", "don't open Mail and then close it", "yes",
            "yes please", "actually yes", "sure", "I think we should open Mail", "Mail and then scroll down", "\u{00F6}ffne Mail",
            "\u{6253}\u{5F00} Mail", "rock and then roll",
        ]
        for text in rows {
            XCTAssertEqual(CommandSplitter.read(HeardWords(text), unchangedFor: .seconds(60)), .untilTalkingEnds, text)
        }
    }

    func testNothingButSmallWords() {
        for text in ["", " ", "um", "um uh", "and then", "okay so", "please", "next command", "right so um"] {
            XCTAssertEqual(CommandSplitter.read(HeardWords(text), unchangedFor: .seconds(60)), .nothing, text)
            XCTAssertEqual(CommandSplitter.last(HeardWords(text)), .nothing, text)
        }
    }

    func testWhatMustWaitUntilTheEnd() {
        let risky = [
            "delete the draft", "send it", "click send", "click buy now", "close the window", "save", "move it to the bin",
            "press return", "press the enter key", "hit delete", "quit Mail", "forward this email", "turn the wifi off",
            "submit the form", "cut the first line", "empty the trash", "lock the screen",
        ]
        for text in risky { XCTAssertEqual(CommandSplitter.wait(for: text), .risky, text) }
        let limited = [
            "open everything except Mail", "select all but the first", "scroll down until the end", "open Mail not Notes",
            "open the page without images", "open Mail no open Notes",
        ]
        for text in limited { XCTAssertEqual(CommandSplitter.wait(for: text), .limited, text) }
        let sounds = ["play the next song", "unmute the tab", "click the first video", "read this aloud", "skip this one"]
        for text in sounds { XCTAssertEqual(CommandSplitter.wait(for: text), .makesSound, text) }
        let free = [
            "open Mail", "open Messages", "go forward", "Go forward please", "scroll down", "find the report", "stop the music",
            "pause the video", "press escape", "open Text Edit", "open Music", "copy that",
        ]
        for text in free { XCTAssertNil(CommandSplitter.wait(for: text), text) }
        // Too long or not readable enough to check for risky words.
        XCTAssertEqual(CommandSplitter.wait(for: "find " + String(repeating: "a", count: 200)), .risky)
        XCTAssertEqual(CommandSplitter.wait(for: "click \u{0441}lear"), .risky)
    }

    func testCommandsThatMustWaitNeedALongerPause() {
        let rows: [(String, Int, String)] = [
            ("delete the draft", 2499, "ask 1"), ("delete the draft", 2500, "cut 3: delete the draft (risky)"),
            ("open all except Mail", 2499, "ask 1"), ("open all except Mail", 2500, "cut 4: open all except Mail (limited)"),
            ("delete the draft and then open Mail", 300, "cut 3: delete the draft (risky)"),
        ]
        check(rows)
    }

    func testControlsAreReadFirst() {
        let rows: [(String, Int, String)] = [
            ("stop", 499, "ask 1"), ("stop", 500, "stop 1"), ("stop the", 9000, "wait"), ("stop the music", 2000, "cut 3: stop the music"),
            ("open Mail stop", 500, "stop 3"), ("stop and then open Mail", 500, "stop 1"), ("Stop. Open Mail", 500, "stop 1"),
            ("no", 500, "hold 1"), ("no the second one", 1999, "ask 1"), ("no the second one", 2000, "change 4"), ("no the", 9000, "wait"),
            ("no say hello", 9000, "wait"), ("continue", 500, "goOn 1"), ("don't", 9000, "wait"), ("stop listening", 500, "stopListening 2"),
            ("actually", 9000, "wait"), ("sorry", 9000, "wait"), ("go to the bus stop", 2000, "cut 5: go to the bus stop"),
        ]
        check(rows)
    }

    func testWhatIsTakenBackAtOnceMustWait() {
        let rows: [(String, Int, String)] = [
            ("undo and then scratch that", 300, "cut 1: undo (limited)"),
            ("Press tab. Never mind.", 300, "cut 2: Press tab. (limited)"),
            ("scroll down and then wait", 300, "cut 2: scroll down (limited)"),
            ("scroll down and then undo and then scratch that", 300, "cut 2: scroll down"),
            ("scroll down and then don't do that", 300, "cut 2: scroll down (limited)"),
        ]
        check(rows)
        for (text, _, expected) in rows where !text.contains("undo and then scratch that") {
            XCTAssertEqual(short(CommandSplitter.last(HeardWords(text))), expected, text)
        }
        // What it takes back is not clear, so nothing of it runs.
        let several = CommandSplitter.last(HeardWords("scroll down and then undo and then scratch that"))
        XCTAssertEqual(short(several), "cut 5: scroll down and then undo (limited)")
        // Also after a message, when the user paused before it.
        let message = HeardWords("tell Sam I am late scratch that", pauses: [5])
        XCTAssertEqual(short(CommandSplitter.last(message)), "cut 5: tell Sam I am late (risky)")
        XCTAssertEqual(short(CommandSplitter.read(message, unchangedFor: .milliseconds(300))), "cut 5: tell Sam I am late (risky)")
        XCTAssertEqual(short(CommandSplitter.last(HeardWords("tell Sam to scratch that"))), "cut 5: tell Sam to scratch that (risky)")
    }

    func testControlsAtTheStartAreReadBeforeTheRest() {
        let rows: [(String, [Int], String)] = [
            ("stop open Mail", [1], "stop 1"), ("Stop. Open Mail", [], "stop 1"), ("scratch that and then open Mail", [], "callOff 2"),
            ("don't", [], "callOff 1"), ("don't please", [], "callOff 2"), ("no don't", [], "callOff 2"),
            ("don't close the window", [1], "cut 4: don't close the window (risky) (goes on)"),
            ("don't scroll down", [1, 3], "cut 3: don't scroll down (limited) (goes on)"),
        ]
        for (text, pauses, expected) in rows {
            XCTAssertEqual(short(CommandSplitter.last(HeardWords(text, pauses: pauses))), expected, text)
        }
        XCTAssertEqual(CommandSplitter.leadingStop(HeardWords("stop open Mail", pauses: [1], isUnsure: true))?.words, 1)
        XCTAssertNil(CommandSplitter.leadingStop(HeardWords("continue", isUnsure: true)))
        XCTAssertNil(CommandSplitter.leadingStop(HeardWords("um")))
    }

    func testAStopBehindManyCommandsIsSeen() {
        for text in ["scroll down and then stop", "scroll down and then go back and then scratch that", "stop"] {
            XCTAssertTrue(CommandSplitter.endsInStopping(HeardWords(text)), text)
        }
        for text in ["", "scroll down and then go back", "say stop", "continue"] {
            XCTAssertFalse(CommandSplitter.endsInStopping(HeardWords(text)), text)
        }
    }

    /// The end of a phrase needs no waiting, and stays known when more words have come.
    func testPausesThatSpeechReported() {
        let rows: [(String, [Int], String)] = [
            ("scroll down", [2], "cut 2: scroll down"),
            ("delete the draft", [3], "cut 3: delete the draft (risky)"),
            ("stop", [1], "stop 1"),
            ("no the second one", [4], "change 4"),
            ("find the report scroll down", [3], "cut 3: find the report"),
            ("find the report scroll", [3], "cut 3: find the report"),
            ("open Mail stop", [2], "ask 200"),
            ("open Mail continue", [2], "cut 2: open Mail"),
            ("stop open Mail", [1], "stop 1"),
            ("no the second one scroll down", [4, 6], "change 4"),
            // What follows does not begin a command, so it may belong to the words before the pause.
            ("find the report from last week", [3], "ask 1700"),
            ("find the report from last week", [3, 6], "cut 6: find the report from last week"),
            // The words before the pause were not a whole command.
            ("open Mail", [1], "ask 500"),
            ("search for play music", [2], "ask 2200"),
            ("say hello scroll down", [2, 4], "wait"),
        ]
        for (text, pauses, expected) in rows {
            let reading = CommandSplitter.read(HeardWords(text, pauses: pauses), unchangedFor: .milliseconds(300))
            XCTAssertEqual(short(reading), expected, text)
        }
    }

    func testWhatIsLeftAtTheEndIsOneCommand() {
        let rows: [(String, String)] = [
            ("open Mail", "cut 2: open Mail"),
            ("reply to Sam and say hi and then call me", "cut 10: reply to Sam and say hi and then call me (risky)"),
            ("and then um open Mail", "cut 5: open Mail"),
            ("what time is it", "cut 4: what time is it (goes on)"),
            ("and the blue one", "cut 4: the blue one (goes on)"),
            ("don't open Mail", "cut 3: don't open Mail (limited) (goes on)"),
            ("stop", "stop 1"), ("no the", "change 2"), ("no say hello", "change 3"), ("yes", "cut 1: yes (risky) (goes on)"),
        ]
        for (text, expected) in rows { XCTAssertEqual(short(CommandSplitter.last(HeardWords(text))), expected, text) }
        let change = HeardWords("no the second one scroll down", pauses: [4])
        XCTAssertEqual(CommandSplitter.last(change), .control(.change, words: 6))
    }

    func testOnlyOpeningStandsAlone() {
        for (text, isAlone) in [("open Mail", true), ("open Mail and Notes", true), ("open YouTube", true), ("go to Mail", true),
                                ("open the report", false), ("scroll down", false), ("open Mail and scroll down", false)] {
            guard case .cut(let cut) = CommandSplitter.last(HeardWords(text)) else { return XCTFail(text) }
            XCTAssertEqual(cut.standsAlone, isAlone, text)
        }
    }

    func testVeryLongTextIsLeftForTheEnd() {
        let text = "open Mail and then scroll down " + String(repeating: "and on ", count: 200)
        XCTAssertEqual(CommandSplitter.read(HeardWords(text), unchangedFor: .seconds(9)), .untilTalkingEnds)
    }

    /// Whatever is cut while the words come in one by one is a beginning of the whole, and leaves the rest untouched.
    func testCutsNeverSkipOrRepeatWords() {
        let texts = [
            "open Mail and then find the report from last week and open it then scroll down",
            "um open Chrome and open Spotify after that go back and then select the first row then copy that",
            "Open Mail. Find the report. Then close the window and then reply to Sam and say open the door then leave",
        ]
        for text in texts {
            let words = text.split(separator: " ").map(String.init)
            var used = 0
            for count in 1...words.count {
                while used < count {
                    let pending = words[used..<count].joined(separator: " ")
                    guard case .cut(let cut) = CommandSplitter.read(HeardWords(pending), unchangedFor: .milliseconds(300)) else { break }
                    XCTAssertTrue(pending.contains(cut.text), pending)
                    XCTAssertTrue((1...(count - used)).contains(cut.wordCount), pending)
                    used += cut.wordCount
                }
            }
            XCTAssertGreaterThan(used, 0, text)
        }
    }
}
