import SwoopActing
import SwoopCore
import SwoopInterface
import SwoopShared
import XCTest
@testable import Swoop

/// The microphone and the list, as the interface has them.
@MainActor
final class FakeTalk: TalkControlling {
    weak var coordinator: TaskCoordinator?
    var isOn = false
    /// Speech's whole text.
    var text = ""
    var stops = 0
    var finishes = 0
    var view: KeepTalkingView?
    var kept: [String] = []
    var notices: [String] = []

    func finishListening() {
        finishes += 1
        guard isOn else { return }
        isOn = false
        coordinator?.talkEnded(.complete(text))
    }
    func stopListening() {
        guard isOn else { return }
        stops += 1
        isOn = false
        coordinator?.talkEnded(.cancelled)
    }
    func showCommands(_ view: KeepTalkingView?) { self.view = view }
    func keepForChecking(_ text: String, notice: String) {
        if !text.isEmpty { kept.append(text) }
        notices.append(notice)
    }

    var states: [SpokenCommandRow.State] { view?.rows.map(\.state) ?? [] }
    var rows: [String] { view?.rows.map(\.text) ?? [] }
}

/// The queue behind a user who keeps talking. Time passes only when a test says so.
@MainActor
struct TalkHarness {
    let talk = FakeTalk()
    let clock = FakeClock()
    let harness: Harness
    var coordinator: TaskCoordinator { harness.coordinator }
    var hands: FakeHands { harness.hands }
    var model: FakeModel { harness.model }
    var presenter: FakePresenter { harness.presenter }

    /// `endsBySilence` lets the seconds of silence pass at once that turn the microphone off.
    init(_ replies: [[String]?] = [], labels: [String] = ["Play"], endsBySilence: Bool = false) {
        let clock = self.clock
        let endingSilence = TaskCoordinator.endingSilence
        harness = Harness(
            replies, labels: labels,
            waitForPause: { time in
                if time == endingSilence, !endsBySilence {
                    try await Task.sleep(for: .seconds(600))
                }
                if Task.isCancelled { throw CancellationError() }
                clock.advance(time)
            },
            installed: ["Chrome", "Mail", "Notes", "Spotify", "Safari"], now: { clock.now })
        harness.coordinator.talk = talk
        talk.coordinator = harness.coordinator
    }

    func begin(_ source: TalkSource = .button) {
        coordinator.talkAsked(from: source)
        if coordinator.isRunning || talk.view?.isOpen == true { coordinator.talkOver() }
        talk.isOn = true
        talk.text = ""
        coordinator.talkBegan(from: source)
    }

    /// Says the words and pauses, long enough for Speech to end the phrase.
    func say(_ words: String) {
        hear(words)
        clock.advance(.milliseconds(2100))
        coordinator.talkHeard(.words(talk.text, .phraseEnd))
        clock.advance(.milliseconds(800))
    }

    /// Says the words and goes on.
    func hear(_ words: String) {
        talk.text += (talk.text.isEmpty ? "" : " ") + words
        coordinator.talkHeard(.words(talk.text, .partial))
    }

    /// Clicks the microphone off, or lets go of the key.
    func end(_ more: String = "") {
        if !more.isEmpty { talk.text += (talk.text.isEmpty ? "" : " ") + more }
        talk.isOn = false
        coordinator.talkEnded(.complete(talk.text))
    }

    func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        await harness.until(condition, file: file, line: line)
    }

    /// Lets everything that is ready run.
    func settle() async {
        for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// The request with this number, or an empty one, which no check takes for right.
    func sent(_ index: Int) -> ModelRequest {
        let all = model.requests
        return index < all.count ? all[index] : ModelRequest(text: "", tier: .haiku)
    }

    func isOver() -> Bool { coordinator.batch == nil && !coordinator.isRunning }
}

private let click = #"{"cmd":"click","id":1}"#
private let done = #"{"cmd":"done"}"#

@MainActor
final class KeepTalkingTests: XCTestCase {
    // MARK: One after the other

    func testCommandsRunWhileTheUserTalksOneAtATimeAndInOrder() async {
        let talk = TalkHarness([nil, [#"{"cmd":"done","text":"Found it."}"#]])
        talk.begin()
        talk.say("open Mail")
        await talk.until { talk.hands.performed == [.openApp(name: "Mail")] }
        await talk.until { talk.talk.states == [.done(nil)] }
        XCTAssertEqual(talk.presenter.last, .listening)

        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("find the letter")
        await talk.settle()
        // The second waits for the first, however long that takes.
        XCTAssertEqual(talk.model.requests.count, 1)
        XCTAssertEqual(talk.talk.states, [.done(nil), .doing(nil), .waiting])
        XCTAssertTrue(talk.talk.isOn)

        talk.model.finishOpenReply([done])
        await talk.until { talk.model.requests.count == 2 }
        await talk.until { talk.talk.states.last == .done("Found it.") }
        XCTAssertTrue(talk.sent(0).text.hasPrefix("find the report"))
        XCTAssertTrue(talk.sent(1).text.hasPrefix("find the letter"))
        XCTAssertTrue(talk.sent(1).text.contains(TaskCoordinator.oneOfSeveralNote))
        // Finished commands can be referred back to, and nothing on the screen gets among the user's words.
        XCTAssertEqual(talk.sent(1).taskSummary?.contains("find the report"), true)
        XCTAssertFalse(talk.model.requests.contains { $0.text.contains("Play") || $0.text.contains("Example") })

        talk.end()
        XCTAssertTrue(talk.isOver())
        XCTAssertEqual(talk.presenter.last, .finished("Done: 3 commands. Found it."))
        XCTAssertEqual(talk.talk.view?.isOpen, false)
    }

    func testOneCommandAloneIsARequestLikeAnyOther() async {
        let talk = TalkHarness([[#"{"cmd":"done","text":"Found it."}"#]])
        talk.begin()
        talk.hear("find the")
        talk.end("report")
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.map(\.text), ["find the report"])
        XCTAssertEqual(talk.presenter.last, .finished("Found it."))
        XCTAssertNil(talk.talk.view)
    }

    func testNothingSaidShowsNothing() {
        let talk = TalkHarness()
        for source in [TalkSource.button, .key] {
            talk.begin(source)
            talk.end()
            XCTAssertTrue(talk.isOver())
        }
        talk.begin()
        talk.talk.stopListening()
        XCTAssertTrue(talk.isOver())
        XCTAssertEqual(talk.presenter.statuses, [])
    }

    func testFortyStepsAreSharedByAllCommands() async {
        let open = #"{"cmd":"open","app":"Mail"}"#
        let talk = TalkHarness([Array(repeating: open, count: 25) + [done], Array(repeating: open, count: 25) + [done]])
        talk.begin()
        talk.say("find the report")
        talk.say("find the letter")
        talk.say("find the photo")
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed.count, TaskLimits.maxSteps)
        XCTAssertEqual(talk.model.requests.count, 2)
        guard case .failed? = talk.presenter.last else { return XCTFail("\(talk.presenter.statuses)") }
        XCTAssertFalse(talk.talk.isOn)
        // What was not begun is not lost.
        XCTAssertEqual(talk.talk.kept, ["find the photo"])
    }

    func testPracticeModeDoesNothingForTheWholeRecording() async {
        let talk = TalkHarness([[click, done]])
        talk.coordinator.setPracticeMode(true)
        talk.begin()
        talk.say("open Mail")
        await talk.until { talk.talk.states.count == 1 && talk.talk.view?.isOpen == false }
        // Turned off meanwhile, it still holds for these commands.
        talk.coordinator.setPracticeMode(false)
        talk.say("find the report")
        talk.end("close the window")
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [])
    }

    func testATypedRequestIsAddedInsteadOfReplacing() async {
        let talk = TalkHarness([nil, [done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.coordinator.submit("find the letter")
        XCTAssertEqual(talk.talk.states, [.doing(nil), .waiting])
        talk.model.finishOpenReply([done])
        await talk.until { talk.model.requests.count == 2 }
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.presenter.last, .finished("Done: 2 commands."))
    }

    func testOnlySoManyCommandsWait() async {
        let talk = TalkHarness([nil])
        talk.begin()
        for _ in 0..<(TaskCoordinator.mostWaiting + 4) { talk.hear("find the report and then") }
        talk.hear("find the letter")
        talk.clock.advance(.seconds(3))
        talk.coordinator.talkHeard(.words(talk.talk.text, .phraseEnd))
        await talk.until { talk.model.requests.count == 1 }
        talk.coordinator.talkHeard(.words(talk.talk.text, .phraseEnd))
        XCTAssertEqual(talk.talk.states.filter { $0 == .waiting }.count, TaskCoordinator.mostWaiting)
        XCTAssertEqual(talk.talk.view?.pending.isEmpty, false)
        // Room again.
        let before = talk.talk.states.count
        talk.model.finishOpenReply([done])
        await talk.until { talk.talk.states.count > before }
    }

    // MARK: Waiting for the end of talking

    func testRiskyCommandsAndWhatFollowsWaitUntilTheUserHasFinished() async {
        let talk = TalkHarness([[done], [done]])
        talk.begin()
        talk.say("delete the draft")
        talk.say("open Mail")
        await talk.settle()
        XCTAssertEqual(talk.talk.states, [.waitingForEnd, .waiting])
        XCTAssertEqual(talk.model.requests.count, 0)
        XCTAssertEqual(talk.hands.performed, [])
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 1)
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
    }

    func testAQuestionComesOnlyWhenTheMicrophoneIsOffAndSpeechCannotAnswerIt() async {
        let talk = TalkHarness([[click, done]], labels: ["Send"])
        talk.begin()
        talk.say("find the button")
        await talk.until { talk.talk.states == [.doing("Will ask: Click “Send”?")] }
        talk.say("yes")
        talk.say("continue")
        await talk.settle()
        XCTAssertNil(talk.presenter.question)
        XCTAssertFalse(talk.presenter.statuses.contains { if case .awaitingConfirmation = $0 { return true } else { return false } })
        XCTAssertEqual(talk.hands.performed, [])

        talk.end()
        await talk.until { talk.presenter.question != nil }
        XCTAssertEqual(talk.hands.performed, [])
        guard let question = talk.presenter.question else { return }
        talk.coordinator.confirm(question.id, approved: true)
        await talk.until { talk.hands.performed.count == 1 }
        talk.coordinator.stop()
        XCTAssertTrue(talk.isOver())
    }

    func testANoHoldsTheRest() async {
        let talk = TalkHarness([[click, done], [done]], labels: ["Send"])
        talk.begin()
        talk.say("find the button")
        talk.say("find the letter")
        talk.end()
        await talk.until { talk.presenter.question != nil }
        guard let question = talk.presenter.question else { return }
        talk.coordinator.confirm(question.id, approved: false)
        await talk.until { if case .paused? = talk.presenter.last { return true } else { return false } }
        XCTAssertEqual(talk.model.requests.count, 1)
        XCTAssertEqual(talk.hands.performed, [])
        talk.coordinator.resume()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 2)
        XCTAssertTrue(talk.sent(1).text.contains(TaskCoordinator.failedBeforeNote))
    }

    func testSilenceTurnsTheMicrophoneOffWhenOnlyAWaitingCommandIsLeft() async {
        let talk = TalkHarness([[done]], endsBySilence: true)
        talk.begin()
        talk.say("find the")
        await talk.settle()
        XCTAssertTrue(talk.talk.isOn, "nothing waits yet")
        talk.begin()
        talk.say("delete the draft")
        await talk.until { talk.isOver() }
        XCTAssertFalse(talk.talk.isOn)
        XCTAssertEqual(talk.talk.finishes, 1)
        XCTAssertEqual(talk.model.requests.count, 1)

        // Somebody is holding the key, so that decides.
        let held = TalkHarness([[done]], endsBySilence: true)
        held.begin(.key)
        held.say("delete the draft")
        await held.settle()
        XCTAssertTrue(held.talk.isOn)
        XCTAssertEqual(held.talk.finishes, 0)
    }

    // MARK: The talk key

    func testWhileTheKeyIsHeldOnlyOpeningsAreDone() async {
        let talk = TalkHarness([[#"{"cmd":"open","app":"Notes"}"#, click, done]])
        var isUp = false
        talk.coordinator.isTalkKeyUp = { isUp }
        talk.begin(.key)
        talk.say("open Mail")
        talk.say("scroll down")
        await talk.until { talk.talk.states == [.done(nil), .doing("When you let go")] }
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        talk.say("find the button")
        talk.end()
        // Space is up, and Control and Shift are not: a click would be a right click.
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        guard case .paused(TaskCoordinator.keyDownText)? = talk.presenter.last else {
            return XCTFail("\(talk.presenter.statuses)")
        }
        isUp = true
        talk.coordinator.resume()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed.count, 4)
        XCTAssertEqual(talk.hands.performed.dropFirst(2).first, .openApp(name: "Notes"))
    }

    func testAnApprovedClickIsNotSentWhenTheKeyIsDownAgain() async {
        let talk = TalkHarness([[click, done], [done]], labels: ["Send"])
        talk.begin(.key)
        talk.end("find the button")
        await talk.until { talk.presenter.question != nil }
        guard let question = talk.presenter.question else { return }
        talk.coordinator.confirm(question.id, approved: true)
        // All before the approved click had its turn.
        talk.begin(.key)
        talk.coordinator.resume()
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [])
    }

    func testClicksStartAsSoonAsTheModifiersAreUp() async {
        let talk = TalkHarness([[click, done]])
        var looks = 0
        talk.coordinator.isTalkKeyUp = {
            looks += 1
            return looks > 3
        }
        talk.begin(.key)
        talk.say("find the button")
        await talk.until { talk.talk.states == [.doing("When you let go")] }
        XCTAssertEqual(talk.hands.performed, [])
        talk.end()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed.count, 1)
        XCTAssertEqual(talk.presenter.last, .finished("Done."))
    }

    func testTheKeyIsAnnouncedOnlyWhenNothingWatchesTheKeyboardYet() {
        let talk = TalkHarness()
        var presses = 0
        talk.coordinator.talkKeyWentDown = { presses += 1 }
        talk.begin(.button)
        XCTAssertEqual(presses, 0)
        talk.end()
        talk.begin(.key)
        XCTAssertEqual(presses, 0, "the monitor has seen it")

        let fresh = TalkHarness()
        fresh.coordinator.talkKeyWentDown = { presses += 1 }
        fresh.begin(.key)
        XCTAssertEqual(presses, 1)
    }

    // MARK: Stopping

    func testDoubleEscapeEndsEverythingAtAnyMoment() async {
        // While a command runs, and between two.
        for isBetween in [false, true] {
            let talk = TalkHarness([nil])
            talk.begin()
            talk.say(isBetween ? "delete the draft" : "find the report")
            talk.say("open Mail")
            if !isBetween { await talk.until { talk.model.requests.count == 1 } }
            talk.harness.monitor.send(.stop)
            await talk.until { talk.isOver() }
            XCTAssertEqual(talk.presenter.last, .finished("Stopped."))
            XCTAssertFalse(talk.talk.isOn)
            XCTAssertEqual(talk.talk.stops, 1)
            XCTAssertEqual(talk.talk.kept, [])
            talk.say("open Notes")
            talk.coordinator.resume()
            await talk.settle()
            XCTAssertEqual(talk.hands.performed, [])
        }
    }

    func testAStopBetweenTwoCommandsKeepsTheNextFromStarting() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("open Mail")
        // The monitor closes the gate at once. The App hears of it later.
        talk.hands.stop()
        talk.model.finishOpenReply([done])
        await talk.until { talk.isOver() || talk.talk.states.first == .done(nil) }
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
    }

    func testLosingTheMonitorEndsEverything() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("delete the draft")
        talk.harness.monitor.send(.monitoringLost)
        await talk.until { talk.isOver() }
        guard case .failed? = talk.presenter.last else { return XCTFail("\(talk.presenter.statuses)") }
        XCTAssertFalse(talk.talk.isOn)
        XCTAssertEqual(talk.talk.kept, ["delete the draft"])
    }

    func testNothingStartsWithoutAMonitor() async {
        let talk = TalkHarness()
        talk.harness.monitor.fails = true
        talk.begin()
        XCTAssertFalse(talk.talk.isOn)
        XCTAssertTrue(talk.isOver())
        guard case .failed? = talk.presenter.last else { return XCTFail("\(talk.presenter.statuses)") }
        talk.coordinator.talkHeard(.words("open Mail", .phraseEnd))
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
    }

    func testTheStopButtonEndsWhatWaits() async {
        let talk = TalkHarness()
        talk.begin()
        talk.say("delete the draft")
        talk.coordinator.stop()
        XCTAssertTrue(talk.isOver())
        XCTAssertFalse(talk.talk.isOn)
        XCTAssertEqual(talk.presenter.last, .finished("Stopped."))
        await talk.settle()
        XCTAssertEqual(talk.model.requests.count, 0)
    }

    // MARK: Mouse and keyboard

    func testTheMouseHoldsWhatRunsAndWhatWaits() async {
        let talk = TalkHarness([nil, [done], [done]])
        talk.begin()
        talk.say("find the report")
        talk.say("find the letter")
        await talk.until { talk.model.requests.count == 1 }
        talk.harness.monitor.send(.userInput)
        await talk.until { talk.presenter.last == .paused(TaskCoordinator.touchedText) }
        XCTAssertTrue(talk.talk.isOn)
        XCTAssertEqual(talk.talk.view?.note, TaskCoordinator.touchedText)
        // New commands queue, and nothing runs.
        talk.say("open Mail")
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
        XCTAssertEqual(talk.talk.states, [.doing("Paused"), .waiting, .waiting])
        talk.end()
        await talk.settle()
        XCTAssertEqual(talk.hands.performed, [])
        talk.coordinator.resume()
        talk.model.finishOpenReply([done])
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
    }

    func testTheMouseBetweenTwoCommandsHoldsTheRest() async {
        let talk = TalkHarness([[done]])
        talk.begin()
        talk.say("delete the draft")
        talk.harness.monitor.send(.userInput)
        await talk.until { talk.presenter.last == .paused(TaskCoordinator.touchedText) }
        talk.end()
        await talk.settle()
        XCTAssertEqual(talk.model.requests.count, 0)
        talk.coordinator.resume()
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 1)
    }

    func testTheMouseWithNothingToHoldChangesNothing() async {
        let talk = TalkHarness()
        talk.begin()
        talk.say("open Mail")
        await talk.until { talk.talk.states == [.done(nil)] }
        talk.hands.pause()
        talk.coordinator.interrupted(.userInput)
        talk.say("open Notes")
        await talk.until { talk.hands.performed.count == 2 }
    }

    func testClickingTheMicrophoneOffGoesOnOnlyWhenTheWayThereWasAllThatPaused() async {
        for (elsewhere, seconds, goesOn) in [(false, 1, true), (true, 1, false), (false, 5, false)] {
            let talk = TalkHarness([[done]])
            talk.coordinator.hasFirmInput = { _ in elsewhere }
            talk.begin()
            talk.say("delete the draft")
            talk.coordinator.interrupted(.userInput)
            XCTAssertEqual(talk.presenter.last, .paused(TaskCoordinator.touchedText))
            talk.clock.advance(.seconds(seconds))
            talk.coordinator.talkClickedOff()
            talk.end()
            await talk.settle()
            XCTAssertEqual(talk.model.requests.count, goesOn ? 1 : 0)
        }
    }

    func testAClickOffDoesNotUndoASpokenWait() async {
        let talk = TalkHarness([[done]])
        talk.coordinator.hasFirmInput = { _ in false }
        talk.begin()
        talk.say("delete the draft")
        talk.coordinator.interrupted(.userInput)
        talk.say("wait")
        talk.coordinator.talkClickedOff()
        talk.end()
        await talk.settle()
        XCTAssertEqual(talk.model.requests.count, 0)
    }

    // MARK: Failures

    func testAFailureHoldsTheRestUnlessItOnlyOpensSomething() async {
        let broken = Array(repeating: ["nonsense"], count: TaskCoordinator.maxFailures)
        let talk = TalkHarness(broken + [[done]])
        talk.begin()
        talk.say("find the report")
        talk.say("find the letter")
        await talk.until { if case .paused? = talk.presenter.last { return true } else { return false } }
        XCTAssertEqual(talk.model.requests.count, TaskCoordinator.maxFailures)
        talk.say("continue")
        await talk.until { talk.model.requests.count == TaskCoordinator.maxFailures + 1 }
        talk.end()
        await talk.until { talk.isOver() }
        guard case .failed(let text)? = talk.presenter.last else { return XCTFail("\(talk.presenter.statuses)") }
        XCTAssertTrue(text.contains("find the report"), text)
        XCTAssertTrue(text.contains("Done: 1 command."), text)

        let opening = TalkHarness(broken)
        opening.begin()
        opening.say("find the report")
        opening.say("open Mail")
        await opening.until { opening.hands.performed == [.openApp(name: "Mail")] }
    }

    // MARK: Endings that are not sure

    func testAnUnsureEndingKeepsRiskyWordsBack() async {
        let talk = TalkHarness([[done]])
        talk.begin()
        talk.say("find the report")
        talk.say("delete the draft")
        talk.hear("and then move the")
        talk.talk.isOn = false
        talk.coordinator.talkEnded(.unsure(talk.talk.text, notice: "An example."))
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.model.requests.count, 1)
        XCTAssertEqual(talk.talk.kept.count, 1)
        XCTAssertTrue((talk.talk.kept.first ?? "").hasPrefix("delete the draft and then"), (talk.talk.kept.first ?? ""))
        XCTAssertTrue((talk.talk.kept.first ?? "").hasSuffix("move the"), (talk.talk.kept.first ?? ""))
        XCTAssertEqual(talk.talk.notices.last?.hasPrefix("An example."), true)
    }

    func testAShortOpenStillRunsAfterAnUnsureEnding() async {
        let talk = TalkHarness()
        talk.begin()
        talk.hear("open Mail")
        talk.talk.isOn = false
        talk.coordinator.talkEnded(.unsure(talk.talk.text, notice: "An example."))
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        XCTAssertEqual(talk.talk.kept, [])
    }

    func testThrownAwayWordsRunNothingButWhatWasTaken() async {
        let talk = TalkHarness([nil])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.model.requests.count == 1 }
        talk.say("open Mail")
        talk.say("delete the draft")
        talk.hear("open Notes")
        talk.talk.stopListening()
        talk.model.finishOpenReply([done])
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
        XCTAssertEqual(talk.model.requests.count, 1)
    }

    func testWhatFollowsADroppedCommandIsDroppedToo() async {
        for isThrownAway in [false, true] {
            let talk = TalkHarness([[click, done]])
            talk.begin()
            talk.say("close this tab")
            talk.say("open Mail")
            talk.say("find the first link")
            XCTAssertEqual(talk.talk.states, [.waitingForEnd, .waiting, .waiting])
            if isThrownAway {
                talk.talk.stopListening()
            } else {
                talk.talk.isOn = false
                talk.coordinator.talkEnded(.unsure(talk.talk.text, notice: "An example."))
            }
            await talk.until { talk.isOver() }
            // Opening Mail means the same whatever came before it.
            XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail")])
            XCTAssertEqual(talk.model.requests.count, 0)
            XCTAssertEqual(talk.talk.kept, isThrownAway ? [] : ["close this tab and then find the first link"])
        }
    }

    func testAnUnsureEndingIsSaidEvenWithoutAList() async {
        let talk = TalkHarness([[done]])
        talk.begin()
        talk.say("find the report")
        await talk.until { talk.talk.states == [.done(nil)] }
        talk.talk.isOn = false
        talk.coordinator.talkEnded(.unsure("", notice: "An example."))
        await talk.until { talk.isOver() }
        XCTAssertNil(talk.talk.view)
        XCTAssertEqual(talk.talk.notices, ["An example."])
        XCTAssertEqual(talk.talk.kept, [])
    }

    func testLostSoundLeavesTheWordsBeforeItForChecking() async {
        let talk = TalkHarness()
        talk.begin()
        talk.hear("reply that I am late")
        talk.coordinator.talkHeard(.soundLost)
        XCTAssertEqual(talk.talk.kept, ["reply that I am late"])
        talk.talk.text = ""
        talk.coordinator.talkHeard(.startedAgain)
        talk.say("open Mail")
        await talk.until { talk.hands.performed == [.openApp(name: "Mail")] }
        // The words in the text field are still spoken of at the end.
        talk.talk.isOn = false
        talk.coordinator.talkEnded(.unsure("", notice: "An example."))
        await talk.until { talk.isOver() }
        XCTAssertEqual(talk.talk.notices.last?.contains(TaskCoordinator.restNotice), true)
    }

    func testAFreshStartOfSpeechRepeatsNothing() async {
        let talk = TalkHarness()
        talk.begin()
        talk.say("open Mail")
        talk.talk.text = ""
        talk.coordinator.talkHeard(.startedAgain)
        talk.say("open Mail")
        talk.end()
        await talk.until { talk.isOver() }
        // Said twice, done twice, and no more than that.
        XCTAssertEqual(talk.hands.performed, [.openApp(name: "Mail"), .openApp(name: "Mail")])
    }
}
