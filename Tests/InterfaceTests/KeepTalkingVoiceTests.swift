import AppKit
import SwoopShared
import XCTest
@testable import SwoopInterface

@MainActor
private final class FakeKeepTalking: KeepTalkingHandling {
    var calls: [String] = []
    var isCarryingOutCommands = false
    var onBegin: () -> Void = {}

    func talkAsked(from source: TalkSource) { calls.append("asked \(source)") }
    func talkBegan(from source: TalkSource) {
        calls.append("began \(source)")
        onBegin()
    }
    func talkHeard(_ speech: HeardSpeech) {
        switch speech {
        case .words(let text, let mark): calls.append(mark == .partial ? "heard \(text)" : "phrase \(text)")
        case .startedAgain: calls.append("again")
        case .soundLost: calls.append("lost")
        }
    }
    func talkClickedOff() { calls.append("clicked off") }
    func talkEnded(_ end: TalkEnd) {
        switch end {
        case .complete(let text): calls.append("complete \(text)")
        case .unsure(let text, _): calls.append("unsure \(text)")
        case .cancelled: calls.append("cancelled")
        }
    }
}

/// The interface while the user gives one command after another.
@MainActor
final class KeepTalkingVoiceTests: XCTestCase {
    private func rig(_ handler: FakeKeepTalking) -> Rig {
        let rig = Rig()
        rig.ui.keepTalking = handler
        rig.ui.perform(.keepTalking(true))
        return rig
    }

    private func click(_ rig: Rig) async {
        rig.model.toggleMicrophone()
        await rig.ui.voiceWork?.value
    }

    func testTheSwitchIsOffAtFirstAndOfferedOnlyWhenTheAppCanDoIt() {
        let rig = Rig()
        func row(_ offers: Bool) -> MenuEntry? {
            MenuEntry.menu(for: rig.model, permissionsTitle: "", offersKeepTalking: offers)
                .first { $0.title == "Keep talking" }
        }
        XCTAssertNil(row(false))
        XCTAssertEqual(row(true)?.isOn, false)
        XCTAssertEqual(row(true)?.command, .keepTalking(true))
        rig.ui.perform(.keepTalking(true))
        XCTAssertEqual(row(true)?.isOn, true)
        XCTAssertEqual(row(true)?.command, .keepTalking(false))
        // The user is told what it does.
        XCTAssertEqual(rig.model.notice, AssistantViewModel.keepTalkingNotice)
    }

    func testNothingChangesWhileTheSwitchIsOff() async {
        let handler = FakeKeepTalking()
        let rig = Rig()
        rig.ui.keepTalking = handler
        await rig.hold()
        rig.speech.partial("open the")
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
        await click(rig)
        rig.ui.show(status: .thinking)
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(handler.calls, [])
    }

    func testEverythingHeardIsHandedOnAndNothingIsSubmitted() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        await click(rig)
        rig.speech.event?(.long(.words("open Mail", .partial)))
        rig.speech.event?(.long(.words("open Mail", .phraseEnd)))
        rig.speech.event?(.long(.startedAgain))
        rig.speech.event?(.long(.soundLost))
        rig.speech.transcript = "close it"
        await click(rig)
        XCTAssertEqual(handler.calls, [
            "asked button", "began button", "heard open Mail", "phrase open Mail", "again", "lost", "clicked off",
            "complete close it",
        ])
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertFalse(rig.model.isListening)
    }

    func testARunningTaskLeavesTheMicrophoneOnButAQuestionNeverDoes() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        for talk in [TalkSource.button, .key] {
            handler.calls = []
            if talk == .button { await click(rig) } else { await rig.hold() }
            rig.ui.show(status: .thinking)
            rig.ui.show(status: .acting("Open Mail"))
            rig.ui.show(status: .paused("An example."))
            rig.model.resume()
            XCTAssertTrue(rig.model.isListening)
            XCTAssertTrue(rig.speech.isRecording)

            rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
            XCTAssertFalse(rig.model.isListening)
            XCTAssertFalse(rig.speech.isRecording)
            XCTAssertEqual(handler.calls.last, "cancelled")
            // Nothing said now can be heard, and nothing turns it on.
            rig.speech.event?(.long(.words("yes", .partial)))
            await click(rig)
            XCTAssertFalse(rig.model.isListening)
            XCTAssertEqual(handler.calls.last, "cancelled")
            XCTAssertTrue(rig.delegate.confirmations.isEmpty)
            rig.ui.show(status: .finished("Stopped."))
            rig.hotKey.release()
        }
    }

    func testARunningTaskDoesNotStopTheMicrophoneFromComingOn() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.speech.pausesSteady = true
        rig.model.toggleMicrophone()
        let isSettling = await until { rig.speech.isSettling }
        XCTAssertTrue(isSettling)
        rig.ui.show(status: .thinking)
        rig.speech.becomeSteady()
        await rig.ui.voiceWork?.value
        XCTAssertTrue(rig.model.isListening)
        XCTAssertEqual(handler.calls, ["asked button", "began button"])
    }

    func testAnUnsureEndingIsMarkedAsSuch() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.speech.isFinal = false
        rig.speech.transcript = "delete the"
        await click(rig)
        await click(rig)
        XCTAssertEqual(handler.calls.last, "unsure delete the")

        // Speech or the microphone stopped by itself: never complete, even when the text is final.
        rig.speech.isFinal = true
        for event in [SpeechEvent.ended, .deviceChanged] {
            await click(rig)
            rig.speech.event?(event)
            await rig.ui.voiceWork?.value
            XCTAssertEqual(handler.calls.last, "unsure delete the")
            XCTAssertFalse(rig.model.isListening)
        }
    }

    func testStopEscapeAndCloseThrowTheRestAway() async {
        for way in ["stop", "escape", "close", "app"] {
            let handler = FakeKeepTalking()
            let rig = rig(handler)
            await click(rig)
            switch way {
            case "stop": rig.model.stop()
            case "escape": rig.model.escape()
            case "close": rig.model.close()
            default: rig.ui.stopListening()
            }
            XCTAssertFalse(rig.speech.isRecording, way)
            XCTAssertEqual(handler.calls, ["asked button", "began button", "cancelled"], way)
        }
    }

    func testAClickBeforeTheMicrophoneIsOnEndsNothing() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.speech.pausesPermission = true
        rig.model.toggleMicrophone()
        let isAsking = await until { rig.speech.isAskingPermission }
        XCTAssertTrue(isAsking)
        rig.model.toggleMicrophone()
        rig.speech.answerPermission()
        await rig.ui.voiceWork?.value
        XCTAssertEqual(handler.calls, ["asked button"])
        XCTAssertEqual(rig.speech.starts, 0)
    }

    func testOpenCommandsCanBeStoppedAndTakeNoTypedOne() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.model.draft = "an example"
        rig.ui.showCommands(KeepTalkingView(
            rows: [SpokenCommandRow(id: 1, text: "close it", state: .waitingForEnd)], isOpen: true))
        XCTAssertTrue(rig.model.canStop)
        XCTAssertFalse(rig.model.canSubmit)
        rig.model.submit()
        XCTAssertEqual(rig.delegate.calls, [])
        rig.model.stop()
        XCTAssertEqual(rig.delegate.calls, ["stop"])

        rig.ui.showCommands(KeepTalkingView(rows: [], isOpen: false))
        XCTAssertFalse(rig.model.canStop)
        rig.model.submit()
        XCTAssertEqual(rig.delegate.calls, ["stop", "submit an example"])
    }

    func testTheHeardTextIsOnlyWhatWasNotTakenYet() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        await click(rig)
        rig.speech.event?(.long(.words("open Mail and then find", .partial)))
        rig.ui.showCommands(KeepTalkingView(pending: "and then find", isOpen: true))
        XCTAssertEqual(rig.model.statusLine.text, "and then find")
        rig.ui.showCommands(nil)
        XCTAssertEqual(rig.model.statusLine.text, "Listening")
        XCTAssertEqual(handler.calls.count, 3)
    }

    func testPracticeModeThatIsEndingEndsWhenANewRecordingStarts() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.model.setPracticeMode(true)
        rig.ui.show(status: .thinking)
        rig.model.setPracticeMode(false)
        XCTAssertTrue(rig.model.isPracticeMode)
        // Talking over what is under way does not end it.
        await click(rig)
        XCTAssertTrue(rig.model.isPracticeMode)
        rig.ui.stopListening()
        rig.ui.show(status: .finished("Done."))
        await click(rig)
        XCTAssertFalse(rig.model.isPracticeMode)
        XCTAssertEqual(rig.delegate.calls, ["practice true", "talkOver", "practice false"])
        XCTAssertEqual(handler.calls.last, "began button")
    }

    func testNobodyThereEndsWaitingCommands() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.ui.start()
        await click(rig)
        rig.ui.showCommands(KeepTalkingView(
            rows: [SpokenCommandRow(id: 1, text: "close it", state: .waitingForEnd)], isOpen: true))
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        let hasStopped = await until { !rig.delegate.calls.isEmpty }
        XCTAssertTrue(hasStopped)
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(handler.calls.last, "cancelled")
        XCTAssertEqual(rig.delegate.calls, ["stop"])
        rig.ui.shutdown()
    }

    func testTheAppCanEndItAsAskedOrRightAway() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        await click(rig)
        rig.ui.finishListening()
        await rig.ui.voiceWork?.value
        XCTAssertEqual(handler.calls.last, "complete open the example app")

        // The App found a reason not to listen.
        handler.onBegin = { rig.ui.stopListening() }
        await click(rig)
        XCTAssertEqual(handler.calls.last, "cancelled")
        XCTAssertFalse(rig.model.isListening)
        XCTAssertFalse(rig.speech.isRecording)
    }

    func testWordsForCheckingGoToTheTextField() {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.ui.keepForChecking("delete it", notice: "An example.")
        XCTAssertEqual(rig.model.draft, "delete it")
        XCTAssertEqual(rig.model.notice, "An example.")
        rig.ui.keepForChecking("", notice: "Another.")
        XCTAssertEqual(rig.model.draft, "delete it")
        XCTAssertEqual(handler.calls, [])
    }

    func testOnlySomeRowsAreShown() {
        func row(_ id: Int, _ state: SpokenCommandRow.State) -> SpokenCommandRow {
            SpokenCommandRow(id: id, text: "command \(id)", state: state)
        }
        var view = KeepTalkingView(rows: (1...3).map { row($0, .done(nil)) })
        XCTAssertEqual(view.shownRows.map(\.id), [1, 2, 3])
        XCTAssertEqual(view.hiddenCount, 0)
        view.rows = (1...7).map { row($0, $0 < 3 ? .done(nil) : .waiting) }
        XCTAssertEqual(view.shownRows.map(\.id), [3, 4, 5, 6])
        XCTAssertEqual(view.hiddenCount, 1)
        view.rows = (1...7).map { row($0, .notDone("Stopped")) }
        XCTAssertEqual(view.shownRows.map(\.id), [4, 5, 6, 7])
        let states: [SpokenCommandRow.State] = [
            .waiting, .waitingForEnd, .doing(nil), .doing("Will ask"), .done(nil), .done("42"), .notDone("Failed"),
        ]
        XCTAssertEqual(states.map(\.label), ["Next", "When you finish", "Doing", "Will ask", "Done", "42", "Failed"])
        XCTAssertEqual(Set(states.map(\.symbol)).count, 5)
    }

    // MARK: Limits

    func testSilenceEndsItOnlyWhenNothingIsBeingDone() async {
        let speech = FakeSpeech()
        var waits = 0
        let session = VoiceSession(
            speech: speech, waitForQuiet: { try await Task.sleep(for: .milliseconds(5)) },
            waitForLongLimit: { _ in try await Task.sleep(for: .seconds(60)) })
        session.keepsTalking = { true }
        session.isCarryingOutCommands = {
            waits += 1
            return waits < 3
        }
        var ends: [TalkEnd] = []
        session.onTalkEnded = { ends.append($0) }
        session.press(from: .button)
        let hasEnded = await until { !ends.isEmpty }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(waits, 3)
        XCTAssertEqual(ends, [.unsure("open the example app", notice: VoiceSession.longQuietNotice)])
        XCTAssertEqual(session.state, .idle)
    }

    func testTheTimeLimitLeavesTheRestForChecking() async {
        for source in [TalkSource.button, .key] {
            let speech = FakeSpeech()
            let session = VoiceSession(
                speech: speech, waitForLimit: { XCTFail("the short limit") },
                waitForLongLimit: { _ in try await Task.sleep(for: .milliseconds(5)) })
            session.keepsTalking = { true }
            var ends: [TalkEnd] = []
            session.onTalkEnded = { ends.append($0) }
            session.press(from: source)
            let hasEnded = await until { !ends.isEmpty }
            XCTAssertTrue(hasEnded)
            XCTAssertEqual(ends, [.unsure("open the example app", notice: VoiceSession.longLimitNotice)])
        }
    }

    func testHearingNothingIsSaid() async {
        let handler = FakeKeepTalking()
        let rig = rig(handler)
        rig.speech.transcript = ""
        await click(rig)
        await click(rig)
        XCTAssertEqual(rig.model.notice, VoiceSession.nothingHeardByButtonNotice)
        XCTAssertEqual(handler.calls.last, "complete ")
        // Speech ended badly, but there was nothing to lose.
        rig.speech.isFinal = false
        await click(rig)
        await click(rig)
        XCTAssertEqual(rig.model.notice, VoiceSession.nothingHeardByButtonNotice)
        XCTAssertEqual(handler.calls.last, "complete ")
    }

    func testAnOldListGoesWhenSomethingElseStarts() async {
        let rig = Rig()
        let over = KeepTalkingView(rows: [SpokenCommandRow(id: 1, text: "open Mail", state: .done(nil))])
        var open = over
        open.isOpen = true
        rig.ui.showCommands(over)
        rig.model.draft = "open Notes"
        rig.model.submit()
        XCTAssertNil(rig.model.commands)
        rig.ui.show(status: .finished("Done."))

        rig.ui.showCommands(over)
        await click(rig)
        XCTAssertTrue(rig.model.isListening)
        XCTAssertNil(rig.model.commands)
        rig.ui.cancelButtonMicrophone()

        // What is still under way stays to be seen.
        rig.ui.showCommands(open)
        await click(rig)
        XCTAssertTrue(rig.model.isListening)
        XCTAssertEqual(rig.model.commands, open)
    }
}
