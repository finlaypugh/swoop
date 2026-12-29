import SwoopActing
import SwoopCore
import SwoopInterface
import SwoopShared
import XCTest
@testable import Swoop

private let done = #"{"cmd":"done"}"#

/// What the user says about the commands, and words that Speech hears differently later.
@MainActor
final class KeepTalkingWordsTests: XCTestCase {
    private func isPaused(_ talk: TalkHarness) -> Bool {
        if case .paused? = talk.presenter.last { return true }
        return false
    }

    func testStopEndsEverythingAndListensOn() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("find the report")
        talk.say("open Mail")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("stop")
        XCTAssertFalse(talk.coordinator.isRunning)
        XCTAssertEqual(talk.talk.states, [.notDone("Stopped"), .notDone("Stopped")])
        XCTAssertTrue(talk.talk.isOn)
        talk.model.finishOpenReply([#"{"cmd":"open","app":"Chrome"}"#])
        // Asked for after the stop, so it runs.
        talk.say("open Notes")
        await talk.until { talk.hands.performed == [.openApp(name: "Notes")] }
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Notes")])
    }

    func testStopAsTheLastWordEndsEverything() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.end("stop")
        XCTAssertTrue(talk.isOver())
        XCTAssertEqual(talk.presenter.last, .finished("Stopped."))
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
    }

    func testStopCountsEvenWhenTheEndingIsNotSure() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.talk.isOn = false
        talk.coordinator.talkEnded(.unsure(talk.talk.text + " stop", notice: "An example."))
        XCTAssertTrue(talk.isOver())
        XCTAssertEqual(talk.presenter.last, .finished("Stopped."))
    }

    func testWaitAndContinue() async {
        let talk = TalkHarness([nil, [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("wait")
        XCTAssertEqual(talk.presenter.last, .paused(TaskCoordinator.saidWaitText))
        talk.say("open Mail")
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
        talk.say("continue")
        XCTAssertFalse(isPaused(talk))
        talk.model.finishOpenReply([done])
        await talk.until { talk.hands.performed == [.openApp(name: "Mail")] }
        talk.end()
        await talk.until { talk.isOver() }
    }

    func testCallingOffTheLastCommandOnly() async {
        let talk = TalkHarness([nil, [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        // Not started yet: it goes, and the first goes on.
        talk.say("open Mail")
        talk.say("scratch that")
        XCTAssertEqual(talk.talk.states, [.doing(nil), .notDone("Called off")])
        talk.model.finishOpenReply([done])
        await talk.until { talk.talk.states.first == .done(nil) }
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [])
    }

    func testCallingOffARunningCommandEndsThatOne() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("scratch that")
        XCTAssertFalse(talk.coordinator.isRunning)
        XCTAssertTrue(talk.talk.isOn)
        talk.model.finishOpenReply([#"{"cmd":"open","app":"Chrome"}"#])
        talk.say("open Mail")
        await talk.until { talk.hands.performed.count == 1 }
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        // Too late for this one.
        talk.say("scratch that")
        XCTAssertEqual(talk.talk.view?.note?.contains("already done"), true)
    }

    func testAChangeToTheRunningCommandCarriesItOn() async {
        let talk = TalkHarness([nil, [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("no, the second one")
        await talk.until { talk.model.requests.count == 2 }
        XCTAssertTrue(talk.sent(1).text.contains("the second one"))
        XCTAssertTrue(talk.sent(1).text.contains(TaskCoordinator.amendedNote))
        XCTAssertEqual(talk.sent(1).taskSummary?.contains("find the report"), true)
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.talk.view == nil, true, "still one command")
    }

    func testARiskyChangeWaitsForTheEndOfTalking() async {
        let talk = TalkHarness([nil, [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("no, delete the second one")
        await talk.settle()
        XCTAssertEqual(talk.model.requests.count, 1)
        XCTAssertEqual(talk.talk.states, [.waitingForEnd])
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 2)
    }

    func testAChangeToAWaitingAndToAFinishedCommand() async {
        let talk = TalkHarness([[done], [done], [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.talk.states == [.done(nil)] }
        talk.say("no, the second one")
        await talk.until { talk.talk.states == [.done(nil), .done(nil)] }
        XCTAssertTrue(talk.sent(1).text.contains(TaskCoordinator.amendedNote))

        talk.say("delete the draft")
        talk.say("no, the second one")
        XCTAssertEqual(talk.talk.states.last, .waitingForEnd)
        XCTAssertEqual(talk.talk.rows.last, "delete the draft no, the second one")
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 3)
        XCTAssertTrue(talk.sent(2).text.hasPrefix("delete the draft no, the second one"))
    }

    func testNoAndThenTheRestIsAChange() async {
        let talk = TalkHarness([nil, [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("no")
        XCTAssertTrue(isPaused(talk))
        talk.end("the second one")
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 2)
        XCTAssertTrue(talk.sent(1).text.contains(TaskCoordinator.amendedNote))
    }

    func testStopListeningEndsTheRecordingAndNotTheCommands() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("stop listening")
        XCTAssertFalse(talk.talk.isOn)
        XCTAssertEqual(talk.talk.finishes, 1)
        XCTAssertTrue(talk.coordinator.isRunning)
        talk.model.finishOpenReply([done])
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.presenter.last, .finished("Done."))
    }

    func testWordsThatGoOnFromTheLastCommandJoinItWhileItWaits() async {
        let talk = TalkHarness([[done]])
        talk.begin()
        talk.say("delete the draft")
        talk.end("the blue one")
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 1)
        XCTAssertTrue(talk.sent(0).text.hasPrefix("delete the draft the blue one"))

        // Too late to join, so it is told as such.
        let late = TalkHarness([[done], [done]])
        late.begin()
        late.say("find the report")
        await late.until { late.talk.states == [.done(nil)] }
        late.end("the blue one")
        await late.until { late.isOver() }
        XCTAssertEqual(late.model.requests.count, 2)
        XCTAssertTrue(late.sent(1).text.contains(TaskCoordinator.goesOnNote))
    }

    // MARK: Words heard differently

    func testARealChangeToARunningCommandHoldsIt() async {
        let talk = TalkHarness([nil, [done]])
        talk.begin()
        talk.hear("find the report and then show the")
        await talk.until { talk.model.requests.count == 1 }
        XCTAssertEqual(talk.talk.view?.pending, "and then show the")
        // A small change is none.
        talk.talk.text = "Find the reports and then show the"
        talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
        XCTAssertFalse(isPaused(talk))
        talk.talk.text = "find the airport and then show the"
        talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
        guard case .paused(let why)? = talk.presenter.last else { return XCTFail("\(talk.presenter.statuses)") }
        XCTAssertTrue(why.contains("now “find the airport”"), why)
        // Clicking off is not a yes to that.
        talk.coordinator.hasFirmInput = { _ in false }
        talk.coordinator.talkClickedOff()
        XCTAssertTrue(isPaused(talk))
        talk.coordinator.stop()
        XCTAssertTrue(talk.isOver())
    }

    func testAChangeToAWaitingCommandIsTakenOverAndJudgedAgain() async {
        let talk = TalkHarness([nil, [done], [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("show the draft")
        XCTAssertEqual(talk.talk.states.last, .waiting)
        talk.talk.text = "find the report delete the draft"
        talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
        XCTAssertEqual(talk.talk.rows.last, "delete the draft")
        XCTAssertEqual(talk.talk.states.last, .waitingForEnd)
        talk.model.finishOpenReply([done])
        await talk.settle()
        XCTAssertEqual(talk.model.requests.count, 1)
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertTrue(talk.sent(1).text.hasPrefix("delete the draft"))
    }

    func testAChangeToAFinishedCommandHoldsTheRest() async {
        let talk = TalkHarness([[done], [done]])
        talk.begin()
        talk.say("open Mail")
        await talk.until { talk.talk.states == [.done(nil)] }
        talk.say("delete the draft")
        talk.talk.text = "open Maps delete the draft"
        talk.coordinator.talkHeard(.words(talk.talk.text, .partial))
        XCTAssertTrue(isPaused(talk))
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        talk.end()
        await talk.settle()
        XCTAssertEqual(talk.model.requests.count, 0)
        talk.coordinator.resume()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 1)
    }

    // MARK: Talking again

    func testTalkingAgainAddsCommandsToTheOnesUnderWay() async {
        let talk = TalkHarness([nil, [done], [done]])
        talk.begin()
        talk.say("find the report")
        talk.end("find the letter")
        await talk.until { talk.model.requests.count == 1 }
        talk.begin()
        XCTAssertEqual(talk.presenter.last, .paused(TaskCoordinator.talkingText))
        talk.end("open Mail")
        XCTAssertFalse(isPaused(talk))
        talk.model.finishOpenReply([done])
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        XCTAssertEqual(talk.presenter.last, .finished("Done: 3 commands."))
        // The paused one looked again before it went on.
        XCTAssertTrue(talk.model.requests.contains { $0.text.hasPrefix("find the letter") })
    }

    func testTalkingAgainAndSayingNothingLeavesItPaused() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.end("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.begin()
        talk.end()
        XCTAssertTrue(isPaused(talk))
        talk.begin()
        talk.end("stop")
        XCTAssertTrue(talk.isOver())
    }

    func testATypedTaskUnderWayIsTakenIn() async {
        let talk = TalkHarness([nil, [done]])
        talk.coordinator.submit("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.begin()
        XCTAssertEqual(talk.talk.states, [.doing("Paused")])
        talk.say("open Mail")
        talk.model.finishOpenReply([done])
        await talk.until { talk.hands.performed == [.openApp(name: "Mail")] }
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.presenter.last, .finished("Done: 2 commands."))
    }
}

/// With the switch off nothing of this is used, so the same calls give the same results as before.
@MainActor
final class KeepTalkingOffTests: XCTestCase {
    func testNoCommandIsPartOfAListAndNothingIsShown() async {
        let talk = TalkHarness([nil, [done]])
        talk.coordinator.voiceBegan()
        talk.coordinator.voiceHeard("open Mail and then find the report")
        await talk.until { talk.hands.performed == [.openApp(name: "Mail")] }
        talk.coordinator.talkReleased()
        talk.coordinator.submit("open Mail and then find the report")
        await talk.until { talk.model.requests.count == 1 }
        XCTAssertNil(talk.coordinator.batch)
        XCTAssertNil(talk.coordinator.current?.batch)
        XCTAssertFalse(talk.sent(0).text.contains("one of several"))

        // Other words still replace the task.
        talk.coordinator.talkOver()
        talk.coordinator.submit("find the letter")
        await talk.until { talk.model.requests.count == 2 }
        await talk.until { !talk.coordinator.isRunning }
        XCTAssertEqual(talk.presenter.last, .finished("Done."))
        XCTAssertNil(talk.talk.view)
        XCTAssertEqual(talk.talk.stops + talk.talk.finishes + talk.talk.notices.count, 0)
    }

    func testAQuestionComesAtOnceAndANoEndsTheTask() async {
        let talk = TalkHarness([[#"{"cmd":"click","id":1}"#, done]], labels: ["Send"])
        talk.coordinator.submit("find the button")
        await talk.until { talk.presenter.question != nil }
        guard let question = talk.presenter.question else { return }
        let mark = talk.hands.mark
        talk.coordinator.confirm(question.id, approved: false)
        await talk.until { !talk.coordinator.isRunning }
        XCTAssertEqual(talk.presenter.last, .finished("You said no, so Swoop did not do that."))
        XCTAssertNotEqual(talk.hands.mark, mark, "the end of a task still stops the hands")
    }

    func testTalkWithoutARecordingDoesNothing() async {
        let talk = TalkHarness()
        talk.coordinator.talkHeard(.words("open Mail", .phraseEnd))
        talk.coordinator.talkClickedOff()
        talk.coordinator.talkEnded(.complete("open Mail"))
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
        XCTAssertFalse(talk.coordinator.isCarryingOutCommands)
        XCTAssertEqual(talk.presenter.statuses, [])
    }
}
