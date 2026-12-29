import SwoopActing
import SwoopInterface
import SwoopShared
import XCTest
@testable import Swoop

private let click = #"{"cmd":"click","id":1}"#
private let done = #"{"cmd":"done"}"#

/// The user takes something back. When it is not clear what, nothing goes on.
@MainActor
final class KeepTalkingTakenBackTests: XCTestCase {
    private func isPaused(_ talk: TalkHarness) -> Bool {
        if case .paused? = talk.presenter.last { return true }
        return false
    }

    /// A recording with one command that is being carried out.
    private func underWay(_ replies: [[String]?] = [nil, [done], [done]]) async -> TalkHarness {
        let talk = TalkHarness(replies)
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        return talk
    }

    // MARK: Don't

    func testTheFirstWordAlreadyHoldsWhatRuns() async {
        for word in ["don't", "do not", "stop", "no", "never", "cancel", "wait", "um, wait"] {
            let talk = await underWay()
            talk.hear(word)
            XCTAssertTrue(isPaused(talk), word)
            talk.model.finishOpenReply([click, done])
            await talk.settle()
            XCTAssertEqual(talk.hands.performed, [], word)
        }
    }

    func testDontWithMoreChangesTheLastCommandAndStaysHeld() async {
        for words in ["don't click that", "stop, that's wrong", "no, don't click that", "never click that"] {
            let talk = await underWay()
            talk.say(words)
            talk.model.finishOpenReply([click, done])
            talk.end()
            await talk.settle()
            XCTAssertTrue(isPaused(talk), words)
            XCTAssertEqual(talk.talk.rows.count, 1, words)
            XCTAssertEqual(talk.model.requests.count, 1, words)
            XCTAssertEqual(talk.hands.performed, [], words)
            // Only now, and as a change to what it was.
            talk.coordinator.resume()
            await talk.until { talk.isOver() }
            XCTAssertEqual(talk.model.requests.count, 2, words)
            XCTAssertTrue(talk.sent(1).text.contains(TaskCoordinator.amendedNote), words)
            XCTAssertEqual(talk.sent(1).taskSummary?.contains("find the report"), true, words)
        }
    }

    /// Says it word by word during a task, and checks that the first word holds and nothing goes on in between.
    private func sayDuringATask(_ words: String) async -> TalkHarness {
        let talk = await underWay()
        talk.coordinator.hasFirmInput = { _ in false }
        for word in words.split(separator: " ") { talk.hear(String(word)) }
        return talk
    }

    func testStoppingSomethingElseIsACommandOfItsOwn() async {
        for words in ["stop the music", "stop recording", "and then stop Spotify", "cancel my meeting",
                      "wait for the page to load"] {
            let talk = await sayDuringATask(words)
            XCTAssertTrue(isPaused(talk), words)
            talk.clock.advance(.seconds(3))
            talk.coordinator.talkHeard(.words(talk.talk.text, .phraseEnd))
            XCTAssertFalse(isPaused(talk), words)
            XCTAssertTrue(talk.coordinator.isRunning, words)
            XCTAssertEqual(talk.talk.rows.count, 2, words)
            XCTAssertEqual(talk.talk.rows.first, "find the report", words)
            talk.end()
            talk.model.finishOpenReply([done])
            await talk.until { talk.isOver() }
            // The task looked again and went on, and the other one came after it.
            XCTAssertTrue(talk.model.requests.last?.text.hasPrefix(words.replacingOccurrences(of: "and then ", with: "")) == true, words)
            XCTAssertEqual(talk.presenter.last, .finished("Done: 2 commands."), words)
        }
    }

    func testDontForgetIsACommandOfItsOwn() async {
        let talk = await sayDuringATask("don't forget to find the letter")
        XCTAssertFalse(isPaused(talk))
        talk.end()
        XCTAssertEqual(talk.talk.rows, ["find the report", "don't forget to find the letter"])
        talk.model.finishOpenReply([done])
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.presenter.last, .finished("Done: 2 commands."))
    }

    func testStoppingWhatSwoopDoesStaysAChange() async {
        for words in ["stop clicking", "stop what you're doing", "stop, that's wrong", "hang on, don't click that",
                      "hold on, that's wrong", "forget it, I'll do it myself"] {
            let talk = await sayDuringATask(words)
            XCTAssertTrue(isPaused(talk), words)
            talk.clock.advance(.seconds(3))
            talk.coordinator.talkHeard(.words(talk.talk.text, .phraseEnd))
            talk.end()
            talk.model.finishOpenReply([click, done])
            await talk.settle()
            XCTAssertTrue(isPaused(talk), words)
            XCTAssertEqual(talk.talk.rows.count, 1, words)
            XCTAssertEqual(talk.model.requests.count, 1, words)
            XCTAssertEqual(talk.hands.performed, [], words)
        }
    }

    func testWhatIsUnclearHasItsOwnRowAndStaysHeld() async {
        for words in ["stop Spotify", "cancel the report", "stop that video", "cancel the email"] {
            let talk = await sayDuringATask(words)
            talk.clock.advance(.seconds(3))
            talk.coordinator.talkHeard(.words(talk.talk.text, .phraseEnd))
            XCTAssertEqual(talk.talk.rows, ["find the report", words])
            XCTAssertEqual(talk.talk.view?.note, TaskCoordinator.saidWaitText, words)
            talk.end()
            talk.model.finishOpenReply([click, done])
            await talk.settle()
            XCTAssertEqual(talk.presenter.last, .paused(TaskCoordinator.saidWaitText), words)
            XCTAssertEqual(talk.model.requests.count, 1, words)
            XCTAssertEqual(talk.hands.performed, [], words)
            talk.coordinator.resume()
            await talk.until { talk.isOver() }
            XCTAssertTrue(talk.model.requests.last?.text.hasPrefix(words) == true, words)
        }
    }

    func testAnotherThingToStopReleasesATaskThatWasHeldForTalking() async {
        let talk = TalkHarness([nil, [done], [done]])
        talk.coordinator.submit("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.begin(.key)
        XCTAssertTrue(isPaused(talk))
        talk.end("stop the music")
        XCTAssertFalse(isPaused(talk))
        talk.model.finishOpenReply([done])
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.presenter.last, .finished("Done: 2 commands."))
    }

    func testAClickWhileItWasHeldKeepsItHeld() async {
        let talk = await sayDuringATask("stop the music")
        talk.coordinator.hasFirmInput = { _ in true }
        talk.clock.advance(.seconds(3))
        talk.coordinator.talkHeard(.words(talk.talk.text, .phraseEnd))
        XCTAssertTrue(isPaused(talk))
        XCTAssertEqual(talk.talk.rows.count, 2)
    }

    func testStopAfterAnUnmarkedSilenceCounts() async {
        for word in ["stop", "never mind"] {
            let talk = await underWay()
            talk.hear("reply to Sam that I am late")
            talk.clock.advance(.seconds(3))
            talk.hear(word)
            talk.clock.advance(.milliseconds(600))
            talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
            XCTAssertFalse(talk.coordinator.isRunning, word)
            talk.end()
            await talk.until { talk.isOver() }
            XCTAssertEqual(talk.model.requests.count, 1, word)
        }
    }

    func testDontDoesNotReleaseATaskThatWasHeldForTalking() async {
        for source in [TalkSource.key, .button] {
            let talk = TalkHarness([nil, [done]])
            talk.coordinator.submit("find the report")
            await talk.until { talk.model.requests.count == 1 }
            talk.begin(source)
            XCTAssertTrue(isPaused(talk))
            talk.hear("don't click that")
            talk.end()
            await talk.settle()
            talk.model.finishOpenReply([click, done])
            await talk.settle()
            XCTAssertTrue(isPaused(talk))
            XCTAssertEqual(talk.model.requests.count, 1)
            XCTAssertEqual(talk.hands.performed, [])
        }
    }

    func testAFirstWordThatWasHeardWrongHoldsNothing() async {
        for (first, then) in [("no", "note the"), ("don't", "don't stop"), ("stop", "stop listening")] {
            let talk = await underWay()
            talk.coordinator.hasFirmInput = { _ in false }
            let before = talk.talk.text
            talk.hear(first)
            XCTAssertTrue(isPaused(talk), first)
            talk.talk.text = before + " " + then
            talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
            XCTAssertFalse(isPaused(talk), then)
            XCTAssertEqual(talk.coordinator.isRunning, true)
        }
        // The user clicked meanwhile, which nothing reports while everything is paused.
        let talk = await underWay()
        talk.coordinator.hasFirmInput = { _ in true }
        let before = talk.talk.text
        talk.hear("no")
        talk.talk.text = before + " note the"
        talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
        XCTAssertTrue(isPaused(talk))
    }

    func testDontAndThenACommandIsNotThatCommand() async {
        for isLive in [true, false] {
            let talk = TalkHarness([[done]])
            talk.begin()
            talk.say("don't")
            if isLive { talk.say("open Mail") }
            await talk.settle()
            XCTAssertEqual(talk.hands.performed, [])
            talk.end(isLive ? "" : "open Mail")
            await talk.until { talk.isOver() }
            XCTAssertEqual(talk.hands.performed, [])
            XCTAssertEqual(talk.model.requests.count, 1)
            XCTAssertTrue(talk.sent(0).text.hasPrefix("don't open Mail"))
        }
    }

    func testDontAloneCallsOffTheLastCommand() async {
        let talk = await underWay()
        talk.say("don't")
        XCTAssertTrue(isPaused(talk))
        talk.end()
        await talk.until { talk.isOver() }
        talk.model.finishOpenReply([click, done])
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
        XCTAssertEqual(talk.model.requests.count, 1)
    }

    // MARK: Controls among other words

    func testAControlBeforeTheLastCommandIsObeyedAtTheEnd() async {
        let talk = await underWay()
        talk.end("scratch that. Open Mail")
        talk.model.finishOpenReply([click, done])
        await talk.until { talk.hands.performed == [.openApp(name: "Mail")] || talk.isOver() || self.isPaused(talk) }
        if isPaused(talk) { talk.coordinator.resume() }
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        XCTAssertEqual(talk.model.requests.count, 1)
    }

    func testWhatIsCalledOffAtOnceNeverStarts() async {
        for words in ["go back and then scratch that", "Go back. Never mind.", "open Mail and then don't do that"] {
            for isLive in [true, false] {
                let talk = TalkHarness()
                talk.begin()
                if isLive {
                    talk.hear(words)
                    talk.clock.advance(.milliseconds(400))
                    talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
                    await talk.settle()
                    XCTAssertEqual(talk.hands.performed, [], words)
                    talk.end()
                } else {
                    talk.end(words)
                }
                await talk.until { talk.isOver() }
                XCTAssertEqual(talk.hands.performed, [], words)
                XCTAssertEqual(talk.model.requests.count, 0, words)
            }
        }
    }

    func testStopCountsBehindAFullQueue() async {
        let talk = await underWay()
        for _ in 0..<(TaskCoordinator.mostWaiting + 4) { talk.hear("and then find the letter") }
        talk.hear("and then stop")
        for _ in 0..<3 {
            talk.clock.advance(.seconds(1))
            talk.coordinator.talkHeard(.words(talk.talk.text, .phraseEnd))
        }
        XCTAssertFalse(talk.coordinator.isRunning)
        XCTAssertFalse(talk.talk.states.contains(.waiting))
        XCTAssertEqual(talk.talk.view?.isOpen, false)
    }

    func testStopCountsAfterAMessage() async {
        let talk = await underWay()
        talk.say("reply to Sam that I am late")
        talk.say("stop")
        XCTAssertFalse(talk.coordinator.isRunning)
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 1)
    }

    func testASecondStopIsNotTakenForARepeat() async {
        let talk = TalkHarness([nil, nil])
        talk.begin()
        talk.say("stop")
        talk.coordinator.submit("find the report")
        await talk.until { talk.model.requests.count == 1 }
        // The same text as before.
        talk.coordinator.talkHeard(.words("stop", .partial))
        XCTAssertFalse(talk.coordinator.isRunning)
        talk.coordinator.submit("find the letter")
        await talk.until { talk.model.requests.count == 2 }
        talk.clock.advance(.seconds(2))
        talk.coordinator.talkHeard(.words("stop", .partial))
        XCTAssertFalse(talk.coordinator.isRunning)
    }

    // MARK: Wait

    func testAfterWaitOnlyContinueGoesOn() async {
        for wait in ["wait", "hold on", "pause", "no wait"] {
            for remark in ["the phone is ringing", "no, the second one"] {
                let talk = await underWay()
                talk.say(wait)
                talk.say(remark)
                talk.end()
                talk.model.finishOpenReply([click, done])
                await talk.settle()
                XCTAssertTrue(isPaused(talk), "\(wait) \(remark)")
                XCTAssertEqual(talk.model.requests.count, 1, "\(wait) \(remark)")
                XCTAssertEqual(talk.hands.performed, [], "\(wait) \(remark)")
            }
        }
    }

    // MARK: Changes

    func testEverythingSaidAfterAChangeBelongsToIt() async {
        let talk = await underWay()
        talk.say("no, delete the second one")
        talk.say("no, the third one")
        talk.end("the blue one")
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 2)
        for words in ["delete the second one", "the third one", "the blue one"] {
            XCTAssertTrue(talk.sent(1).text.contains(words), words)
        }
        XCTAssertFalse(talk.sent(1).text.hasPrefix("find the report"))
    }

    // MARK: The end of talking

    func testClicksWaitForTheKeyAlsoAfterTheButton() async {
        let talk = TalkHarness([[click, done]])
        var looks = 0
        var tooEarly = false
        let hands = talk.hands
        talk.coordinator.isTalkKeyUp = {
            looks += 1
            if !hands.performed.isEmpty { tooEarly = true }
            return looks > 6
        }
        talk.begin(.button)
        talk.end("find the button")
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed.count, 1)
        XCTAssertGreaterThan(looks, 6)
        XCTAssertFalse(tooEarly)

        // Never let go of: nothing is clicked.
        let held = TalkHarness([[click, done]])
        held.coordinator.isTalkKeyUp = { false }
        held.begin(.button)
        held.end("find the button")
        await held.until { held.presenter.last == .paused(TaskCoordinator.keyDownText) }
        await held.settle()
        XCTAssertEqual(held.hands.performed, [])
    }

    func testTheClickOffGoesOnOnlyWhenTheLastWordsAllowIt() async {
        for (last, isUnsure, goesOn) in [
            ("", false, true), ("stop", false, false), ("wait", false, false), ("don't", false, false),
            ("don't do it like that", false, false), ("", true, false),
        ] {
            let talk = await underWay()
            talk.coordinator.hasFirmInput = { _ in false }
            talk.harness.monitor.send(.userInput)
            await talk.until { self.isPaused(talk) }
            talk.coordinator.talkClickedOff()
            XCTAssertTrue(isPaused(talk), "the last words are not known yet")
            if isUnsure {
                talk.talk.isOn = false
                talk.coordinator.talkEnded(.unsure(talk.talk.text, notice: "An example."))
            } else {
                talk.end(last)
            }
            XCTAssertEqual(talk.coordinator.isRunning && !isPaused(talk), goesOn, last)
        }
    }
}
